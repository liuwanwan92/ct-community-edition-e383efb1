# Zebrunner CE 自动化测试方案：安装/升级/幂等性验证套件

## Context

Zebrunner CE 是一个基于 Docker Compose + NGINX 反向代理的基础设施编排项目，通过 `zebrunner.sh` 管理 5 个子模块服务（Reporting、Jenkins、SonarQube、Selenoid、MCloud）的生命周期。项目当前 **零测试、零 CI、零健康检查**。

用户反复遇到的问题：安装/补丁升级/重复初始化脚本退出码为 0（看似成功），但实际环境部分不可用——报告页、代理转发入口、移动端/网页执行端部分入口挂掉。尤其在组件先停后起、数据库迁移插在中间时最容易复现。

### 代码审计发现的关键风险点

| # | 风险点 | 位置 | 影响 |
|---|--------|------|------|
| R1 | 补丁 1.1/1.9 在 DB 迁移前 `docker stop reporting-service` 但**从不重启**它 | `patch/1.1.sh:24`, `patch/1.9.sh:93` | 迁移后 Reporting 服务处于停止状态，报告页不可用 |
| R2 | 多个补丁（1.1/1.9/2.0/2.3）从 `.original` 模板重建 nginx 配置，**丢弃之前的 custom 修改** | `patch/1.1.sh:40`, `patch/1.9.sh:24` 等 | 补丁后 nginx 丢失之前补丁注入的路由规则 |
| R3 | `replace()` 在占位符已被替换后**静默失败**，不报错 | `patch/utility.sh:22-39` | 二次执行补丁时配置可能不完整但无报错 |
| R4 | 补丁 2.3 **强制删除 SonarQube 容器和 volume** | `patch/2.3.sh:80-81` | 中断则数据丢失 |
| R5 | 版本比较用 bash 字符串比较：`"1.9" > "1.12"` 结果为 **true** | 所有 `patch/*.sh` 的 `[[ "${TARGET}" > "${SOURCE}" ]]` | 潜在版本跳跃问题 |
| R6 | 子模块 setup 脚本是交互式的，在非交互环境可能**挂起** | `patch/2.1.sh`, `patch/2.5.sh` 调用 `zebrunner.sh setup` | 自动化升级挂死 |
| R7 | `settings.env` 损坏或 `ZBR_VERSION` 丢失时默认回退到 `1.0`，**重跑所有补丁** | `zebrunner.sh:262-264` | 已应用的迁移被重复执行 |
| R8 | 补丁 1.1 将 `listen 80` 替换为 `listen '$ZBR_PORT'`，但后续补丁保持 `listen 80` | `patch/1.1.sh:42` vs `patch/1.9.sh:25` | 端口配置在不同版本间不一致 |
| R9 | `disableLayer` 在服务目录创建 `.disabled` 文件，但 nginx 配置可能仍引用已禁用的上游服务 | `zebrunner.sh:589-593` | nginx 启动失败或路由到不存在的上游 |
| R10 | `upgrade()` 用 exit code 2 表示"已升级"，但**没有原子性保证** | `zebrunner.sh:427-550` | 补丁链中间失败导致版本不一致 |

---

## 确认决策

| 决策项 | 选择 |
|--------|------|
| 测试运行环境 | **沙箱 + Mock Docker**：不需要真实 Docker 和子模块，沙箱隔离测试脚本逻辑和配置生成 |
| Bats 引入方式 | **Vendor 到仓库**：将 Bats 源码直接放入 `tests/bats/`，clone 即可用，无外部依赖 |
| 已知缺陷处理 | **标记为 expected failure**：用 `@test` 标记已知问题，测试会跑但不计入失败，同时输出提示 |

---

## 技术方案

### 测试框架选型

- **Bats (Bash Automated Testing System)** — 原生 bash 测试框架，与项目技术栈一致，vendor 到 `tests/bats/`
- **ShellCheck** — 静态分析（项目已有 shellcheck disable 注释但从未执行）
- 测试全部为 bash，**不引入 Python/Node 等额外依赖**
- 所有测试在 **mock 模式** 下运行，通过沙箱隔离 + Docker mock 验证脚本逻辑，**不需要真实 Docker 环境**

### 目录结构

```
tests/
├── README.md                           # 测试使用说明
├── bats/                               # Bats 框架 (vendored，随仓库分发)
│   └── ...
├── test_helper.bash                    # 公共测试辅助函数
├── fixtures/                           # 测试夹具（模拟环境）
│   ├── settings-v1.0.env               # 模拟 v1.0 settings.env
│   ├── settings-v1.9.env               # 模拟 v1.9 settings.env  
│   ├── settings-v2.5.env               # 模拟 v2.5 settings.env
│   ├── settings-corrupted.env          # 损坏的 settings.env（缺 ZBR_VERSION）
│   ├── nginx-default.conf.original     # nginx 模板快照
│   └── mock-docker.sh                  # Docker 命令 mock 脚本
├── lib/
│   ├── assertions.bash                 # 自定义断言库
│   ├── mock-docker.bash                # Docker mock 框架
│   ├── nginx-validator.bash            # NGINX 配置解析和验证
│   ├── diagnostic-collector.bash       # 失败时诊断信息收集
│   └── fixture-manager.bash            # 夹具管理（setup/teardown 临时环境）
├── unit/
│   ├── test-utility.bats               # patch/utility.sh 函数测试
│   ├── test-version-comparison.bats    # 版本比较逻辑测试
│   ├── test-replace-idempotency.bats   # replace() 幂等性测试
│   └── test-enable-disable-layer.bats  # enableLayer/disableLayer 测试
├── config-validation/
│   ├── test-nginx-config.bats          # NGINX 配置完整性验证
│   ├── test-settings-integrity.bats    # settings.env 完整性验证
│   └── test-env-template.bats          # .env 模板替换验证
├── patch/
│   ├── test-patch-chain.bats           # 补丁链顺序和完整性
│   ├── test-patch-idempotency.bats     # 补丁幂等性（重复执行）
│   ├── test-patch-nginx-rebuild.bats   # 补丁后 nginx 配置正确性
│   └── test-patch-version-tracking.bats # 版本追踪一致性
├── integration/
│   ├── test-setup-flow.bats            # 完整 setup 流程验证
│   ├── test-upgrade-flow.bats          # 完整 upgrade 流程验证
│   ├── test-start-stop-restart.bats    # 生命周期操作验证
│   └── test-disabled-components.bats   # 组件禁用场景验证
└── diagnostic/
    └── test-diagnostic-collection.bats # 诊断收集功能验证
```

---

## 详细设计

### 1. 测试基础设施 (`tests/lib/` + `tests/test_helper.bash`)

#### `tests/test_helper.bash` — 公共辅助

```bash
# 核心功能：
# - setup_sandbox(): 创建隔离的临时工作目录，复制必要文件
# - teardown_sandbox(): 清理临时目录
# - create_mock_settings(): 生成指定版本的 settings.env
# - assert_file_contains / assert_file_not_contains
# - assert_exit_code
# - run_patch(): 在沙箱中运行指定补丁，捕获输出和退出码
```

#### `tests/lib/mock-docker.bash` — Docker Mock 框架

```bash
# 在 PATH 中注入 mock docker 命令，记录所有调用
# 支持预设行为：
#   mock_docker_expect "stop reporting-service" return 0
#   mock_docker_expect "exec -i postgres *psql*" return 0
#   mock_docker_expect "cp * postgres:/tmp" return 0
# 所有调用记录保存到 $MOCK_DOCKER_LOG
# 测试结束后可验证：
#   assert_docker_called "stop reporting-service"
#   assert_docker_not_called "rm -f *"
```

#### `tests/lib/nginx-validator.bash` — NGINX 配置验证

```bash
# 验证生成的 nginx 配置：
# - assert_nginx_has_upstream(): 验证指定 upstream 存在
# - assert_nginx_location_routes_to(): 验证 location 路由目标
# - assert_nginx_no_unresolved_placeholders(): 检查无残留占位符
#   (default-proxy-server, default-proxy-host, localhost 等)
# - assert_nginx_listen_port(): 验证 listen 端口
# - assert_nginx_ssl_state(): 验证 SSL 启用/禁用状态
```

#### `tests/lib/diagnostic-collector.bash` — 失败诊断收集

```bash
# 测试失败时自动收集：
# collect_diagnostics() {
#   1. docker ps -a (所有容器状态)
#   2. docker logs --tail 100 (关键容器日志)
#   3. nginx -t (配置语法检查)
#   4. cat nginx/conf.d/default.conf (当前 nginx 配置)
#   5. cat backup/settings.env (当前设置)
#   6. diff .env .env.original (环境变量差异)
#   7. ls -la reporting/.disabled etc (组件启用状态)
#   8. 数据库迁移痕迹 (databasechangelog 表内容)
# }
# 输出到 $DIAGNOSTIC_DIR/<test-name>-<timestamp>/
```

### 2. 单元测试 (`tests/unit/`)

#### `test-utility.bats` — patch/utility.sh 函数

| 用例 | 验证内容 |
|------|----------|
| `replace` 正常替换 | 占位符存在时正确替换 |
| `replace` 占位符不存在 | 文件内容不变，不报错（静默） |
| `replace` 特殊字符 | 含 `/`、`$`、`.` 的字符串正确替换 |
| `replace` 空值替换 | new 为空字符串时等同于删除 |
| `export_settings` 输出 | 只包含 `ZBR` 开头变量 |
| `random_string` 长度和唯一性 | 输出 48 字符，多次调用不重复 |

#### `test-version-comparison.bats` — 版本比较逻辑

| 用例 | 验证内容 |
|------|----------|
| `"1.0" < "1.1"` | 正确判断需要升级 |
| `"1.1" == "1.1"` | 正确跳过（exit 2） |
| `"1.9" vs "1.12"` | **暴露 R5**：bash 字符串比较 `"1.9" > "1.12"` = true，应该 false |
| `"2.5" vs "2.5"` | 正确跳过 |
| 空 ZBR_VERSION | 默认为 1.0，所有补丁都会执行 (**暴露 R7**) |
| 非数字版本 | 异常输入不崩溃 |

#### `test-replace-idempotency.bats` — replace() 幂等性 (**核心**)

| 用例 | 验证内容 |
|------|----------|
| 对已替换的配置再跑一次 replace | 文件内容不变（幂等） |
| 对 `.original` 模板跑两次 replace | 第二次结果和第一次相同 |
| nginx 模板 rebuild 后 replace | 从 original 重建再替换 = 直接替换已有文件 (**暴露 R2**) |
| 连续执行补丁 1.1 的 nginx 部分两次 | 配置一致 |

#### `test-enable-disable-layer.bats`

| 用例 | 验证内容 |
|------|----------|
| 禁用组件后 nginx 引用 | nginx 配置不含已禁用组件的 upstream (**暴露 R9**) |
| 禁用后再启用 | `.disabled` 文件正确创建/删除 |
| 所有组件都禁用 | nginx 回退到静态文件根目录 |

### 3. 配置验证测试 (`tests/config-validation/`)

#### `test-nginx-config.bats` (**覆盖核心故障**)

| 用例 | 验证内容 |
|------|----------|
| 无残留占位符 | `default-proxy-server`、`default-proxy-host`、`localhost` 全部被替换 |
| Reporting 启用时默认路由 | `location /` → `zebrunner-proxy:80` |
| MCloud 启用 + Reporting 禁用 | `location /` → `stf-proxy:80` |
| Jenkins-only 模式 | `location /` 重写为 `/jenkins` |
| SonarQube-only 模式 | `location /` 重写为 `/sonarqube` |
| SSL 模式 | `listen 80 ssl`，ssl 配置行取消注释 |
| HTTP 模式 | `listen 80`，无 ssl 配置 |
| Selenoid 路由 | `/selenoid/(.*)` → `selenoid:4444` |
| VNC WebSocket | `/ws/vnc/(.*)` 带 upgrade 头 |
| STF 路由 | `/stf` 等路径 → `stf-proxy:80` |
| 所有启用组件的 location 块 | 无遗漏、无冲突 |
| listen 端口与 ZBR_PORT 一致 | docker-compose 端口映射正确 |

#### `test-settings-integrity.bats`

| 用例 | 验证内容 |
|------|----------|
| settings.env 包含所有必需变量 | 对比 settings.env.original 的变量名 |
| 密码变量非空 | `ZBR_POSTGRES_PASSWORD`、`ZBR_REDIS_PASSWORD` 等不为空 |
| 版本号合法 | `ZBR_VERSION` 存在且为合法版本字符串 |
| 启用标志一致性 | `ZBR_*_ENABLED` 与 `.disabled` 文件状态对应 |

### 4. 补丁测试 (`tests/patch/`)

#### `test-patch-chain.bats` — 补丁链完整性

| 用例 | 验证内容 |
|------|----------|
| 从 v1.0 顺序执行所有补丁到 v2.5 | 每个补丁退出码正确，最终版本 = 2.5 |
| 补丁执行顺序正确 | 1.1→1.2→...→2.5 无遗漏 |
| 中间补丁失败时后续不执行 | 模拟 1.5 失败，1.6+ 不执行 |
| 每个补丁的 target version 严格递增 | 静态检查所有补丁的 TARGET_VERSION |
| DB 迁移 SQL 文件存在性 | 补丁引用的 SQL 文件都在 `patch/sql/` 中 |

#### `test-patch-idempotency.bats` (**覆盖核心故障**)

| 用例 | 验证内容 |
|------|----------|
| 补丁 v1.1 执行两次 | 第二次 exit 2（已升级），配置不变 |
| 补丁 v2.5 执行两次 | 第二次 exit 2 |
| 所有补丁对已升级版本安全跳过 | 每个补丁在 TARGET ≤ SOURCE 时 exit 2 |
| nginx 配置：补丁后 rebuild 再 rebuild | 结果一致（**暴露 R2/R3**） |
| settings.env：补丁后 export_settings 两次 | 内容一致 |
| DB 迁移标记：已应用的迁移不再重复 | databasechangelog 中已有记录时跳过 |

#### `test-patch-nginx-rebuild.bats` (**暴露 R1/R2**)

| 用例 | 验证内容 |
|------|----------|
| 补丁 1.1 rebuild 后 nginx 配置完整 | 包含所有必要的 location 块 |
| 补丁 1.9 rebuild 后保留 SSL 设置 | HTTPS 模式下 SSL 配置正确 |
| 补丁 2.0 rebuild 后 STF upstream | HTTPS 模式下 stf upstream 为 https |
| 补丁 2.3 rebuild 后与 2.0 一致 | nginx 配置结构不变 |
| **补丁 1.1 listen 端口** | **暴露 R8**：1.1 用 `listen $ZBR_PORT` 但后续补丁用 `listen 80` |

#### `test-patch-version-tracking.bats` (**暴露 R7/R10**)

| 用例 | 验证内容 |
|------|----------|
| 补丁成功 → settings.env 版本更新 | ZBR_VERSION 更新为 TARGET_VERSION |
| 补丁失败 → settings.env 版本不变 | ZBR_VERSION 保持 SOURCE_VERSION |
| 补丁部分执行 → 版本不更新 | 模拟 psql 失败，版本不前进 |
| settings.env 丢失 → 版本回退 | **暴露 R7**：ZBR_VERSION 为空默认 1.0 |

### 5. 集成测试 (`tests/integration/`)

#### `test-setup-flow.bats`

| 用例 | 验证内容 |
|------|----------|
| 全新 setup（mock 模式） | 生成正确文件：.env、default.conf、settings.env、NOTICE.txt |
| setup 后 nginx 配置无占位符 | 所有模板变量被替换 |
| setup 后 settings.env 完整 | 所有必需 ZBR_* 变量存在 |
| setup 启用全部组件 | 无 .disabled 文件 |
| setup 仅启用 Reporting | SonarQube/Jenkins/Selenoid/MCloud 各有 .disabled |
| setup 后 start 命令可用 | .env 存在，版本检查通过 |

#### `test-upgrade-flow.bats`

| 用例 | 验证内容 |
|------|----------|
| 从 v1.0 完整升级到 v2.5（mock 模式） | 所有补丁执行成功，最终 nginx 配置正确 |
| 升级后 Reporting 服务状态 | **暴露 R1**：验证 reporting-service 在升级后是否需要手动启动 |
| 升级后 nginx 配置完整 | 无残留占位符，路由正确 |
| 升级后 settings.env 版本 | ZBR_VERSION = 2.5 |
| 组件禁用时升级 | 跳过禁用组件的补丁，不报错 |

#### `test-start-stop-restart.bats`

| 用例 | 验证内容 |
|------|----------|
| start 前检查 .env 存在 | 不存在则触发 setup |
| start 前版本检查 | ACTUAL < DESIRED 时报错退出 |
| stop 顺序 | 子模块按正确顺序停止 |
| restart = down + start | 等价性验证 |
| docker network 创建幂等 | `infra` 网络已存在时不报错 |

#### `test-disabled-components.bats`

| 用例 | 验证内容 |
|------|----------|
| Reporting 禁用时 nginx | 默认路由不指向 zebrunner-proxy |
| Jenkins 禁用时补丁 | 跳过 Jenkins 相关补丁部分 |
| 所有组件禁用 | nginx 回退静态文件，不报 502 |
| 禁用组件的 .disabled 文件 | 文件存在且非空（`echo >` 产生空行） |

### 6. 诊断收集 (`tests/lib/diagnostic-collector.bash`)

**触发条件**：任何测试失败时自动调用（通过 Bats 的 `teardown()` 钩子）

**收集项目**（mock 模式下从沙箱快照收集）：

| 类别 | 收集内容 | 输出文件 |
|------|----------|----------|
| Docker 调用记录 | mock-docker 的完整调用日志 | `docker-calls.log` |
| NGINX 配置 | `cat $SANDBOX/nginx/conf.d/default.conf` | `nginx-default.conf` |
| NGINX 占位符扫描 | grep 未替换的模板变量 | `nginx-unresolved.txt` |
| 设置快照 | `cat $SANDBOX/backup/settings.env` | `settings.env` |
| 环境差异 | `diff $SANDBOX/.env .env.original` | `env-diff.txt` |
| 组件状态 | `ls -la $SANDBOX/*/.disabled` | `component-status.txt` |
| 补丁版本轨迹 | 从 settings.env 提取 ZBR_VERSION | `version.txt` |
| 文件变更清单 | 沙箱中被修改过的文件列表 | `modified-files.txt` |
| 测试输出 | Bats 的 stderr/stdout | `test-output.txt` |
| 反向代理配置 diff | 与 `.original` 模板的差异 | `nginx-diff.txt` |

**输出目录**：`tests/diagnostic-output/<test-name>-<YYYYMMDD-HHMMSS>/`

---

## 实现步骤

### Phase 1: 测试基础设施 (3 files)

1. 创建 `tests/` 目录结构，vendor Bats 框架
2. 实现 `tests/test_helper.bash`：沙箱管理、公共断言
3. 实现 `tests/lib/mock-docker.bash`：Docker 命令 mock 框架

### Phase 2: 测试夹具 (5 files)

4. 创建 `tests/fixtures/` 目录，生成各版本 settings.env 夹具
5. 创建 `tests/fixtures/mock-docker.sh`：Docker mock 可执行脚本
6. 实现 `tests/lib/nginx-validator.bash`
7. 实现 `tests/lib/fixture-manager.bash`
8. 实现 `tests/lib/diagnostic-collector.bash`

### Phase 3: 单元测试 (4 files)

9. 实现 `tests/unit/test-utility.bats`
10. 实现 `tests/unit/test-version-comparison.bats`（暴露 R5/R7）
11. 实现 `tests/unit/test-replace-idempotency.bats`（暴露 R2/R3）
12. 实现 `tests/unit/test-enable-disable-layer.bats`（暴露 R9）

### Phase 4: 配置验证测试 (3 files)

13. 实现 `tests/config-validation/test-nginx-config.bats`
14. 实现 `tests/config-validation/test-settings-integrity.bats`
15. 实现 `tests/config-validation/test-env-template.bats`

### Phase 5: 补丁测试 (4 files)

16. 实现 `tests/patch/test-patch-chain.bats`
17. 实现 `tests/patch/test-patch-idempotency.bats`（覆盖核心故障）
18. 实现 `tests/patch/test-patch-nginx-rebuild.bats`（暴露 R1/R2/R8）
19. 实现 `tests/patch/test-patch-version-tracking.bats`（暴露 R7/R10）

### Phase 6: 集成测试 (4 files)

20. 实现 `tests/integration/test-setup-flow.bats`
21. 实现 `tests/integration/test-upgrade-flow.bats`
22. 实现 `tests/integration/test-start-stop-restart.bats`
23. 实现 `tests/integration/test-disabled-components.bats`

### Phase 7: 入口脚本和文档 (2 files)

24. 创建 `tests/run-tests.sh`：统一测试入口，支持选择运行单元/集成/全部
25. 编写 `tests/README.md`：使用说明、依赖、运行方法

---

## 关键修改文件清单

| 文件 | 操作 |
|------|------|
| `tests/` (整个目录) | 新建 |
| `tests/test_helper.bash` | 新建 — 公共测试辅助 |
| `tests/lib/mock-docker.bash` | 新建 — Docker mock |
| `tests/lib/nginx-validator.bash` | 新建 — NGINX 配置验证 |
| `tests/lib/diagnostic-collector.bash` | 新建 — 失败诊断收集 |
| `tests/lib/fixture-manager.bash` | 新建 — 夹具管理 |
| `tests/lib/assertions.bash` | 新建 — 自定义断言 |
| `tests/fixtures/*.env` | 新建 — 各版本 settings 夹具 |
| `tests/fixtures/mock-docker.sh` | 新建 — Docker mock 可执行 |
| `tests/unit/*.bats` | 新建 — 4 个单元测试文件 |
| `tests/config-validation/*.bats` | 新建 — 3 个配置验证文件 |
| `tests/patch/*.bats` | 新建 — 4 个补丁测试文件 |
| `tests/integration/*.bats` | 新建 — 4 个集成测试文件 |
| `tests/run-tests.sh` | 新建 — 测试入口脚本 |
| `tests/README.md` | 新建 — 使用说明 |

**不修改任何现有代码文件** — 测试套件纯粹是附加的，通过 mock 和沙箱隔离来测试现有脚本行为。

---

## 验证方式

1. **单元测试**：`cd tests && ./bats/bin/bats unit/` — 全部通过（R5/R7 等已知缺陷用例标记为 expected failure，不阻塞）
2. **配置验证**：`./bats/bin/bats config-validation/` — 验证 nginx/settings 生成逻辑
3. **补丁测试**：`./bats/bin/bats patch/` — 覆盖补丁链、幂等性、版本追踪
4. **集成测试**：`./bats/bin/bats integration/` — mock 模式下完整流程
5. **诊断收集**：故意让一个测试失败，验证 `tests/diagnostic-output/` 中生成了完整诊断包（Docker 调用记录、nginx diff、settings 快照等）
6. **幂等性验证**：`./bats/bin/bats patch/test-patch-idempotency.bats` — 重复执行结果一致
7. **全量运行**：`./tests/run-tests.sh` — 一键跑全部，退出码反映测试结果
8. **无外部依赖**：全部测试在 mock 模式运行，`git clone` 后即可执行，不需要 Docker、子模块或网络

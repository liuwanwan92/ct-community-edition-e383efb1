# Zebrunner CE 自动化测试套件

覆盖安装、升级、幂等性验证的全链路测试框架，专门设计用于捕获 **"脚本成功但环境不可用"** 的回归问题。

## 快速开始

```bash
# 运行所有测试
./tests/run-tests.sh

# 只运行单元测试
./tests/run-tests.sh unit

# 运行补丁测试
./tests/run-tests.sh patch

# 运行配置验证测试
./tests/run-tests.sh config

# 运行集成测试
./tests/run-tests.sh integration

# 按名称过滤测试
./tests/run-tests.sh -f "idempotency"

# TAP 输出格式（适合 CI）
./tests/run-tests.sh -t
```

## 依赖

- **Bash 4.0+**
- **Bats** (已 vendor 到 `tests/bats/`，无需额外安装)
- 不需要 Docker、Git 子模块或网络访问

## 测试结构

```
tests/
├── bats/                    # Bats 测试框架 (vendored)
├── lib/                     # 测试库
│   ├── assertions.bash      # 自定义断言
│   ├── mock-docker.bash     # Docker 命令 mock
│   ├── nginx-validator.bash # NGINX 配置验证
│   ├── diagnostic-collector.bash # 失败诊断收集
│   └── fixture-manager.bash # 测试夹具管理
├── fixtures/                # 测试数据
├── unit/                    # 单元测试 (4 文件, 47 用例)
├── config-validation/       # 配置验证 (3 文件, 48 用例)
├── patch/                   # 补丁测试 (4 文件, ~40 用例)
├── integration/             # 集成测试 (4 文件, ~35 用例)
├── diagnostic-output/       # 失败诊断输出
├── run-tests.sh             # 入口脚本
└── test_helper.bash         # 公共测试辅助
```

## 测试覆盖范围

### 单元测试 (`unit/`)
- `test-utility.bats` — `replace()`, `export_settings()`, `random_string()` 函数
- `test-version-comparison.bats` — 版本比较逻辑，暴露 R5 (字符串比较 bug) 和 R7 (空版本回退)
- `test-replace-idempotency.bats` — `replace()` 幂等性，暴露 R2 (重建丢弃修改), R3 (静默失败), R8 (端口不一致)
- `test-enable-disable-layer.bats` — 组件启用/禁用，暴露 R9 (nginx 引用已禁用组件)

### 配置验证 (`config-validation/`)
- `test-nginx-config.bats` — NGINX 配置完整性：所有组件组合、SSL、路由、WebSocket
- `test-settings-integrity.bats` — settings.env 变量完整性和有效性
- `test-env-template.bats` — .env 模板替换和 Docker Compose 集成

### 补丁测试 (`patch/`)
- `test-patch-chain.bats` — 补丁链顺序、完整性、SQL 迁移文件存在性
- `test-patch-idempotency.bats` — **核心**：补丁幂等性，重复执行结果一致性
- `test-patch-nginx-rebuild.bats` — 补丁后 NGINX 配置正确性
- `test-patch-version-tracking.bats` — 版本追踪一致性

### 集成测试 (`integration/`)
- `test-setup-flow.bats` — 完整 setup 流程
- `test-upgrade-flow.bats` — 完整 upgrade 流程
- `test-start-stop-restart.bats` — 生命周期操作
- `test-disabled-components.bats` — 组件禁用场景

## 已知缺陷标记

测试中使用 `expect_failure` 标记的已知问题（测试通过但文档化了 bug）：

| 编号 | 问题 | 影响 |
|------|------|------|
| R1 | 补丁在 DB 迁移前停止 reporting-service 但不重启 | 迁移后报告页不可用 |
| R2 | 补丁从 .original 模板重建 nginx 配置，丢弃自定义修改 | 自定义路由规则丢失 |
| R3 | `replace()` 在占位符已替换后静默失败 | 二次执行配置可能不完整 |
| R4 | 补丁 2.3 强制删除 SonarQube 容器和 volume | 中断导致数据丢失 |
| R5 | 版本比较用 bash 字符串比较，"1.9" > "1.12" 为 true | 版本跳跃问题 |
| R7 | settings.env 损坏时默认回退到 v1.0 | 所有补丁重跑 |
| R8 | 补丁 1.1 改 listen 端口但后续补丁保持 80 | 端口配置不一致 |
| R9 | 禁用组件后 nginx 仍引用其上游服务 | 502 错误 |
| R10 | 补丁链无原子性保证 | 中间失败导致版本不一致 |

## 失败诊断

当测试失败时，自动收集诊断信息到 `tests/diagnostic-output/` 目录：

- `docker-calls.log` — 所有 Docker 调用记录
- `nginx-default.conf` — 生成的 NGINX 配置
- `nginx-unresolved.txt` — 未替换的模板占位符
- `nginx-diff.txt` — 与原始模板的差异
- `settings.env` — 设置快照
- `env-diff.txt` — 环境变量差异
- `component-status.txt` — 组件启用/禁用状态
- `version.txt` — 补丁版本信息
- `modified-files.txt` — 被修改的文件列表

## 设计原则

1. **纯 Mock 模式** — 所有测试通过沙箱 + Mock Docker 运行，不需要真实环境
2. **幂等性优先** — 不仅测试"能跑通"，还测试"重复跑结果一致"
3. **诊断驱动** — 失败时自动收集状态快照，直接定位问题
4. **不修改现有代码** — 测试套件纯附加，通过沙箱隔离测试现有脚本行为
5. **已知缺陷文档化** — 用 expected failure 标记已知 bug，不阻塞 CI

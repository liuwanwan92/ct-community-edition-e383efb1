# Zebrunner CE — install / upgrade regression harness

High-fidelity, deterministic tests for the install/upgrade chain (`zebrunner.sh` + `patch/*.sh` +
nginx reverse-proxy generation). They exist to catch the **"the script exited 0 but the environment
is unusable"** class: the homepage opens but the reporting page, a reverse-proxy entry, or the mobile
(STF/mcloud) / web (selenoid) execution endpoints are dead — most often after components stop/start
with a DB migration landing mid-chain.

The tests run the **real** scripts; they do not re-implement the logic.

## How it works

The real chain needs a Docker daemon, the 5 git submodules, and many GB of images. Instead of mocking
the logic, this harness executes the actual `./zebrunner.sh setup` / `upgrade` and every `patch/*.sh`
inside a throwaway sandbox and intercepts only the external side effects:

- A fake `docker` on `PATH` (`test/stubs/docker`) records every call and turns each DB migration apply
  (`docker exec … psql … -f <file>`) into an ordered, assertable **migration trace**. It can be forced
  to fail via `ZBR_DOCKER_FAIL_RE` to simulate "postgres unavailable", a failed `docker cp`, etc.
- Minimal **stub submodules** (`test/fixtures/submodules/*`) provide each component's `zebrunner.sh`
  plus exactly the `*.original` config templates the patches rewrite, so the parent's genuine
  branches (placeholder resolution, `replace()`, version gating, migration sequencing) all run.

So `replace()`, the reverse-proxy decision tree, migration order, and idempotency are really exercised,
deterministically, with no Docker and no submodules checked out.

## Running

```bash
bash test/run.sh                 # all suites (dockerless, the default)
bash test/run.sh 04 05           # only suites whose filename contains 04 or 05
FILTER=upgrade bash test/run.sh  # only suites whose filename contains "upgrade"
KEEP_SANDBOX=1 bash test/run.sh  # keep every sandbox (even on pass) for inspection
MODE=live bash test/run.sh       # use REAL Docker + checked-out submodules (see below)
```

Exit code is non-zero iff a real test fails. No dependencies beyond bash + coreutils.

### `MODE=live`
On a host that has Docker and the submodules checked out
(`git submodule update --init`), `MODE=live` skips the stubs: it runs a real `nginx -t` against the
rendered config (via the `nginx` image) and `docker ps`/`inspect` for container health in failure
dumps. Booting the full stack and hitting live endpoints is the natural next step for a CI host; the
dockerless suites already cover the config/sequencing logic where the regressions live.

## What each suite guards

| Suite | Guards |
|------|--------|
| `01_replace.sh` | `replace()` correctness — substitution, nginx special chars, and the **silent no-op** when a literal is absent (the footgun behind unapplied config). |
| `02_nginx_render.sh` | Real `setup` renders a reverse-proxy config with **no unresolved placeholders**; `/` routes to a real upstream for the active layer combo; the stf/selenoid/mcloud/sonarqube entrypoints are present. |
| `03_setup_idempotent.sh` | Re-running `setup` converges — rendered config + persisted settings byte-identical; enable/disable markers consistent. |
| `04_upgrade_sequence.sh` | Real `upgrade` applies DB migrations in the **exact order** `1.12 → 347 → 1.20 → 1.22 → 1.24 → 1.26` and advances the version marker. |
| `05_upgrade_idempotent.sh` | A second `upgrade` is a clean no-op — every patch hits its guard, **no migration re-runs**, version + configs unchanged. |
| `06_fault_injection.sh` | Proves the harness goes red on real breakage: template drift → silent success but unresolved upstream is detected; a failed migration aborts the upgrade (the 1.x exit-code contract). |
| `90_known_issues.sh` | Latent product bugs pinned as `xfail` (see below). |

## xfail / skip / XPASS

`90_known_issues.sh` asserts the **correct** behaviour for bugs that are not yet fixed. The runner
reports those as:

- **XFAIL** — failed as expected (a known, unfixed bug). The suite stays green.
- **XPASS** — an `xfail_` test unexpectedly passed → the bug looks fixed. Promote it: rename
  `xfail_<name>` → `test_<name>` so it becomes a hard regression guard.
- **SKIP** — a test that calls `skip "<reason>"` (e.g. it needs setup the harness can't create here).

### Known latent bugs currently pinned
1. **Partial-upgrade STF URL blanking** — `patch/1.4.sh:97` substitutes an undefined `$url`, blanking
   mcloud's `STF_URL`. `patch/2.0.sh:85` later repairs it, so a *complete* upgrade is fine — but an
   upgrade interrupted between 1.4 and 2.0 leaves the mobile farm broken.
   (`xfail_partial_upgrade_through_1_4_blanks_mcloud_stf_url`)
2. **Swallowed sub-installer failures** — `patch/2.0.sh`–`2.5.sh` call `*/zebrunner.sh setup` without
   checking `$?`, so a failing sub-installer is masked and the version marker is still written.
   (`xfail_subinstaller_failure_aborts_upgrade`)
3. **Lexicographic version gate** — the patch guard uses `[[ TARGET > SOURCE ]]` (string compare),
   which breaks once a minor version reaches two digits (`1.10` < `1.9`).
   (`xfail_version_compare_is_numeric`)
4. **Single-variable restart gate** — `upgrade()`'s restart decision keys off the hard-coded `p2_5`
   variable (`zebrunner.sh:538`); appending a patch without bumping it misfires the gate.
   (documented as a skip; needs an appended patch to demonstrate)

## Failure artifacts

On any failure (or with `KEEP_SANDBOX=1`) the runner writes to `test/artifacts/<suite>/<test>/`:

- `containers.txt` — fake-docker call log (live: `docker ps -a` + health)
- `default.conf` — the rendered reverse-proxy config
- `nginx-t.txt` — live `nginx -t`, or the dockerless structural lint
- `migration-trace.txt` — migrations applied in order + final `ZBR_VERSION` + a diff of `settings.env`
  vs the seed + submodule script invocations
- `settings.env`, `env`, `sandbox-path.txt` — raw snapshots and the path to the preserved sandbox

## Adding a test / fixture

- Add a `test_<name>` (or `xfail_<name>`) function to a file in `test/suites/`. Call
  `make_sandbox [seed]` to get a fresh sandbox (`$SANDBOX`), `cd "$SANDBOX"`, drive the real scripts
  with `run_cmd`, and assert with the helpers in `test/helpers/assert.sh`.
- If a patch starts rewriting a new submodule template, add that `*.original` (with the literal lines
  the `replace()` calls target) under `test/fixtures/submodules/<component>/`.
- Seeds (a prior install's `backup/settings.env`) live in `test/fixtures/settings/`.

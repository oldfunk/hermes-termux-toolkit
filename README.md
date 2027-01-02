# hermes-termux-toolkit

> **简体中文** · [English](#english)

从官方稳定版源码在 Termux 上安装 / 更新 Hermes Agent 的轻量工具集：串行构建、自检、回滚、doctor 分级诊断。绕过官方在 Termux 上不可用的 `hermes update`（硬拒绝）和滞后的 apt 包，直接拉取官方稳定版源码构建。

**是非官方项目**，与 Nous Research 无隶属关系。代码只从官方仓库 `NousResearch/hermes-agent` 拉取；官方路径能跑通时请优先用官方路径。

## 为什么存在

| 官方路径在 Termux 的问题 | 本工具的做法 |
|---|---|
| `hermes update` 直接拒绝（apt-termux） | 拉官方稳定版源码 tarball 本地构建 |
| apt 包 `hermes-agent` 滞后且不可自修 | 任意官方稳定 tag，`current` 符号链接原子切换 |
| 并行 `uv sync` 撞 Android 子进程上限必失败，连构建都完不成 | 默认锁 1 串行：`UV_CONCURRENT_*=1`、`CARGO/MAKEFLAGS=1`；`--fast`（并发 2）仅在系统关闭子进程监控时放行 |
| 一堆看似报错的警告（`vunknown`、`install out of sync`、`nemo_relay` 缺失）吓退用户、误导排障 | `hermes-doctor` 分级：`[OK] / [EXPECTED] / [FIXABLE] / [WARN]`，每条给结论而非只报错 |

还顺手修了三个不修就会翻车的坑（详见脚本注释）：

1. **pipefail 误报**：`hermes --version \| head` 在 `set -o pipefail` 下因 BrokenPipe 误报 `EXIT:1`，让用户以为升级失败。改为先落文件再打印。
2. **预 GKI 设备 marker 穿透**：老内核（无 `-android` 字样的预 GKI 内核，例如 Android 12 上的 4.x 内核）的 `platform_release` 里没有 `android`，上游 `'android' not in platform_release` 的门控被穿透，uv 会去解析 manylinux 的 `nemo-relay`/`quickjs-ng` wheel，装到 Bionic 上必然失败。脚本检测后给 marker 加 `sys_platform != 'android'`，与上游意图一致；GKI 设备和非 Android 平台为 no-op。
3. **下载完整性**：手机 Wi-Fi 慢且易断——可续传下载（`curl -C -`，重试 5 次）+ gzip 完整性校验 + tarball 顶层目录核对；校验锚点绑官方仓库，任何截断都会被拦下而不是带病解压。

## 快速开始（一行装好，其余全是一条命令）

```bash
curl -fsSL https://raw.githubusercontent.com/oldfunk/hermes-termux-toolkit/main/install.sh | bash
```

装完就有 `hermes-termux` 命令（像官方 `hermes update` 那样用子命令）：

```bash
hermes-termux install            # 首次安装（= 更新同一引擎）
hermes-termux update             # 更新到最新稳定版；切换后自动重启网关并拉起当前会话
hermes-termux update --no-switch # 只构建+自检，不切换
hermes-termux update --no-restart-gateway # 只切换，不重启网关
hermes-termux update --no-wake-session    # 重启网关但不自动续跑会话
hermes-termux wake-session       # 手动拉起会话（重启后；默认 $HERMES_SESSION_ID）
hermes-termux update --fast      # 并发 2（仅当系统关闭子进程监控时放行，见下）
hermes-termux doctor             # 分级自检；hermes-termux doctor --fix 顺手修配置残留
hermes-termux status             # 看当前版本 / 已构建版本 / 上游最新
hermes-termux rollback           # 回滚到上一个版本（或 hermes-termux rollback <TAG>）
hermes-termux restart-gateway    # 按版本感知安全重启网关（走 hermes gateway restart --detach）
```
切换后网关仍跑旧代码，用 `hermes-termux restart-gateway` 加载新版本；它先关掉按需网关的空闲自退（`gateway.unmanaged_idle_exit_seconds=0`），再交给 Hermes 自己的 CLI 完成替换，不要在 Hermes 对话会话里手杀旧 PID。`hermes-termux status` 会显示网关**实际加载**的版本（`status`/`doctor` 读进程环境里的 `HERMES_RELEASE`（wrapper 导出）或 `/proc/<pid>/maps`，不轻信 argv）。想一次性完成切换和重启，用 `hermes-termux update`：现在默认在切换后自动重启网关；如果设置了 `HERMES_SESSION_ID`（在 Hermes 会话里运行时会自动设置），它会在重启前用 `setsid` 启动一个续跑助手（`hermes-wake-session.sh`），等旧网关 PID 退出、新网关健康后，用 `hermes chat --resume <会话 id> -Q -q <续跑提示>` 往同一会话提交一条续跑消息，聊天会自动被拉起，不必手动重发。日志：`~/hermes-src/logs/wake-session.log`。不想要自动重启/自动续跑：`--no-restart-gateway` / `--no-wake-session`；自定义续跑提示：`--wake-prompt`。手动重启仍可用 `hermes-termux restart-gateway`（可配 `--wake-session <id>`）。

手动方式（不用一行脚本）：`pkg install -y uv git curl clang rust build-essential pkg-config libjpeg-turbo libtiff libwebp libheif` → `git clone https://github.com/oldfunk/hermes-termux-toolkit.git` → `ln -sf ~/hermes-termux-toolkit/bin/hermes-termux.sh $PREFIX/bin/hermes-termux` → `hermes-termux install`。底层脚本 `bin/hermes-termux-update.sh` 等仍可直接调用。前置缺任何一个都会在构建中途以“找不到头文件/编译器”的形式失败——一行脚本已自动检查并补齐这一整套。

**手机上构建慢是肯定的，请先有预期**：冷的串行构建在较新手机上也要几十分钟，老设备更久；单个大 crate（如 Rust 扩展）编译几分钟没有新日志属正常，不是卡死。终端里有进度条显示当前正在编译的包；日志停在某一行不动时，先看进程还在不在跑，再下结论。`--fast` 并发 2 只在系统关闭子进程监控时才放行（否则拒绝并说明），默认仍是锁 1 的串行——放开到 4 路在实测中会被系统静默杀掉、留下半成品。

回滚仅代码；DB 迁移单向，必要时配合升级前备份：

升级前会自动备份吗？不会自动改用户数据——`hermes-termux-update.sh` 只管代码构建与切换，**从不触碰 `~/.hermes`**（配置、state.db、auth、skills 都留在原地，由 Hermes 自己迁移）。强烈建议首次切换新版本前手动备份一次：

```bash
tar -czf ~/hermes-backups/hermes-home-pre-$(date +%Y%m%d).tar.gz \
  -C ~ --exclude=.hermes/cache --exclude=.hermes/installs \
       --exclude=.hermes/logs --exclude=.hermes/audio_cache \
       --exclude=.hermes/image_cache \
  .hermes
```

## 目录布局

```
~/hermes-src/
├── bin/uv                  # 可选：自带 uv（否则用 pkg 的 uv，脚本自动发现）
├── releases/<TAG>/         # 每版一份源码 + .venv，互不影响
│   ├── pyproject.toml
│   └── .venv/bin/hermes
├── current -> releases/<TAG>   # 原子切换点
└── logs/
$PREFIX/bin/hermes          # wrapper: exec current/.venv/bin/python -m hermes_cli.main "$@"
                            # （argv 形状是 .bashrc / Termux:Boot 自启脚本 pgrep 的依据，别改）
~/.hermes/                  # 用户数据原样保留（Hermes 自己的 HOME）
```

## doctor 分级说明

| 级别 | 含义 | 例子 |
|---|---|---|
| `[OK]` | 健康 | 网关在跑、9120 返回 302、配置干净 |
| `[EXPECTED]` | 源码部署必然现象，**不是故障**，不要为了消警告去重装 | `vunknown`、`install out of sync`（系统工具在 PATH、只是没进 Hermes pm store）、`nemo_relay` 缺失（Termux 无 Bionic wheel，上游 marker 故意排除，自动回退 no-op） |
| `[FIXABLE]` | 配置残留，doctor 给出一行修复命令，`--fix` 可直接执行 | `hooks_auto_accept` 放错层级（被当成 hook 事件名警告）、Athena 平台插件 nag（`.env` 同时有 HF_TOKEN+GITHUB_TOKEN 时启动提醒；建议 `plugins.disabled` 静默，不必装） |
| `[WARN]` | 值得看一眼、非阻塞 | 网关没跑、cmdline 没指向 current、9120 没起来 |

## 已知事项

- `hermes --version` 显示 `vunknown` / `Install method: unknown`：源码部署无 stamp，正常，release 目录名才是版本。
- 每次 CLI 仍可能打印 `install out of sync (ffmpeg/npm/ripgrep)`：它们走系统 PATH（`pkg` 的版本通常更新），只是没登记进 Hermes 的 pm store。**不要**为此跑 `hermes pm install`——会让工具链双份并存。
- `nemo_relay` 的 `ModuleNotFoundError`：Termux 必然，relay 自动 no-op，详见 doctor。
- 切换后必须重启网关才生效；同一 `~/.hermes` 绝不能双网关。
- 前置（官方源）：`uv git curl clang rust build-essential pkg-config libjpeg-turbo libtiff libwebp libheif`（一行脚本自动补齐）。不要把 apt 源换成第三方镜像来“加速”——供应链完整性优先。
- **手机构建慢是常态**：冷串行构建几十分钟起步，老设备更久；单个 crate 编译期间日志可以几分钟不动，用进度条/进程状态判断，别误判为卡死。
- 并发默认锁 1；`--fast`（2）仅在子进程监控关闭时放行，监控开启时脚本拒绝并解释（并行构建可能被系统静默杀掉）。

## 给 agent 的 skill

仓库附带一份轻量 skill（`skill/hermes-termux-update/SKILL.md`），内容为结论与步骤（何时用、先查状态、警告分级、双网关红线），无任何设备专属信息。Hermes 用户可把它拷到 `~/.hermes/skills/hermes-termux-update/`，之后让 agent 以它为准更新 Hermes 自身；脚本仍是执行层，skill 只管判断。

## 许可证

MIT。见 [LICENSE](LICENSE)。

---
<a id="english"></a>

# hermes-termux-toolkit (English)

A lightweight toolkit to install / update Hermes Agent on Termux from the official stable source release: serial builds, self-checks, rollback, and a graded doctor diagnosis. It bypasses the official Termux paths that don't work — `hermes update` (hard-refuses on Termux) and the lagging apt package — by building the official stable source tarball locally.

**Unofficial project**, not affiliated with Nous Research. Code is pulled only from the official `NousResearch/hermes-agent` repository. If the official path works for you, prefer it.

## Why this exists

| Official-path problem on Termux | What this toolkit does |
|---|---|
| `hermes update` hard-refuses (apt-termux) | Downloads the official stable source tarball and builds locally |
| `hermes-agent` apt package lags and can't be self-fixed | Any official stable tag; atomic `current` symlink switch |
| Parallel `uv sync` blows Android's child-process budget and never finishes | Serial by default (`UV_CONCURRENT_*=1`, `CARGO/MAKEFLAGS=1`); `--fast` (2) only when system child-process monitoring is off |
| Alarming warnings (`vunknown`, `install out of sync`, missing `nemo_relay`) scare users and mislead debugging | `hermes-doctor` grades findings: `[OK] / [EXPECTED] / [FIXABLE] / [WARN]`, each with a conclusion, not just an error |

Three more traps are fixed (see script comments for details):

1. **pipefail false alarm**: `hermes --version | head` under `set -o pipefail` exits 1 via BrokenPipe even on success, making users believe the upgrade failed. Capture to a file first, then print.
2. **Pre-GKI marker slip-through**: on old kernels without `-android` in `platform_release` (a pre-GKI kernel, e.g. a 4.x kernel on Android 12), upstream's `'android' not in platform_release` gate lets the linux/aarch64 arm match, so uv resolves manylinux wheels for `nemo-relay`/`quickjs-ng` that cannot install on Bionic. The script detects this and adds a `sys_platform != 'android'` guard, matching upstream intent. No-op on GKI devices and non-Android.
3. **Download integrity**: phone Wi-Fi is slow and flaky — resumable download (`curl -C -`, 5 retries) + gzip integrity check + top-level directory verification. Truncation is caught instead of extracting a corrupt tree.

## Quick start (one line to install, one command per job)

```bash
curl -fsSL https://raw.githubusercontent.com/oldfunk/hermes-termux-toolkit/main/install.sh | bash
```

That gives you a `hermes-termux` command (subcommands, like the official `hermes update`):

```bash
hermes-termux install            # first install (same engine as update)
hermes-termux update             # latest stable; restarts gateway + wakes this chat
hermes-termux update --no-switch # build + check only, no switch
hermes-termux update --no-restart-gateway  # switch, leave the gateway running
hermes-termux update --no-wake-session     # restart without waking the chat
hermes-termux wake-session       # resume a session after a manual restart (default: $HERMES_SESSION_ID)
hermes-termux update --fast      # concurrency 2 (only if system monitoring is off)
hermes-termux doctor             # graded self-check; add --fix to apply remedies
hermes-termux status             # current / built / newest upstream at a glance
hermes-termux rollback           # previous release (or hermes-termux rollback <TAG>)
hermes-termux restart-gateway    # version-aware restart via `hermes gateway restart --detach`
```
After switching, the running gateway still has the old code loaded. Use `hermes-termux restart-gateway`: it disables on-demand idle retirement (`gateway.unmanaged_idle_exit_seconds: 0`) and delegates the replacement to Hermes' own CLI. Never hand-kill the old PID from inside a Hermes chat session — its owner-death `process_supervisor.sh` reaps the agent's tool processes. `status` and `doctor` verify the *loaded* release from the gateway process's `HERMES_RELEASE` (exported by the wrapper) or `/proc/<pid>/maps`, not from argv. `hermes-termux update` restarts the gateway after a successful switch by default. When `HERMES_SESSION_ID` is set (it is inside a Hermes chat), it first spawns a detached `hermes-wake-session.sh` helper; once the old gateway PID is gone and the new one is healthy, the helper runs `hermes chat --resume <session-id> -Q -q <prompt>`, which submits a continuation turn into the same session so the chat resumes without the user resending. Opt out with `--no-restart-gateway` / `--no-wake-session`; override the prompt with `--wake-prompt`. Log: `~/hermes-src/logs/wake-session.log`.

Manual route (no one-liner): `pkg install -y uv git curl clang rust build-essential pkg-config libjpeg-turbo libtiff libwebp libheif` → `git clone https://github.com/oldfunk/hermes-termux-toolkit.git` → `ln -sf ~/hermes-termux-toolkit/bin/hermes-termux.sh $PREFIX/bin/hermes-termux` → `hermes-termux install`. The scripts in `bin/` remain directly callable. Missing any prerequisite fails mid-build (no compiler / missing headers) — the one-liner checks and installs the full set.

**Phone builds are slow, full stop — set expectations first**: a cold serial build takes tens of minutes on a recent phone and longer on old hardware; a single large crate can compile for minutes with no new log lines. That is not a hang. The terminal progress bar shows the crate currently compiling; if the log looks frozen, check the build process is alive before concluding anything. `--fast` (concurrency 2) is only honored with system child-process monitoring off (otherwise refused with an explanation); the default stays at serial 1 — 4-way builds were observed being silently killed, leaving a half-built tree.

Rollback is code-only; DB migrations are one-way — restore the pre-upgrade backup if needed.

Does it auto-back up? No — `hermes-termux-update.sh` only builds and switches code; it **never touches `~/.hermes`** (config, state.db, auth, skills stay put and are migrated by Hermes itself). Back up manually before switching to a new version for the first time:

```bash
tar -czf ~/hermes-backups/hermes-home-pre-$(date +%Y%m%d).tar.gz \
  -C ~ --exclude=.hermes/cache --exclude=.hermes/installs \
       --exclude=.hermes/logs --exclude=.hermes/audio_cache \
       --exclude=.hermes/image_cache \
  .hermes
```

## Layout

```
~/hermes-src/
├── bin/uv                  # optional bundled uv (else the pkg uv is auto-detected)
├── releases/<TAG>/         # one source tree + .venv per version, independent
│   ├── pyproject.toml
│   └── .venv/bin/hermes
├── current -> releases/<TAG>   # atomic switch point
└── logs/
$PREFIX/bin/hermes          # wrapper: exec current/.venv/bin/python -m hermes_cli.main "$@"
                            # (argv shape is what .bashrc / Termux:Boot autostart pgrep expects — don't change it)
~/.hermes/                  # user data, untouched (Hermes' own HOME)
```

## Doctor grades

| Grade | Meaning | Examples |
|---|---|---|
| `[OK]` | Healthy | Gateway running, 9120 returns 302, config clean |
| `[EXPECTED]` | Inherent to a source deploy — **not a fault**; don't reinstall to chase it | `vunknown`, `install out of sync` (system tools on PATH, just not in Hermes' pm store), missing `nemo_relay` (no Bionic wheel; upstream marker excludes Android on purpose; relay no-ops) |
| `[FIXABLE]` | Config residue with a one-line `hermes config` remedy; `--fix` applies it | `hooks_auto_accept` in the wrong nesting (warns as an unknown hook event), Athena platform-plugin nag (warns at startup when `.env` has both HF_TOKEN and GITHUB_TOKEN; silence via `plugins.disabled`, don't install it), on-demand `--idle-exit` retirement (disable via `gateway.unmanaged_idle_exit_seconds: 0`) |
| `[WARN]` | Worth a look, non-blocking | Gateway down, **loaded** release stale vs `current`, two gateways, 9120 silent |

## Known behaviors

- `hermes --version` shows `vunknown` / `Install method: unknown`: normal for a source deploy (no install stamp); the release directory name is the version.
- CLI runs may still print `install out of sync (ffmpeg/npm/ripgrep)`: they resolve via the system PATH (usually newer `pkg` builds) and are simply unregistered in Hermes' pm store. Do **not** run `hermes pm install` to silence it — that duplicates the toolchain.
- `nemo_relay` `ModuleNotFoundError`: inevitable on Termux; relay no-ops automatically. See doctor.
- `hermes-termux update` restarts the gateway by default and, when `HERMES_SESSION_ID` is set, schedules a wake helper that submits a continuation turn to that session after the restart. Opt out with `--no-restart-gateway` or `--no-wake-session`; never run two gateways against the same `~/.hermes`.
- Prerequisites (official repos): `uv git curl clang rust build-essential pkg-config libjpeg-turbo libtiff libwebp libheif` (the one-liner installs the full set). Don't point apt at third-party mirrors to "speed things up" — supply-chain integrity first.
- **Slow phone builds are normal**: cold serial builds take tens of minutes at least, longer on old devices; a single crate may compile for minutes with a static log. Judge by the progress bar / live process, not by log growth.
- Concurrency defaults to serial 1; `--fast` (2) is honored only with child-process monitoring off and refused with an explanation otherwise (parallel builds can be silently killed).

## Skill for agents

The repo ships a lightweight skill (`skill/hermes-termux-update/SKILL.md`): conclusions and steps only (when to use it, check status first, warning grades, never-two-gateways rule), no device-specific facts. Hermes users can copy it to `~/.hermes/skills/hermes-termux-update/` so their agent updates Hermes itself by the book; the scripts stay the execution layer, the skill is the judgment layer.

## License

MIT. See [LICENSE](LICENSE).

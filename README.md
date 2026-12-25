# hermes-termux-toolkit

> **简体中文** · [English](#english)

从官方稳定版源码在 Termux 上安装 / 更新 Hermes Agent 的轻量工具集：串行构建、自检、回滚、doctor 分级诊断。绕过官方在 Termux 上不可用的 `hermes update`（硬拒绝）和滞后的 apt 包，直接拉取官方稳定版源码构建。

**是非官方项目**，与 Nous Research 无隶属关系。代码只从官方仓库 `NousResearch/hermes-agent` 拉取；官方路径能跑通时请优先用官方路径。

## 为什么存在

| 官方路径在 Termux 的问题 | 本工具的做法 |
|---|---|
| `hermes update` 直接拒绝（apt-termux） | 拉官方稳定版源码 tarball 本地构建 |
| apt 包 `hermes-agent` 滞后且不可自修 | 任意官方稳定 tag，`current` 符号链接原子切换 |
| 并行 `uv sync` 撞 Android 子进程上限必失败，连构建都完不成 | 全串行：`UV_CONCURRENT_*=1`、`CARGO/MAKEFLAGS=1` |
| 一堆看似报错的警告（`vunknown`、`install out of sync`、`nemo_relay` 缺失）吓退用户、误导排障 | `hermes-doctor` 分级：`[OK] / [EXPECTED] / [FIXABLE] / [WARN]`，每条给结论而非只报错 |

还顺手修了三个不修就会翻车的坑（详见脚本注释）：

1. **pipefail 误报**：`hermes --version \| head` 在 `set -o pipefail` 下因 BrokenPipe 误报 `EXIT:1`，让用户以为升级失败。改为先落文件再打印。
2. **预 GKI 设备 marker 穿透**：Android 12 等老内核（无 `-android` 字样）的 `platform_release` 里没有 `android`，上游 `'android' not in platform_release` 的门控被穿透，uv 会去解析 manylinux 的 `nemo-relay`/`quickjs-ng` wheel，装到 Bionic 上必然失败。脚本检测后给 marker 加 `sys_platform != 'android'`，与上游意图（#76469）一致；GKI 设备和非 Android 平台为 no-op。
3. **下载完整性**：手机 Wi-Fi 慢且易断——可续传下载（`curl -C -`，重试 5 次）+ gzip 完整性校验 + tarball 顶层目录核对；校验锚点绑官方仓库，任何截断都会被拦下而不是带病解压。

## 快速开始

```bash
# 1) 前置：Termux 官方源装 uv 与 git（不要用第三方源覆盖官方源）
pkg install -y uv git curl

# 2) 克隆本仓库（脚本在 bin/）
git clone https://github.com/oldfunk/hermes-termux-toolkit.git
cd hermes-termux-toolkit/bin

# 3) 拉最新稳定版、串行构建、自检、切换（约数分钟，取决于网络）
./hermes-termux-update.sh            # 或指定版本 ./hermes-termux-update.sh v1.1.1

# 4) 只构建不切换，先看自检结果
./hermes-termux-update.sh v1.1.1 --no-switch

# 5) 重启网关加载新代码（顺序：先停旧 PID，再起新；不要双网关）
hermes gateway run --quiet

# 6) 自检（分级输出；[EXPECTED] 是源码部署的正常现象，不是故障）
./hermes-doctor.sh
./hermes-doctor.sh --fix             # 顺便修复 [FIXABLE] 的配置残留
```

回滚（仅代码；DB 迁移单向，必要时配合升级前备份）：

```bash
./hermes-rollback.sh v1.1.0
```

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
- 前置只需 `pkg install uv git curl`（官方源）。不需要也不应把 apt 源换成第三方镜像来“加速”——供应链完整性优先。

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
| Parallel `uv sync` blows Android's child-process budget and never finishes | Fully serial: `UV_CONCURRENT_*=1`, `CARGO/MAKEFLAGS=1` |
| Alarming warnings (`vunknown`, `install out of sync`, missing `nemo_relay`) scare users and mislead debugging | `hermes-doctor` grades findings: `[OK] / [EXPECTED] / [FIXABLE] / [WARN]`, each with a conclusion, not just an error |

Three more traps are fixed (see script comments for details):

1. **pipefail false alarm**: `hermes --version | head` under `set -o pipefail` exits 1 via BrokenPipe even on success, making users believe the upgrade failed. Capture to a file first, then print.
2. **Pre-GKI marker slip-through**: on old kernels without `-android` in `platform_release` (e.g. Android 12), upstream's `'android' not in platform_release` gate lets the linux/aarch64 arm match, so uv resolves manylinux wheels for `nemo-relay`/`quickjs-ng` that cannot install on Bionic. The script detects this and adds a `sys_platform != 'android'` guard, matching upstream intent (#76469). No-op on GKI devices and non-Android.
3. **Download integrity**: phone Wi-Fi is slow and flaky — resumable download (`curl -C -`, 5 retries) + gzip integrity check + top-level directory verification. Truncation is caught instead of extracting a corrupt tree.

## Quick start

```bash
# 1) Prerequisites: uv + git from the official Termux repos
pkg install -y uv git curl

# 2) Clone this repo (scripts live in bin/)
git clone https://github.com/oldfunk/hermes-termux-toolkit.git
cd hermes-termux-toolkit/bin

# 3) Fetch latest stable, build serially, self-check, switch (minutes, network-dependent)
./hermes-termux-update.sh            # or pin a version: ./hermes-termux-update.sh v1.1.1

# 4) Build + check only, no switch
./hermes-termux-update.sh v1.1.1 --no-switch

# 5) Restart the gateway to load the new code (stop old PID first; never two gateways)
hermes gateway run --quiet

# 6) Self-check (graded output; [EXPECTED] is normal for a source deploy)
./hermes-doctor.sh
./hermes-doctor.sh --fix             # also apply [FIXABLE] config remedies
```

Rollback (code only; DB migrations are one-way — restore the pre-upgrade backup if needed):

```bash
./hermes-rollback.sh v1.1.0
```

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
| `[FIXABLE]` | Config residue with a one-line `hermes config` remedy; `--fix` applies it | `hooks_auto_accept` in the wrong nesting (warns as an unknown hook event), Athena platform-plugin nag (warns at startup when `.env` has both HF_TOKEN and GITHUB_TOKEN; silence via `plugins.disabled`, don't install it) |
| `[WARN]` | Worth a look, non-blocking | Gateway down, cmdline not pointing at `current`, 9120 silent |

## Known behaviors

- `hermes --version` shows `vunknown` / `Install method: unknown`: normal for a source deploy (no install stamp); the release directory name is the version.
- CLI runs may still print `install out of sync (ffmpeg/npm/ripgrep)`: they resolve via the system PATH (usually newer `pkg` builds) and are simply unregistered in Hermes' pm store. Do **not** run `hermes pm install` to silence it — that duplicates the toolchain.
- `nemo_relay` `ModuleNotFoundError`: inevitable on Termux; relay no-ops automatically. See doctor.
- Restart the gateway after switching; never run two gateways against the same `~/.hermes`.
- Prerequisites are just `pkg install uv git curl` from the official repos. Don't point apt at third-party mirrors to "speed things up" — supply-chain integrity first.

## License

MIT. See [LICENSE](LICENSE).

# Personal Server Setup Guide (Ubuntu 24.04 LTS, NVIDIA, Xorg)

Reproducible end-to-end setup for a single-user personal server running Ubuntu 24.04 LTS on NVIDIA hardware (RTX 5090 confirmed), exposed to the public internet through a router DMZ, administered over SSH, with unattended remote desktop through [my own RustDesk fork](https://github.com/BigBIueWhale/rustdesk_fork) (direct IP only, PAKE-authenticated, installed separately from this guide).

Every numbered section has a corresponding script under [`scripts/`](./scripts/). Run them in order, one at a time, after a fresh OS install. The scripts are defensive: each one validates its preconditions, fails loud on anything unexpected, never silently. Re-running a finished step is a no-op (idempotent).

This guide is intentionally **Xorg-only**. Wayland is not supported. See [§0](#0-why-xorg-only).

Every package and downloaded asset is **pinned to an exact version** in [`scripts/lib/versions.sh`](./scripts/lib/versions.sh) — with one deliberate exception, the NVIDIA driver, which is branch-pinned so its DKMS source and userspace track the same driver point release (see [§0a](#0a-version-pinning)). Same input → same output. To upgrade a component, edit one line there.

---

## Hardware prerequisites (read this first)

This box is a hybrid-graphics build: discrete NVIDIA GPU (RTX 5090) **plus** a CPU with an integrated GPU (iGPU). **Both are required**, and they have non-interchangeable roles.

**The monitor — and the EDID DisplayPort emulator from [§14](#14-edid-displayport-emulator-hardware) — must be plugged into the motherboard's video output, NOT the GPU's.** Repeat: cable into the motherboard's back-panel HDMI/DisplayPort, not the RTX's outputs.

Reasons this matters:

- With the display on the iGPU, the desktop renders through the iGPU and the NVIDIA card stays **idle** for compute. This is what makes the [§0](#0-why-xorg-only) measurement of "Xorg uses ~4 MiB of VRAM" hold true. Cable into the GPU instead and Xorg starts eating real VRAM and contending with compute workloads for the card's 1.79 TB/s memory-bandwidth budget — bandwidth that exists to feed the GPU's compute units, not to draw a stationary login screen at 60 Hz.
- With no iGPU at all (Intel "F" SKUs like `13900KF`, AMD CPUs without integrated graphics, or anything pre-iGPU), this guide does not apply — graphics will be forced through the discrete GPU and the [§0](#0-why-xorg-only) VRAM and bandwidth math breaks. Pick a CPU with an iGPU, or accept the cost.

After install, sanity-check that you got it right: `nvidia-smi` should show **only the Xorg process at a few MiB**, no real workload on the GPU at idle, and `xrandr --listproviders` should list the Intel iGPU as the primary provider for the desktop.

---

## 0. Why Xorg only

**You really want to be on Xorg, not Wayland, on this kind of box.** Two reasons:

1. **Ubuntu has already decided this for us.** Since `gdm3 46.2-1ubuntu1~24.04.1` (in `noble-updates` from 2025-01-20 onward), gdm3 ships [`Prefer-Xorg-for-all-Nvidia-versions.patch`](https://bugs.launchpad.net/ubuntu/+source/gdm3/+bug/2080498) which forces Xorg as the default user session for any NVIDIA driver ≥ 510. The 595 driver this guide installs matches that rule, so Ubuntu writes `PreferredDisplayServer=xorg` into the runtime GDM config at every boot. Fighting it is fragile and pointless.

2. **Wayland breaks unattended remote-desktop, and the only workaround is invasive.** RustDesk connects to the X server directly under Xorg. Under Wayland it goes through `xdg-desktop-portal`'s `RemoteDesktop` / `ScreenCast` consent dialog on every connection — and the freedesktop spec's only persistence mechanism is a single-use `restore_token` that gets invalidated on any display-topology change (e.g., HDMI hotplug, EDID change). Far too fragile for a real headless server.

   I wrote and extensively audited the workaround: **[BigBIueWhale/ubuntu_patch_unattended_access](https://github.com/BigBIueWhale/ubuntu_patch_unattended_access)**. It's a source-level rebuild of `xdg-desktop-portal-gnome` that auto-clicks "Share" on every consent dialog (plus auto-picks the first monitor and force-enables "Allow Remote Interaction"). **It works.** I have it running on my other personal server. I would still not recommend it on a DMZ-exposed box. Lessons from the audit, so you can decide for yourself:

   - The patch auto-approves **every** caller of `org.freedesktop.impl.portal.RemoteDesktop` / `ScreenCast`, not just RustDesk. The GNOME backend uses `app_id` only for the dialog *heading text*, never for any access decision — so there is no scoping mechanism the patch could leave intact even in principle. Any flatpak or snap you ever install gains silent screen-capture and keystroke-injection through the portal, with no UI prompt. On stock GNOME the same flatpak would have to social-engineer you into clicking Share.
   - The patch is a `meson` source rebuild against the matching upstream tag, then `ninja install` over `/usr/libexec/xdg-desktop-portal-gnome`. It must be `apt-mark hold`-pinned, otherwise the next `apt upgrade` of `xdg-desktop-portal-gnome` silently reverts it. Forgetting the hold across point releases also risks ABI breakage if `libgtk-4` / `libadwaita` change the dialog APIs the patch hooks into.
   - It only ever matters if you're on Wayland in the first place. The portal is a session-bus service, never reachable from the network — so a remote attacker who has not already obtained code execution as the desktop user cannot hit it whether the patch is on or off.
   - Reversible in one shot via `sudo apt install --reinstall xdg-desktop-portal-gnome`, then `sudo apt-mark unhold xdg-desktop-portal-gnome`.

   The trade is: take on attack surface (any local untrusted process can silently screen-cast + inject input) to gain a feature that simply *exists by default* on Xorg. There is no upside on this hardware. **Stay on Xorg.**

VRAM cost of Xorg on this hardware is negligible: measured ~4 MiB on idle RTX 5090 — but **only because the display is wired into the iGPU's motherboard output** (see [Hardware prerequisites](#hardware-prerequisites-read-this-first) above). The desktop renders through the Intel iGPU and the NVIDIA card stays free for compute. Cable into the GPU instead and the "Xorg eats VRAM" folklore becomes real.

The first runtime check in this repo — [`scripts/01_validate_xorg_session.sh`](./scripts/01_validate_xorg_session.sh) — refuses to proceed if `XDG_SESSION_TYPE` is anything but `x11`. Run it after every login before doing anything else.

---

## 0a. Version pinning

Every apt package and every downloaded asset is pinned in [`scripts/lib/versions.sh`](./scripts/lib/versions.sh):

| Component | Pin |
|---|---|
| NVIDIA driver (branch-pinned) | `nvidia-driver-595-open` + `nvidia-dkms-595-open` (branch 595); one DKMS provider, rebuilt for HWE kernels by the standard package hooks |
| CUDA Toolkit | `cuda-toolkit-13-2 = 13.2.2-1` |
| Docker CE + plugins | Engine/CLI `29.10.2`; containerd `2.4.3` (runc `1.5.3`); Buildx `0.39.1`; Compose `5.8.1` (exact Docker noble package revisions in `versions.sh`) |
| NVIDIA Container Toolkit | `nvidia-container-toolkit = 1.20.3-1` (and matching libs) |
| OpenAI Codex CLI | `0.177.1` standalone release, and the same release on Codex's own local app-server daemon; default model `gpt-6.2-sol` |
| Linux kernel | Not pinned: Ubuntu's HWE line, through `linux-generic-hwe-24.04`. [§19](#19-kernel-security-gate) proves from the running kernel's own code that it is safe to expose |

Install scripts source this file via `load_versions` (in [`scripts/lib/common.sh`](./scripts/lib/common.sh)) and pass the pins straight into `apt-get install -y package=version`. Downloads are SHA-256-verified against the same pins. The Docker installer refuses an installed component newer than its tested pin with an explicit stale-pin error; it never silently downgrades a newer host to make the file agree with reality.

This means: a fresh install on the exact same Ubuntu 24.04 LTS lands at the exact same software stack as the reference machine — with the single deliberate exception of the NVIDIA driver point release, which tracks the HWE kernel (see below). **No accidental drift.**

To upgrade a component:

1. Edit the pin in `scripts/lib/versions.sh`.
2. Re-run the corresponding install script.
3. Re-run [`network_security/verify_network_security.py`](./network_security/verify_network_security.py) to confirm posture is unchanged.
4. Commit.

NVIDIA is pinned to a **branch**, rather than a frozen point version. `nvidia-driver-595-open`, `nvidia-dkms-595-open` and the userspace utilities must have matching point releases. The standard DKMS kernel/header hooks rebuild that source for each new kernel. On a driver update, DKMS always rebuilds the running and newest kernels; the CUDA repository's dkms 3.4 also rebuilds every other kernel with headers, while Ubuntu's dkms does not. No per-ABI NVIDIA module package holds an old userspace release in place.

This deliberately replaces the earlier prebuilt-provider scheme. On the reference server, an old `linux-modules-nvidia-595-open-7.0.0-34-generic` package required the old driver point release. Unattended upgrades would not remove it, so newer HWE kernels arrived without an NVIDIA module. A single DKMS provider removes that dependency lock. Mixing DKMS and prebuilt providers previously caused a different failure; script 06 removes the competing provider explicitly.

The script adds no APT repository, repository key, pin or hold. Its one update-policy file is the long-standing `/etc/apt/apt.conf.d/51unattended-upgrades-nvidia`, which lets `unattended-upgrades` take the NVIDIA stack from `noble-updates` `restricted` and `multiverse`, because some driver releases never reach `noble-security`. A driver update can still require a reboot to replace the currently loaded module; `--check` reports that condition. The branch remains overridable with `DRIVER_BRANCH`.

---

## 1. BIOS / UEFI Settings

[![BIOS settings on ASUS Z890](./bios_settings.jpg)](./bios_settings.jpg)

Set these in your BIOS before installing Ubuntu. The screenshot above (also at [`bios_settings.jpg`](./bios_settings.jpg) — click to open full-size) shows them on an ASUS Z890 board; equivalent settings exist on other vendors.

| Setting | Value | Why |
|---|---|---|
| `Restore AC Power Loss` | **Power On** | Server boots automatically after a power outage. |
| `OS Type` | **Other OS** | Avoids Microsoft-key-only Secure Boot enforcement on ASUS boards. |
| `Secure Boot Mode` | **Custom** | With keys cleared, Secure Boot is effectively off — required for the NVIDIA proprietary kernel module to load without signature workarounds. |
| `Fast Boot` | **Disabled** | Gives the OS firmware enough time to enumerate the GPU; some boards drop the discrete GPU from POST under Fast Boot. |

Save and exit, then install Ubuntu.

---

## 2. Operating System

Install **Ubuntu Desktop 24.04 LTS** from the official ISO.

### Reference inputs (version pins for auditability)

These are the exact bytes used to bootstrap this box. Pinned for byte-level reproducibility. The README does not cover *how* to download or write them — that is your problem and there are a thousand tutorials. The point here is that anyone re-running this guide can verify they started from the same inputs.

| Asset | File | Size (bytes) | Released | URL | SHA-256 |
|---|---|---|---|---|---|
| Ubuntu installer | `ubuntu-24.04.4-desktop-amd64.iso` | 6,655,619,072 | 2026-02-10 | `https://releases.ubuntu.com/24.04.4/ubuntu-24.04.4-desktop-amd64.iso` | `3a4c9877b483ab46d7c3fbe165a0db275e1ae3cfe56a5657e5a47c2f99a99d1e` |
| USB writer (Windows) | `rufus-4.9.exe` | 2,102,632 | 2025-06-15 | `https://github.com/pbatard/rufus/releases/download/v4.9/rufus-4.9.exe` | `497f796e6d076d4855d697965c04626e6d3624658fce3eca82ab14f7414eede2` |

Authoritative SHA-256 sources: the Ubuntu ISO digest is published at `https://releases.ubuntu.com/24.04.4/SHA256SUMS` (signed by `SHA256SUMS.gpg` against Ubuntu CD Image Automatic Signing Key `0xD94AA3F0EFE21092`); the Rufus digest is published in the GitHub release asset metadata at `https://github.com/pbatard/rufus/releases/tag/v4.9`. Both files were verified byte-for-byte against those sources during the reference setup.

A later 24.04.x point release will also work — point releases just bundle accumulated `noble-updates` — but `24.04.4` is the verified-working starting point that these scripts and pins were validated against.

### Live-image install steps

Boot from the USB stick. In the live-image session before installation:

1. **When prompted *"a newer installer is available — Update?"*, click yes.** The updater pulls a newer `ubuntu-desktop-installer` snap. This is fine; it does NOT change the default-display-server policy or the resulting software stack — that's decided post-install by the gdm3 udev rule from [§0](#0-why-xorg-only), regardless of installer version. (We confirmed this empirically during the reference setup.)
2. Choose **"Erase disk and install Ubuntu"** for the install method (this guide assumes a single-purpose box, no dual-boot).
3. Check **"Install third-party software for graphics and Wi-Fi hardware and additional media formats"**. This is critical — it pulls in:
   - **The NVIDIA proprietary driver** out of `multiverse` (the `nvidia-driver-XXX-open` metapackage on the current branch — 595 at time of writing). Without this, the install lands on `nouveau` and `nvidia-smi` is unavailable until you run [§9](#9-nvidia-driver-and-kernel-module) by hand.
   - **Wi-Fi and Bluetooth firmware blobs** that are not in `main`.
   - **Restricted media codecs** (MP3, AAC, H.264 userland) for desktop usability.

   The third-party checkbox may initially select Canonical's prebuilt module provider. Run [§9](#9-nvidia-driver-and-kernel-module) afterwards to establish this repository's single DKMS provider and verify matching modules. Do not keep both providers.

After install completes and the box reboots:

- The session lands at **Xorg automatically.** This is the gdm3 udev rule from [§0](#0-why-xorg-only) detecting the now-loaded `nvidia` kernel module and writing `PreferredDisplayServer=xorg` into `/run/gdm/custom.conf` at every boot. You don't have to do anything to get here — it's the default for any NVIDIA-on-noble-updates install since 2025-01-20. Verify with [§4](#4-validate-xorg-session) before proceeding.
- The **GDM greeter (the login screen itself), however, is still Wayland by default** — that's a separate decision from the user-session policy. RustDesk needs the greeter reachable too, and you'd be locked out remotely if autologin ever fails. We patch that in [§5](#5-gdm-greeter-on-xorg) by uncommenting `WaylandEnable=false` in `/etc/gdm3/custom.conf`.

After the first reboot, log into your account, open a terminal, install the two tools a fresh Ubuntu Desktop lacks and the scripts use, and clone this repository to start running the numbered scripts:

```bash
sudo apt-get update && sudo apt-get install -y git curl
```

---

## 3. Install Claude Code CLI

This is the first install step on purpose. Once Claude Code is running, Claude itself can guide the rest of the setup — read this README, execute the numbered scripts, answer "what does this do and why" turn by turn.

```bash
bash scripts/00_install_claude_code.sh        # run as the desktop user, NOT sudo
```

Reference: [`scripts/00_install_claude_code.sh`](./scripts/00_install_claude_code.sh). Five sub-steps:

1. Install or update via Anthropic's official binary installer at `https://claude.ai/install.sh` — lands the binary at `/home/<user>/.local/bin/claude` and verifies Claude Code 2.1.354 or later, as required for Opus 5.6.
2. Ensure `/home/<user>/.local/bin` is on `PATH` in `/home/<user>/.bashrc` (skipped if any existing `export PATH=` line already references `.local/bin`).
3. Append a marker-bracketed env block to `/home/<user>/.bashrc` (or replace a previous revision's block in place) with eight exports: Opus 5.6 with 1M context (`claude-opus-5-6[1m]`) as the default model for the main session and for every subagent that names no model of its own, Extra-high (`xhigh`) effort, the 128K output ceiling, and the privacy/anti-nag toggles (`DISABLE_ERROR_REPORTING=1`, `CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1`, `DISABLE_FEEDBACK_COMMAND=1`, `CLAUDE_CODE_DISABLE_ORG_MEMORY=1`).
4. Merge twenty-six managed keys into `/home/<user>/.claude/settings.json` (upgrading the previous revision's values) — `model`, `effortLevel: "xhigh"`, `showThinkingSummaries: true`, `permissions.defaultMode: "bypassPermissions"`, `permissions.denyInsteadOfPrompting: true` (a tool call that Claude Code would still stop on an approval prompt is refused at once instead of waiting for a person; it never allows more), `skipDangerousModePermissionPrompt: true`, `switchModelsOnFlag: false`, `feedbackDrafts: "off"`, `feedbackSurveyRate: 0`, `spinnerTipsEnabled: false`, `modelSettings.claude-opus-5-6.autoCompactWindow: 1000000` ([below](#why-auto-compaction-is-set-to-1m)), the seven account-isolation keys [below](#what-stays-out-of-the-claudeai-account), and eight matching `env` settings for effort, default subagent model (not forced), output ceiling, error-reporting / feedback suppression and memory sync. Pre-existing keys you have added are preserved untouched.
5. Create `/home/<user>/.claude/CLAUDE.md` with a one-paragraph adaptive-thinking nudge — Opus 5.6 always uses adaptive reasoning, so a `CLAUDE.md` note biases the per-turn adaptive trigger upward.

### Why Extra-high effort is set in multiple places

The two environment settings cover different launch paths. The settings key
keeps the saved effort value consistent where Claude Code applies it:

- `~/.bashrc` exports — caught by terminal sessions that source bashrc.
- `~/.claude/settings.json` `env` block — caught by GNOME/KDE desktop launchers and IDE-integrated terminals, neither of which source `.bashrc`.
- `~/.claude/settings.json` `effortLevel: "xhigh"` — keeps the same default on older models. Anthropic says this top-level user setting does not apply to Opus 5.5 and newer models; Opus 5.6 defaults to `medium`, and the environment setting above is what selects Extra-high for it.

`CLAUDE_CODE_SUBAGENT_MODEL='claude-opus-5-6[1m]'` is the default model of every subagent that names none; a subagent whose definition names a model (a `model:` line in `~/.claude/agents/*.md`) gets that model. `CLAUDE_CODE_SUBAGENT_MODEL_FORCE` is set to `"0"` in `settings.json` and no longer exported: with `1`, which earlier revisions set, the default overrides even a subagent that names another model, silently (its type still reads as the model it asked for), and an explicit `"0"` also overrides a `FORCE=1` left in a shell started before the upgrade. Subagents inherit the session's thinking configuration, and the `CLAUDE_CODE_EFFORT_LEVEL=xhigh` environment value takes precedence over subagent-specific effort settings.

### Why auto-compaction is set to 1M

The `[1m]` model has a 1M-token context, but Claude Code doesn't fill it by default: its `auto` window summarizes the conversation near 400K tokens to keep long sessions cheaper ([Anthropic's thresholds](https://code.claude.com/docs/en/model-config#default-auto-compact-thresholds)). `modelSettings.claude-opus-5-6.autoCompactWindow: 1000000` moves that to about 967K, so a long session keeps its full history more than twice as long, at the cost of more tokens per request once it is past 400K. It is what `/autocompact 1M` saves; `/autocompact` with no value shows the window in use. It doesn't cover [idle compaction](https://code.claude.com/docs/en/settings-reference#idlecompaction), a separate Claude Code default that this installer leaves on: a conversation past 200K tokens that sits idle for about an hour is still summarized.

Claude Code saves the size per model version, under the model's name without `[1m]`, so a new Opus starts on `auto` again: when the default model changes here, this key has to change with it. Only this one key is managed. Other models' entries, and an effort level `/effort` saved for Opus 5.6, stay as they are.

### What stays out of the claude.ai account

The threat here is someone who takes over the claude.ai account from anywhere, without touching this machine. They should find none of this machine's sessions or memory in the account, and be unable to run anything here through it. Sessions on this box run with `bypassPermissions`, so anything the account can push or drive would run unchecked.

| Setting | Effect |
|---|---|
| `autoUploadSessions: false` | Sessions are not mirrored to claude.ai. Transcripts stay in `~/.claude/projects` on this disk. |
| `remoteControlAtStartup: false`, `disableRemoteControl: true` | No Remote Control: no session is relayed through claude.ai/code or driven from it. `claude remote-control`, `--rc` and the in-session toggle are refused. |
| `CLAUDE_CODE_DISABLE_ORG_MEMORY=1` | Auto-memory stays local. Claude Code can sync the memory directory with personal and team memory stores in the account, shared by every machine signed in to it. That sync is switched on server-side, so the client's own off switch is set. |
| `syncClaudeAiSkills: false`, `syncClaudeAiPlugins: false` | Skills and plugins enabled on claude.ai are not downloaded here. A plugin can carry hooks and MCP servers that run on this machine. |
| `disableClaudeAiConnectors: true` | claude.ai's MCP connectors, including any custom remote server added to the account, are not connected here. |
| `enableArtifact: false` | Claude can't publish pages from this machine to the account. |

All seven were checked against Claude Code 2.1.317's own settings schema and code. They change only what the client does. The account's own switches (model training, memory from chats, past-chat search) are set on claude.ai.

`DISABLE_TELEMETRY` and `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` stay unset, as before: they also turn off server-side feature flags, and the second blocks plugin and GitHub traffic the CLI needs.

### Idempotency and refuse-on-tamper guarantees

The official installer updates the Claude Code binary on each run. Configuration writes are decided per managed item:

- **Already-correct → no-op.**
- **Absent → write.**
- **Exactly as the previous revision of the script left it → upgrade in place.** For the `.bashrc` block that means byte-identical to the previous block; for `settings.json`, decided key by key: a managed key holding the value the previous revision wrote (compared type-strictly) is upgraded, so a file where `/model` already set the new model is upgraded too. A key added since the previous revision upgrades only from absent.
- **Anything else → REFUSE LOUDLY** with a precise diagnostic; never silently overwrites and never silently double-applies.

Every managed item is checked before anything changes, the binary update included, so a refusal leaves the machine as it was. A re-run therefore updates the CLI and moves configuration from the previous revision to the current one, and leaves already-correct configuration unchanged. If managed configuration differs in any other way, the script aborts with a message pointing at the conflicting file and field. To recover from a refusal: edit the conflicting region to the expected value (or delete it entirely), then re-run.

After the script finishes, open a NEW shell (or `source ~/.bashrc`), run `claude` to authenticate on first launch, and verify Extra-high effort with the `/effort` slash command — should show `xhigh` in the slider.

A second Claude account on the same machine keeps its own config folder, named by Claude Code's `CLAUDE_CONFIG_DIR`. Run the installer once more with that variable set, for example `CLAUDE_CONFIG_DIR=~/.claude-account2 bash scripts/00_install_claude_code.sh`, so that folder's `settings.json` and `CLAUDE.md` get the same managed keys. The `.bashrc` block and the binary are shared and already current. The undo script handles `~/.claude` only.

To remove the installer-owned configuration later, run `bash scripts/00_install_claude_code_undo.sh 'claude-opus-5-6[1m]'` as the desktop user. It preserves the `~/.local/bin/claude` binary, project history, skills, memory, and unmanaged `settings.json` keys.

---

## 3a. Install OpenAI Codex CLI

Codex is installed with the same opinionated stance as the rest of this repo: one pinned release (for the CLI and for Codex's own local app-server daemon), one exact model slug, one exact config file.

```bash
bash scripts/00_install_codex_cli.sh        # run as the desktop user, NOT sudo
```

Reference: [`scripts/00_install_codex_cli.sh`](./scripts/00_install_codex_cli.sh). The script does six strict things:

1. Installs or upgrades the standalone Codex CLI to `CODEX_CLI_VERSION` from [`scripts/lib/versions.sh`](./scripts/lib/versions.sh) using OpenAI's installer at `https://chatgpt.com/codex/install.sh --release`. When the pinned release is already installed, current and complete (checked against the upstream installer's own completeness rules, and by running `codex --version`), the upstream installer is **not run at all**: on an installed release it would only re-link `~/.local/bin/codex`, touch `install.lock` and fetch release metadata, and containers that exec `standalone/current/bin/codex` should not see even that. A re-run in that state never rewrites the pinned standalone release.
2. Adds one exact `/home/<user>/.local/bin` PATH block to `/home/<user>/.bashrc`, refusing duplicate Codex blocks or upstream Codex installer blocks.
3. Replaces only explicit known config states with one exact managed `/home/<user>/.codex/config.toml` containing `model = "gpt-6.2-sol"`, `model_provider = "openai"`, `model_reasoning_effort = "xhigh"`, `plan_mode_reasoning_effort = "xhigh"`, `approval_policy = "never"`, and `sandbox_mode = "danger-full-access"`, plus the privacy settings: no prompt history on disk (`[history] persistence = "none"`), analytics and feedback off, no update check at startup, and a `[shell_environment_policy]` that keeps keys, secrets and tokens out of the commands Codex runs. The tables Codex writes for itself while running — `[projects.*]` trust levels, `[tui.*]`, `[notice]`, `[mcp_servers.*]` — are recognised as Codex's own state, preserved verbatim, and carried across a migration; they are never rewritten and never merged into the managed block.
4. Deletes `/home/<user>/.codex/models_cache.json` when it was written by a Codex client other than the pinned one, and prunes any non-pinned standalone Codex release directory after the pinned release is installed, only when no host process runs from it.
5. Puts Codex's own local app-server daemon — the process the VS Code Codex extension talks to, a second, separately versioned package under `/home/<user>/.codex/packages/app-server-daemon` that the standalone installer never touches — on the same exact release, when that package exists. It had stayed on `0.159.0` beside a newer CLI, and that old daemon could not serve `gpt-6.2-sol` on a ChatGPT sign-in. A daemon release **is the pin** when its `codex-package.json` says the pinned version, this platform's target and variant `codex`, and its entrypoint (`bin/codex`) is byte-identical to the pinned standalone release's; it may be named `<version>-<target>` or `local-<64 hex>-<target>`; and the daemon tree has no `auto-update-version` file (a pinned daemon has none). A daemon already like that is left alone: no second `--from-cli`, no restart. Otherwise the script runs Codex's own `codex app-server daemon update --from-cli --yes` (the help text says "Copy and pin this CLI package"): the pinned CLI's own package becomes the daemon's release and is pinned against Codex's automatic updates. Plain `daemon update` is deliberately not used, because it ignores `CODEX_RELEASE` and installs whatever "latest" is. The script then checks `codex app-server daemon version` (`managedCodexVersion`, and `appServerVersion` when the daemon runs, must equal the pin), re-checks the tree and that every managed daemon process runs from the selected release, prunes every other daemon release directory once no host process runs from it, and verifies that the final daemon release set is exactly the one pinned package. This restarts the daemon (Codex's own restart, after its own shutdown grace), so run the script when the daemon is idle. A daemon **newer** than the pin is refused, never downgraded: bump `CODEX_CLI_VERSION` and re-run.
6. Refuses while stale **host** Codex processes from an old standalone or npm install are still running, because those processes can recreate old model-cache state after the files are cleaned. Linux processes visible through host `/proc` but running in descendant/container PID namespaces are excluded before command-line or executable reconnaissance; the installer never signals processes, and release/cache cleanup remains confined to exact paths under the host user's managed `~/.codex`. The one process family it accepts from a non-pinned release directory is Codex's own managed daemon and its `pid-update-loop` (exact command-line shapes, run from `~/.codex/packages/app-server-daemon/releases/<release>/bin/`, where `<release>` may be `local-<64 hex>-<target>`): step 5 brings them to the pin. A hand-run `codex exec` from an old daemon release is still refused.

**Why the daemon's auto-update is switched off by `--from-cli`, not by a config key.** Codex's daemon runs a `pid-update-loop` updater that installs `latest` through the same upstream `install.sh`. Reading that script and the Codex binary shows how it is held: `install.sh` writes `app-server-daemon/auto-update-version` after a `latest` install and removes it after any pinned install, and a scheduled update exits unless that file names the selected release. What the first real `--from-cli` run did on the reference machine (Codex 0.171.0): it printed "The CLI package is selected and pinned. Run `codex app-server daemon update` to return to production updates.", copied the pinned CLI's package to `releases/local-<64 hex>-x86_64-unknown-linux-musl` (a tree byte-identical to the standalone release; the `local-` name's derivation is unpublished and could not be reproduced from the manifest, the entrypoint or any tree digest tried, so the installer relies on the manifest and the bytes, never on the hash), selected it, deleted `auto-update-version`, stopped the `pid-update-loop` process, left the previous release directory in place, and restarted the daemon from the new release. The installer therefore treats "pinned" as: the selected release is the pinned package and `auto-update-version` is absent. The binary also contains the names `auto_update`, `update_interval_setting` and `shutdown_grace_setting` beside a path `app-server-daemon/settings.json`, but no `codex app-server daemon` subcommand exposes them, the file does not exist on the reference machine, and its format is undocumented, so the installer writes no such file, and no `config.toml` key is added for the daemon (`check_for_update_on_startup = false` is the CLI's own startup check).

There are no profiles, model aliases, fallback models, config merges, stale model-cache fallbacks, old release directories, or tolerated old host Codex processes. Re-running the script accepts only the exact new managed block — alone, or followed solely by Codex's own runtime tables — or an explicit known migration state; any other `~/.codex/config.toml`, stale model cache, release-tree shape, Codex PATH block, or running unmanaged host Codex process causes a hard refusal before managed state changes.

After it finishes, open a NEW shell (or `source ~/.bashrc`), run `codex`, and verify the active model and execution policy with `/status`.

To remove the installer-owned configuration later, run `bash scripts/00_install_codex_cli_undo.sh` as the desktop user. It preserves Codex's appended runtime tables, including project trust and MCP server settings. It does not touch the Codex packages, so the pinned daemon stays pinned; plain `codex app-server daemon update` is, per Codex's own message, how to return it to production auto-updates.

---

## 3b. Install Google Antigravity CLI

Google Antigravity CLI (`agy`) is installed and configured with the same high-autonomy, high-reasoning defaults as Claude Code and Codex.

```bash
bash scripts/00_install_antigravity_cli.sh        # run as the desktop user, NOT sudo
```

Reference: [`scripts/00_install_antigravity_cli.sh`](./scripts/00_install_antigravity_cli.sh). Five sub-steps (after a preflight check of all managed state):

1. Install via Google's official bootstrapper at `https://antigravity.google/cli/install.sh` when `/home/<user>/.local/bin/agy` is absent (fetches the platform release manifest, verifies the SHA-512 digest, and installs the binary), or update in place via `agy update` when already installed, verifying Antigravity CLI `1.5.5` or later (the first release whose changelog lists Gemini 4 Carbon).
2. Ensure `/home/<user>/.local/bin` is on `PATH` in `/home/<user>/.bashrc` via `agy install`.
3. Merge the seven persistent managed keys into `/home/<user>/.gemini/antigravity-cli/settings.json` — `model: "Gemini 4 Carbon (High)"` (`gemini-4-carbon-high`), `verbosity: "high"`, `toolPermission: "always-proceed"`, `artifactReviewPolicy: "always-proceed"`, `allowNonWorkspaceAccess: true`, `showFeedbackSurvey: false`, and `showTips: false` — plus `"enableTelemetry": false` (which `agy` pushes to the account backend on startup via `syncTelemetryFromServer` and then strips via `MarshalSparse()`), while verifying that `enableTerminalSandbox` and `useG1Credits` are not enabled. Pre-existing unmanaged keys (such as `trustedWorkspaces`) are preserved untouched. A `model` still holding the previous revision's `"Gemini 4 Argon (High)"` is upgraded in place.
4. Create `/home/<user>/.gemini/config/AGENTS.md` with the same multi-step reasoning prompt used for `CLAUDE.md` (loaded by `agy` as `<RULE[user_global]>`).
5. Append a marker-delimited block to `/home/<user>/.bashrc` with `alias agy='agy --dangerously-skip-permissions'`, so every interactive session auto-approves tool permissions. `agy` has no `settings.json` key for this flag; it is a per-session command-line option.

Every managed item is checked before anything changes, so a conflict on any managed key, `AGENTS.md`, or the `.bashrc` PATH or alias block causes a loud refusal without modifying disk state.

To remove the installer-owned configuration later, run `bash scripts/00_install_antigravity_cli_undo.sh` as the desktop user. It preserves the `~/.local/bin/agy` binary, authentication, conversations, `~/.gemini/config/rules/`, and unmanaged `settings.json` keys such as `trustedWorkspaces`.

---

## 4. Validate Xorg session

Before running any other script, confirm you are in an Xorg session:

```bash
bash scripts/01_validate_xorg_session.sh
```

Reference: [`scripts/01_validate_xorg_session.sh`](./scripts/01_validate_xorg_session.sh). Also rejects hybrid Wayland-with-Xwayland sessions and runs a sanity check that an `Xorg` process is present.

If this fails, see [§0](#0-why-xorg-only).

---

## 5. GDM greeter on Xorg

The gdm3 patch from [§0](#0-why-xorg-only) covers the **user session** but not the **GDM greeter** (the login screen itself, before any user logs in). The greeter still defaults to Wayland. RustDesk needs the greeter on Xorg too — during the brief greeter window after each reboot it has no X server to attach to, and if autologin ever fails, you would be locked out remotely.

Force the greeter to Xorg:

```bash
sudo bash scripts/02_configure_gdm_xorg.sh
```

Reference: [`scripts/02_configure_gdm_xorg.sh`](./scripts/02_configure_gdm_xorg.sh). Backs up `/etc/gdm3/custom.conf`, uncomments the `WaylandEnable=false` line, leaves the change to take effect on next reboot. **Does not restart `gdm3`** — restarting it would kill your active session.

---

## 6. Disable Avahi (mDNS / Bonjour / Zeroconf)

Avahi advertises and discovers services on the LAN via multicast UDP 5353. On a server intentionally exposed via DMZ to the public internet, this is purely attack surface.

```bash
sudo bash scripts/03_disable_avahi.sh
```

Reference: [`scripts/03_disable_avahi.sh`](./scripts/03_disable_avahi.sh). Handles a non-obvious socket-activation race: the naive `stop → mask` sequence races against the still-listening `avahi-daemon.socket`, which can re-trigger the daemon mid-shutdown. The script masks first, then stops, then sends SIGTERM/SIGKILL to any straggler, then verifies port 5353/udp is closed.

---

## 7. /tmp cleanup policy

Default Ubuntu purges `/tmp` on every boot and removes files older than 30 days. Override that to keep `/tmp` across reboots and extend the cleanup window to 90 days:

```bash
sudo bash scripts/04_configure_tmp_cleanup.sh
```

Reference: [`scripts/04_configure_tmp_cleanup.sh`](./scripts/04_configure_tmp_cleanup.sh).

---

## 8. OpenSSH server

```bash
sudo bash scripts/05_install_openssh_server.sh
```

Reference: [`scripts/05_install_openssh_server.sh`](./scripts/05_install_openssh_server.sh). Installs `openssh-server` and sets the authentication policy via `/etc/ssh/sshd_config.d/10-auth.conf`: **`PasswordAuthentication yes`, `PubkeyAuthentication no`** — password login, keys off — asserted with `sshd -T`. Reach the box from any device with just the account password (a phone running Termius, a MacBook, a Windows box with PuTTY); nothing to provision per device.

It also pins the listener to **IPv4 only** via a `ssh.socket` drop-in, because this box disables IPv6 ([§15](#15-disable-ipv6)). The packaged socket binds both `0.0.0.0:22` and `[::]:22`; the empty `ListenStream=` clears that list and re-adds only the v4 listener. (`AddressFamily inet` in `sshd_config` would *not* do this — under socket activation the socket, not sshd, owns the bind.) The script verifies port 22 listens on `0.0.0.0` and **not** on `[::]`.

`openssh-server` on 24.04 is **socket-activated**: `ssh.socket` listens from boot and spawns `ssh.service` per connection, so `systemctl is-active ssh.service` reading `inactive` between connections is correct, not a fault. The Settings → Sharing → Remote Login GUI toggle is a redundant no-op under socket activation; the script does neither.

### Sessions that thaw quickly after a bad line (by hand, on antec only, 2026-12-31)

**No script in this repo does this.** It was applied by hand on antec on 2026-12-31 and is recorded here so that the machine matches its documentation. It wasn't applied to cte or tuf.

**The problem.** An SSH session from a phone stayed frozen for up to about a minute after its line was usable again. While a bulk transfer fills the phone's upload, the acknowledgements for the session's own traffic are lost. The server then retransmits with exponential backoff, and Linux lets that wait grow to 120 seconds. So the line recovers, and the server still sits out the rest of its current wait.

**The change.** `/etc/sysctl.d/60-sessions-over-a-slow-line.conf`:

```
net.ipv4.tcp_rto_max_ms = 3000
net.ipv4.tcp_retries2 = 250
```

- `tcp_rto_max_ms` caps the wait between retransmissions at 3 seconds (default 120000). It exists since Linux 6.15; on an older kernel `sysctl` reports an unknown key.
- `tcp_retries2` has to go up with it (default 15). The two together decide how long a dead connection is kept: with the 3-second cap alone, 15 retries are used up in under a minute and the session is cut. 250 retries keep it for about 12 minutes, close to the default's 15.
- Both apply to every TCP connection the machine makes, not only to SSH.

**The listener has to be reopened.** An accepted connection inherits the cap from its listening socket, and the socket takes it when it's created. So after `sysctl -p`, `ssh.socket` was restarted. That restarts `ssh.service` with it; open sessions survive, because the unit has `KillMode=process`.

```bash
sudo sysctl -p /etc/sysctl.d/60-sessions-over-a-slow-line.conf
sudo sshd -t && sudo systemctl restart ssh.socket
```

After a reboot nothing more is needed: `systemd-sysctl` runs before the sockets are opened.

**Measured** in containers with their own network namespace, one client sending 80 bytes every 100 ms, all packets dropped (`tc netem loss 100%`) and then let through again:

| Line dead for | Default | 3 s cap, 15 retries | 3 s cap, 250 retries |
|---|---|---|---|
| 30 s | frozen 22.7 s longer | not run | 0.2 s |
| 55 s | frozen 50.4 s longer | not run | 2.4 s |
| 70 s | not run | session cut (`ETIMEDOUT`) | 2.3 s |

**What it doesn't do.** It doesn't make a full line faster, and it changes only what the server sends. The other end keeps its own backoff.

**Undo:** delete the file, then `sudo sysctl -w net.ipv4.tcp_rto_max_ms=120000 net.ipv4.tcp_retries2=15` and `sudo systemctl restart ssh.socket`.

---

## 9. NVIDIA driver and kernel module

```bash
sudo bash scripts/06_install_nvidia_driver.sh
# Read-only verification after an update/reboot:
sudo bash scripts/06_install_nvidia_driver.sh --check
```

Reference: [`scripts/06_install_nvidia_driver.sh`](./scripts/06_install_nvidia_driver.sh). The single module provider is `nvidia-dkms-${BRANCH}-open`, with `nvidia-driver-${BRANCH}-open` and `nvidia-utils-${BRANCH}` on the same point release. The default branch is 595. Standard kernel/header package hooks rebuild the driver for future HWE kernels; this does not require adding an APT source or changing update policy.

The script installs its own build prerequisites and matching headers, because this step precedes the later developer-toolchain and optional CUDA steps. It removes competing prebuilt NVIDIA module packages and other DKMS branches in the same explicit transaction. It fails if `dpkg` has unfinished packages. It requires matching headers, a registered DKMS module, correct vermagic and the expected driver version on the running and newest kernels, and warns about older ones. It also checks that the running module matches the installed version and that `nvidia-smi` works. A new installed driver cannot replace an already loaded module automatically; a reported mismatch requires a reboot.

`dkms status` is the provider check. Generated files under `/lib/modules/.../updates/dkms/` are not owned as payload files by a per-ABI `linux-modules-nvidia-*` package, so `dpkg -S` is not the ownership test for this mode. During a kernel upgrade trial the script refuses install mode, because headers for every kernel would give the protected fallback a driver. `--check` stays available.

Secure Boot is disabled on the reference machine. Enabling it later requires enrolling the DKMS module-signing key before relying on the local modules. An older kernel without a module still boots, without the GPU.

### If a DKMS build fails

A failed build leaves `linux-image` or `nvidia-dkms` half-configured. That is the one failure this provider adds, and it also stops `unattended-upgrades`, so every later update waits until it is repaired. GRUB is not updated for the affected kernel, because the DKMS hook runs first, so the machine keeps booting the previous one.

```bash
sudo dpkg --audit                                        # shows what is unfinished
ls /var/lib/dkms/nvidia/                                 # the driver versions present
less /var/lib/dkms/nvidia/<version>/build/make.log       # why the build failed
# Fix the cause, usually a newer driver from noble-updates, then:
sudo dpkg --configure -a
sudo bash scripts/06_install_nvidia_driver.sh --check
```

Never respond by installing a `linux-modules-nvidia-*` package. Mixing providers causes this same wedge.

---

## 10. CUDA Toolkit (host) — optional

If you intend to compile CUDA code on the host, install the toolkit:

```bash
sudo bash scripts/07_install_cuda_toolkit.sh
```

Reference: [`scripts/07_install_cuda_toolkit.sh`](./scripts/07_install_cuda_toolkit.sh). Adds NVIDIA's apt source via the canonical `cuda-keyring_1.1-1_all.deb`, installs `cuda-toolkit-13-2` (several GB; a toolkit installed earlier stays beside it, and `/usr/local/cuda` points to the newest), and idempotently appends the `PATH` and `LD_LIBRARY_PATH` exports to your `~/.bashrc`.

After it finishes, open a new shell (or `source ~/.bashrc`) so `nvcc` is on `PATH`.

Pre-built CUDA workloads (binaries shipping their own CUDA runtime libs, containers built `FROM nvidia/cuda:...`) do not need this — only the driver from [§9](#9-nvidia-driver-and-kernel-module). Skip this section if your only host-side CUDA need is running, not compiling.

---

## 11. Docker

```bash
sudo bash scripts/08_install_docker.sh
```

Reference: [`scripts/08_install_docker.sh`](./scripts/08_install_docker.sh). Installs `docker-ce` from Docker's official repository in Deb822 source format, then adds your user to the `docker` group and enables `docker.service` + `containerd.service`.

After it finishes, **log out and back in** (or run `newgrp docker`) so your shell picks up the `docker` group membership and you can run `docker` without sudo.

We use `docker-ce` from `download.docker.com` rather than `docker.io` from Ubuntu's universe pocket because the [NVIDIA Container Toolkit](#12-nvidia-container-toolkit) (next section) is officially tested against `docker-ce`, the Compose plugin and Buildx plugin track `docker-ce`'s release cadence, and security advisories track upstream.

### Operational rule for this DMZ-exposed host (non-negotiable)

Docker manipulates iptables in the `nat` (PREROUTING DNAT) and `FORWARD` / `DOCKER-USER` chains, **NOT in `INPUT`**. Containers reach the network via PREROUTING DNAT, **bypassing any `INPUT` rules entirely**. This means a container published with `docker run -p 3000:8080` is world-reachable on a DMZ box, even with a default-DROP `INPUT` policy. Always publish with an explicit host IP:

```bash
docker run -p 127.0.0.1:3000:8080 ...   # localhost-only — correct
docker run -p 3000:8080 ...             # world-reachable — wrong on a DMZ box
```

Membership in the `docker` group is **root-equivalent**. Anyone who can write to `/var/run/docker.sock` can mount the host root filesystem and become root. Treat the docker group as `sudo NOPASSWD`.

### Public container services still expose the shared host kernel

Publishing a container port does not by itself give a remote client code execution, and a normal container is not equivalent to a host process. The relevant risk chain is narrower and concrete:

1. This repository deliberately makes the machine the router's DMZ target; [§18](#18-router-dmz-configuration) forwards all incoming connections to it.
2. A container port published without an explicit loopback address is consequently reachable from the public internet, as explained immediately above.
3. If the program listening on that port has an exploitable defect, a remote client may obtain code execution **inside the container**.
4. Docker containers share the host's Linux kernel. An attacker with that container foothold can therefore attempt to combine it with a kernel vulnerability to cross the container boundary and obtain host authority.

This chain has nothing inherently to do with automatic image updates. An automatic updater creates a separate software-supply risk, but it is not required: an ordinary, manually provisioned, internet-facing container with a remotely exploitable application is enough to supply the initial in-container execution.

**Bad Epoll is a mandatory host-kernel gate.** [CVE-2026-46242](https://ubuntu.com/security/CVE-2026-46242) is an unprivileged Linux-kernel use-after-free. The initially proposed upstream patch was incomplete; the corrected upstream fix landed on 2026-04-24. Canonical backported that corrected fix to Ubuntu 24.04 rather than requiring an upstream 7.1 kernel. The fixed generic-kernel package floors are `6.8.0-137.137` for the GA 6.8 track, `6.17.0-42.42` for HWE 6.17, and `7.0.0-28.28~24.04.1` for HWE 7.0. The reference server currently runs `7.0.0-30-generic` from package `7.0.0-30.30~24.04.1`, which is above its fixed floor. [`scripts/08_install_docker.sh`](./scripts/08_install_docker.sh) checks the package version belonging to the **running** kernel and refuses Docker installation on a vulnerable or unsupported kernel, including the case where a fixed kernel is installed but still awaits a reboot.

The original researcher's [public exploit and analysis](https://github.com/J-jaeyoung/bad-epoll) target the tested kernelCTF `6.12.67` and Google COS builds rather than an exact Ubuntu ABI. Nevertheless, the published privilege-escalation payload installs the kernel's initial root credentials and [switches a process into the initial namespaces](https://github.com/J-jaeyoung/security-research/blob/submit-cve-2026-46242/pocs/linux/kernelctf/CVE-2026-46242_lts_cos/docs/exploit.md#privilege-escalation)—the relevant mechanism for escaping container isolation rather than merely becoming root inside the existing container. Docker's default seccomp profile permits the epoll syscall family, so container hardening is not a substitute for the patched host kernel.

**Deployment decision for `haggai_computer` (2026-07-13): publish only its
PAKE-authenticated RustDesk Direct-IP port.** Do not publish guest development
servers on host ports `3000`, `5173`, or `8080`, and do not add even a
loopback-only Docker mapping for T3 Code on `3773`. When a guest service is needed,
the operator connects from the hardened **desktop** RustDesk client and chooses
**Control Actions → TCP Tunneling**, mapping a viewer-local port to one explicit
guest target such as `127.0.0.1:3000` or `127.0.0.1:3773`. The resulting listener
exists only on the viewer's `127.0.0.1` and its bytes travel inside the already
authenticated, encrypted RustDesk connection; no additional `0.0.0.0` listener is
created on this DMZ host. This deliberately replaces the extra port-publication
part of `haggai_computer` PR #2 while retaining its KDE/X11 and application work.
It narrows the set of remotely reachable programs that could supply the first
in-container foothold. It does **not** make the remaining public RustDesk service
or the shared host kernel infallible, and it does not turn an ordinary container
into a VM; kernel patching and the container controls below remain necessary.

Default seccomp, AppArmor, dropped capabilities, and the absence of privileged mode remain important layers, but they are not substitutes for a patched host kernel. Before intentionally publishing a container service on this DMZ host:

- apply available Ubuntu kernel security updates, reboot, and pass the [kernel security gate](#19-kernel-security-gate), which checks the **running** kernel;
- retain Docker's default seccomp and AppArmor confinement, run the application as a non-root user, drop every unnecessary capability, and use `no-new-privileges` where compatible;
- do not mount `/var/run/docker.sock`, host devices, or broad host directories into the container;
- treat every writable bind mount as data the compromised container can alter, and expose only the specific port that is intentionally public; and
- recognize that application hardening and kernel patching address different links in the same chain: neither replaces the other.

---

## 12. NVIDIA Container Toolkit

```bash
sudo bash scripts/09_install_nvidia_container_toolkit.sh
```

Reference: [`scripts/09_install_nvidia_container_toolkit.sh`](./scripts/09_install_nvidia_container_toolkit.sh). Installs the toolkit, runs `nvidia-ctk runtime configure --runtime=docker` (writes the `nvidia` runtime entry into `/etc/docker/daemon.json`), restarts Docker, and runs an end-to-end smoke test:

```
docker run --rm --gpus all nvidia/cuda:12.8.0-base-ubuntu24.04 nvidia-smi
```

The container's `nvidia-smi` should print the same RTX and driver/CUDA version as the host's. If that works, GPU passthrough is wired.

---

## 13. Developer toolchain

```bash
sudo bash scripts/10_install_developer_toolchain.sh
```

Reference: [`scripts/10_install_developer_toolchain.sh`](./scripts/10_install_developer_toolchain.sh). Installs four developer-toolchain components in sequence. All four are **intentionally unpinned** — each tracks its own upstream channel (apt, rustup, `uv self update`, `apt upgrade`), and pinning here would defeat the point. The script is idempotent: re-running updates each component in place rather than failing.

### apt dev tools

Stock Ubuntu Noble packages: `curl git gitk build-essential make cmake perl python3-pip net-tools`. The baseline that any future work on this box (compiling, troubleshooting the network, running random Python scripts, building C/C++) will need. Installing them up front saves a round of "command not found" surprises later. Pin pressure is appropriate for the security-relevant runtime stack (driver, CUDA, Docker); these are convenience tools whose distro versions are fine.

A note on `python3-pip`: on Ubuntu 24.04+, the system Python interpreter is PEP 668 / EXTERNALLY-MANAGED, so `pip install` directly into the system interpreter is blocked by default. Use venvs (`python3 -m venv`) or, better, `uv` (next subsection).

### Rust via `rustup`

Installed via the official upstream installer at `https://sh.rustup.rs`, run as **the desktop user** (not root) so the toolchain lands in `~/.cargo/` and `~/.rustup/`. The installer is invoked with `--default-toolchain stable --profile default` to land on the canonical layout (rustc, cargo, rust-std, rust-docs, rustfmt, clippy).

Why rustup over the alternatives:

- **`rustup` (this)**: official upstream channel manager. `rustup update` keeps you on the latest stable; switching to nightly is `rustup default nightly`. The way every Rust project documents its setup.
- **`apt install rustc cargo` from Ubuntu noble**: lags upstream by months, and pinned to whatever `noble` shipped at release. Fine if you only need the language for a one-off; useless for tracking modern crates that depend on recent compiler features.
- **Standalone tarball / per-project pin**: works but ignores the multi-project case where each crate may pin its own `rust-toolchain.toml`. rustup handles that natively.

After install, open a new shell (or `source ~/.cargo/env`) so `rustc` and `cargo` are on PATH.

### `uv` (Astral)

[Astral's `uv`](https://astral.sh/uv) — a Rust-implemented Python package and project manager that replaces `pip`, `pip-tools`, `pipx`, `poetry`, `virtualenv`, and `pyenv` with one tool. Installed via Astral's official one-liner from `https://astral.sh/uv/install.sh`, run as **the desktop user** so the binary lands in `~/.local/bin/uv`.

Why `uv` over the alternatives:

- **`uv` (this)**: PEP 668-aware (creates venvs by default, no clash with system Python), 10-100x faster than pip, manages Python installs themselves (`uv python install 3.12`), and runs scripts with inline dependencies (`uv run script.py`). Single static binary, no Python required to install.
- **`pip install` directly**: blocked by Ubuntu 24.04's PEP 668. Workarounds (`--break-system-packages`, manual venvs every time) are the wrong default.
- **`pipx`**: solves the "install a CLI tool" case but not the project-management case. `uv tool install` covers the same ground.
- **`poetry` / `pyenv` / `virtualenv` separately**: `uv` does what all three do, in one tool, faster.

After install, open a new shell (or `source ~/.bashrc`) so `~/.local/bin` is on PATH and `uv` is available.

### VS Code via Microsoft's apt repo

Installs `code` from `https://packages.microsoft.com/repos/code` in Deb822 source format. The `code/add-microsoft-repo` debconf question is pre-seeded to `true` so the deb's postinst doesn't re-prompt about adding the repo we already added.

Why the apt repo over the alternatives:

- **Microsoft apt repo (this)**: integrates with apt, auto-updates on `apt upgrade`, no sandbox indirection. Microsoft publishes a new stable to `packages.microsoft.com` roughly monthly; `apt upgrade` is the right vehicle.
- **Snap**: works but has slow startup and sandbox restrictions on host toolchain access (gcc, python venvs, docker socket). Painful on a dev box.
- **Flathub**: community-maintained (not Microsoft); same sandbox awkwardness as Snap.
- **Standalone .deb**: no apt source line, so `apt upgrade` doesn't update it. The in-app "Update available" banner on Linux only informs; apt is the actual update mechanism.

After install, future `apt upgrade` keeps VS Code current automatically.

---

## 14. EDID DisplayPort emulator (hardware)

When the physical monitor is powered off, both Xorg and Wayland drop the GPU's display output and render a black screen — RustDesk connects to a session with no pixels. The fix is a hardware **EDID DisplayPort emulator** (~$10 on Amazon): a small dongle that plugs into a free DisplayPort or HDMI on the GPU and presents a permanent fake EDID, making the GPU believe a monitor is always connected.

This is hardware, not software — no script. Buy one and plug it in.

---

## 15. Disable IPv6

This box is reachable from the internet on its static IPv4 through the DMZ; its globally-routable IPv6 addresses would be a second, un-NAT'd front door that nothing here needs. Turn IPv6 off at the kernel before exposure:

```bash
sudo bash scripts/11_disable_ipv6.sh   # edits GRUB; prints "reboot required"
sudo reboot                            # removes IPv6 at the kernel on this boot
sudo bash scripts/11_disable_ipv6.sh   # re-run after reboot to validate
```

Reference: [`scripts/11_disable_ipv6.sh`](./scripts/11_disable_ipv6.sh). Adds the kernel boot parameter `ipv6.disable=1` to `GRUB_CMDLINE_LINUX`, regenerates and verifies `grub.cfg`, and removes any superseded `net.ipv6.conf.*.disable_ipv6` sysctl drop-in. A sysctl drop-in does **not** work here: `systemd-sysctl` runs before NetworkManager configures `eno1`, and NM resets the per-interface `disable_ipv6` back to `0` on every activation (SLAAC then re-adds the global addresses, even after a reboot — see [systemd #33762](https://github.com/systemd/systemd/issues/33762)); the kernel parameter stops the v6 stack from initializing at all. Being a boot parameter, it takes effect on the **next reboot**: the script configures and verifies it, then validates the live result when re-run after rebooting. sshd is already pinned IPv4-only in [§8](#8-openssh-server) — the script refuses to proceed if anything is still bound on `[::]:22` — so this disables no listening service. Idempotent.

---

## 16. Network security verification

Run the local audit now, while it still sits on a DHCP address — before it takes its public-facing static IP in [§17](#17-static-ip) and the DMZ goes live:

```bash
sudo python3 ./network_security/verify_network_security.py
```

Reference: [`network_security/verify_network_security.py`](./network_security/verify_network_security.py).

Sections 2–4 (Forbidden Ports, Unexpected Ports, Expected Services) should all PASS. **Section 1 (iptables VMware blocks) will FAIL with 5 entries, and that is expected and ignorable** on this box: VMware Workstation Pro is not installed, so there are no VMware ports to block, so no iptables rules are needed. The script does not have logic to skip those checks when VMware is absent, but the VMware blocks are only meaningful on a host that runs VMware.

The expected externally-reachable ports after this guide are exactly:

| Port | Protocol | Service |
|---|---|---|
| 22 | TCP | OpenSSH |

Anything else listening externally is a finding to investigate.

The one planned addition is [my RustDesk fork](https://github.com/BigBIueWhale/rustdesk_fork), installed separately from this guide. It has no relay or rendezvous server, so its controlled side listens directly on **TCP 21118**, and every connection must pass its PAKE first. When it's installed, add 21118 to `EXPECTED_EXTERNAL_TCP_PORTS` in [`verify_network_security.py`](./network_security/verify_network_security.py) and to `MUST_BE_OPEN` in [`remote_port_tester.py`](./network_security/remote_port_tester.py) at the same time, so both audits keep matching the box. Before that, leave it out: both scripts fail when an expected port isn't listening.

For external (off-LAN) verification, run the remote port tester from a different machine:

```bash
# from another machine — laptop on cellular, friend's box, etc.
python3 ./network_security/remote_port_tester.py --target <your-public-ip>
```

Reference: [`network_security/remote_port_tester.py`](./network_security/remote_port_tester.py).

---

## 17. Static IP

Everything up to here hardened the box while it sat on a DHCP lease — present on the LAN, but unreachable from the internet. This step is deliberately last, because the router's DMZ forwards every inbound connection to one fixed IP, so **the moment this box claims that IP it is live on the public internet.** Doing it now — after the hardening steps and the local audit in [§16](#16-network-security-verification) — means the box is already locked down the instant it is exposed, not part-way through setup.

**Pass the [kernel security gate](#19-kernel-security-gate) first.** This script runs the same check, and refuses to take the address on an unfixed kernel. A second box on the LAN that is not the DMZ target can skip it with `ALLOW_UNFIXED_KERNEL=1`. Never do that on the DMZ target.

Set a static IPv4 on the Ethernet interface, then disable Wi-Fi so the box lives on the wire:

```bash
sudo bash scripts/12_set_static_ip.sh                   # defaults to 10.0.0.200
sudo bash scripts/12_set_static_ip.sh 10.0.0.199        # explicit (e.g., second box on same LAN)
```

Reference: [`scripts/12_set_static_ip.sh`](./scripts/12_set_static_ip.sh). All validation runs up front before anything is touched: Ubuntu noble with NetworkManager as the sole network manager (no rival `systemd-networkd`); the target IP is well-formed (no network/broadcast/loopback values); exactly one *hardware* Ethernet device (Docker veth pairs filtered out) with exactly one active wired connection bound to it; the Ethernet link has carrier (cable plugged in); a default route runs through that Ethernet interface and its gateway is reachable; the target IP is on the same /24 as the gateway; and the target IP doesn't currently respond to ping (not in use by another host). After validation, the script switches the Ethernet profile from DHCP to manual and cycles the connection — Wi-Fi, if still up, carries traffic during the brief Ethernet-down window — then verifies end-to-end on Ethernet: the target IP is held only by Ethernet, the kernel routes outbound via Ethernet, and the gateway and internet both answer when pinged bound to the Ethernet interface. Any failure rolls the profile back to DHCP automatically. Re-running once the static IP is already in place is a no-op.

Only after the static IP verifies does the script disable the Wi-Fi radio with `nmcli radio wifi off`, writing `WirelessEnabled=false` to `/var/lib/NetworkManager/NetworkManager.state` so it survives reboots. That final step is warn-only: once the static IP is committed, a radio-toggle anomaly does not fail the run. Wi-Fi is reversible at any time, with no other changes:

```bash
sudo nmcli radio wifi on
```

If your router's DMZ already targets this IP, the box is now live on the public internet — go straight to the external verification in [§18](#18-router-dmz-configuration). If it doesn't yet, set it there.

---

## 18. Router DMZ configuration

Manual step on the router admin UI. Point the DMZ host at the static IP from [§17](#17-static-ip) — or, if it already points there, just confirm it. Verify the router forwards all incoming connections (TCP, UDP, ICMP) to that IP.

The box is now on the public internet — it became reachable the moment it claimed the IP in [§17](#17-static-ip). Re-run the external port tester from [§16](#16-network-security-verification), off-LAN, to confirm only port 22 (SSH) answers, plus 21118 once the RustDesk fork runs ([§16](#16-network-security-verification)).

---

## 19. Kernel security gate

```bash
sudo bash scripts/13_verify_kernel_fixes.sh
```

Run this after the last reboot in [§15](#15-disable-ipv6), before [§17](#17-static-ip), and again after any kernel update. [`scripts/12_set_static_ip.sh`](./scripts/12_set_static_ip.sh) runs the same check and refuses to put an unfixed kernel on the internet.

Reference: [`scripts/13_verify_kernel_fixes.sh`](./scripts/13_verify_kernel_fixes.sh). It reads the machine code of the running kernel from live memory, and of every other installed kernel from its image, because a version number only says what a package claims. It fails if the running kernel or the kernel GRUB boots next lacks a known fix, and it warns about older kernels, which boot only if chosen by hand. Something it can't read counts as not fixed. Known fixes are listed in [`scripts/lib/kernel_fix_check.py`](./scripts/lib/kernel_fix_check.py).

If it fails, take the normal route first:

```bash
sudo apt-get update
sudo apt-get install --only-upgrade linux-generic-hwe-24.04
sudo systemctl reboot
```

If that brings no fixed kernel, Ubuntu hasn't published one yet. Use the emergency upgrade below, which needs a fork or other copy you can push to, because it publishes its audit trail as it runs.

### Emergency upgrade, 2026-11-02: CVE-2026-98432

**The bug.** [CVE-2026-98432](https://kernel.googlesource.com/pub/scm/linux/security/vulns/+/refs/heads/master/cve/published/2026/CVE-2026-98432.mbox) is a use-after-free in the kernel's IPv4 TCP code. `inet_sock_destruct` and `tcp_v4_reqsk_destructor` freed a socket's IP options straight away, instead of after an RCU grace period. On 2026-11-01 a remote-root exploit was reported against a Multipath TCP listener. The underlying bug doesn't need Multipath TCP, and this repository deliberately puts a machine on the public internet ([§18](#18-router-dmz-configuration)), so it was treated as an emergency. No attack on the reference server was seen or demonstrated.

**Why normal updates weren't enough.** The reference server ran `7.0.0-38`, and `7.0.0-42`, the newest kernel in `noble-updates`, lacked the fix too. Canonical's fixed `7.0.0-43.43~24.04.1` existed only in its kernel team's staging archive, so waiting wasn't acceptable and rebooting into `-42` would have fixed nothing.

**What was done.** Canonical's own `-43` was installed from local `.deb` files, each verified against the staging archive's signed index. No APT source, key, pin or hold was added. NVIDIA moved to the single DKMS provider in [§9](#9-nvidia-driver-and-kernel-module) at the same time, because `-43` has no module from the old prebuilt provider. The server has no remote console, so nothing was trusted until it had booted:

1. A boot on a kernel known to work proved that GRUB can write to this disk, so a one-time boot really is one time.
2. A one-time trial of `-43` read the fix from live kernel memory and checked the GPU, network, SSH, Docker and desktop. A panic would have returned to the known-good kernel by itself.
3. Stock GRUB was restored, and every other kernel was removed.
4. A final reboot through stock GRUB proved that end state.

Every step was published to Git before and after it ran, with root holding no Git credentials.

**The result.** On 2026-11-02 at 13:14 the reference server came up on `7.0.0-43-generic` as its only kernel, through stock GRUB, with the fix confirmed in live kernel memory and no failed units. It is a pre-release build with test-key signatures. When it reaches `noble-updates`, `sudo apt-get install --reinstall linux-image-7.0.0-43-generic` replaces them. Later Ubuntu kernels arrive normally, and DKMS rebuilds NVIDIA for each. Don't enable Secure Boot without enrolling the DKMS signing key.

**The record.** The analysis of the bug and the tested upgrade process are public in [BigBIueWhale/cve-2026-98432-kernel-upgrade](https://github.com/BigBIueWhale/cve-2026-98432-kernel-upgrade). To run it, see [`kernel-upgrade/PROCEDURE.md`](https://github.com/BigBIueWhale/cve-2026-98432-kernel-upgrade/blob/main/kernel-upgrade/PROCEDURE.md). The reference server's own evidence stays private.

**What changed here.** This gate now exists because provisioning used to finish without ever checking the kernel, so a new machine would have looked complete while vulnerable. Run [§9](#9-nvidia-driver-and-kernel-module) on a machine like this one, reboot, and this gate tells you whether the kernel is safe before [§17](#17-static-ip) puts it online.

---

## Companion documents

- [`network_security/README.md`](./network_security/README.md) — detailed network-security posture (SSH-only inbound surface), the targeted-iptables approach over a blanket firewall, and the VMware-port-blocking script (`apply_vmware_firewall.py`) for hosts that *do* run VMware.
- [`vmware/README.md`](./vmware/README.md) — VMware host-guest shared-folder setup. Optional; ignore if you don't run VMware.

---

## Repository layout

```
.
├── README.md                                  # this file
├── LICENSE
├── bios_settings.jpg                          # §1 reference photo
├── scripts/
│   ├── lib/
│   │   ├── common.sh                          # shared helpers; sourced by all numbered scripts
│   │   ├── kernel_fix_check.py                # reads fixes from kernel machine code (see §19)
│   │   └── versions.sh                        # pinned versions of every package/asset (see §0a)
│   ├── 00_install_claude_code.sh              # §3
│   ├── 00_install_antigravity_cli.sh          # §3b
│   ├── 01_validate_xorg_session.sh            # §4
│   ├── 02_configure_gdm_xorg.sh               # §5
│   ├── 03_disable_avahi.sh                    # §6
│   ├── 04_configure_tmp_cleanup.sh            # §7
│   ├── 05_install_openssh_server.sh           # §8
│   ├── 06_install_nvidia_driver.sh            # §9
│   ├── 07_install_cuda_toolkit.sh             # §10
│   ├── 08_install_docker.sh                   # §11
│   ├── 09_install_nvidia_container_toolkit.sh # §12
│   ├── 10_install_developer_toolchain.sh      # §13
│   ├── 11_disable_ipv6.sh                      # §15
│   ├── 12_set_static_ip.sh                    # §17
│   └── 13_verify_kernel_fixes.sh              # §19, run before §17
├── network_security/                          # §16, audit and verify tools
│   ├── README.md
│   ├── verify_network_security.py
│   ├── apply_vmware_firewall.py
│   └── remote_port_tester.py
└── vmware/                                    # optional, for VMware-Workstation hosts
    ├── README.md
    └── mount_vmware_share.sh
```

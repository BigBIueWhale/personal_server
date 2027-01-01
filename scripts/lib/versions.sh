#!/usr/bin/env bash
# scripts/lib/versions.sh — pinned versions of every package and downloaded
# asset this repo installs.
#
# These are the EXACT versions verified working on the reference RTX 5090 box.
# Pinning makes a future fresh install land at bit-for-bit the same stack.
#
# Sourced by every install script via lib/common.sh. Never executed directly.
#
# To upgrade a component:
#   1. Edit the pin here.
#   2. Re-run the corresponding script on a test box.
#   3. Run scripts/01_validate_xorg_session.sh and the network_security audit.
#   4. Commit the change.

# -- NVIDIA driver (open kernel module, single DKMS provider) -----------------
# The source and userspace stay on one point release within this branch.
# Standard kernel/header hooks rebuild it for later HWE kernels. Do not install
# per-ABI linux-modules-nvidia packages alongside nvidia-dkms-${BRANCH}-open.
# scripts/06 supplies its own compiler and headers, and verifies the running and
# newest kernels. It adds no APT source, repository key, pin or hold.
NVIDIA_DRIVER_BRANCH=595

# -- CUDA Toolkit (host) -------------------------------------------------------
# Metapackage + full version. Pulls in nvcc, libraries, headers, samples.
# 13.2.2 is the newest the 595 driver supports (CUDA <= 13.2); CUDA 13.3
# requires driver >= 610, which noble does not ship, so do NOT bump the
# metapackage past cuda-toolkit-13-2 on this box. A toolkit of an earlier
# release that is already installed stays beside it in /usr/local/cuda-<ver>;
# /usr/local/cuda points to the newest.
CUDA_TOOLKIT_METAPACKAGE=cuda-toolkit-13-2
CUDA_TOOLKIT_VERSION=13.2.2-1
# CUDA apt-keyring (gen 1.1, stable URL).
CUDA_KEYRING_URL=https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb

# -- Docker CE and plugins -----------------------------------------------------
# These are the exact packages the reference box runs. Engine + CLI 29.10.2
# carry the repairs of 29.8.2, 29.9.3 and 29.10.1 (CVE-2026-92543 and
# CVE-2026-115538 among them) on top of the earlier ones (CVE-2026-17106, and
# the AppArmor/SELinux rules that stop containers reaching host VMs over
# AF_VSOCK through the 32-bit socketcall(2) path).
#
# containerd 2.4.3 carries the repair of CVE-2026-95839 (2.3.7) and the earlier
# fixes for CVE-2026-53495, GHSA-7jxh-36q5-gcqv and GHSA-rp3h-jf77-q9p4, with
# runc 1.5.3. Pin it explicitly: docker-ce's dependency permits older
# compatible containerd.io versions and therefore does not by itself keep this
# component at the tested version.
#
# buildx 0.39.1 and Compose 5.8.1 are the matching packages published by
# Docker's noble/stable apt repository.
#
# An EDK served from this box runs only on the Docker and runc versions that
# its release names: install the release that names 29.10.2 with runc 1.5.3
# before raising these on such a box.
DOCKER_CE_VERSION="5:29.10.2-1~ubuntu.24.04~noble"
DOCKER_CE_CLI_VERSION="5:29.10.2-1~ubuntu.24.04~noble"
CONTAINERD_IO_VERSION="2.4.3-1~ubuntu.24.04~noble"
DOCKER_BUILDX_PLUGIN_VERSION="0.39.1-1~ubuntu.24.04~noble"
DOCKER_COMPOSE_PLUGIN_VERSION="5.8.1-1~ubuntu.24.04~noble"

# -- NVIDIA Container Toolkit (Docker --gpus runtime) --------------------------
# All four toolkit packages pinned to the same release, the one the reference
# box runs. The container-escape CVEs (NVIDIAScape CVE-2025-23266/-23267 et
# al.) were already closed in 1.17.8.
NVIDIA_CONTAINER_TOOLKIT_VERSION=1.20.3-1
LIBNVIDIA_CONTAINER1_VERSION=1.20.3-1
LIBNVIDIA_CONTAINER_TOOLS_VERSION=1.20.3-1
NVIDIA_CONTAINER_TOOLKIT_BASE_VERSION=1.20.3-1
# CUDA base image used for the GPU passthrough smoke test.
CUDA_SMOKE_TEST_IMAGE=nvidia/cuda:12.8.0-base-ubuntu24.04

# -- Developer toolchain (intentionally unpinned) ------------------------------
# scripts/10_install_developer_toolchain.sh installs four components that are
# DELIBERATELY not version-pinned, because their upstream channels are the
# right update mechanism:
#   - apt dev tools  : track noble's normal apt-upgrade flow.
#   - rustup / Rust  : `rustup update` is the upstream way to track stable.
#   - uv (Astral)    : `uv self update` is the upstream way to track latest.
#   - VS Code        : `apt upgrade` against packages.microsoft.com is the
#                      upstream way; pinning would defeat the goal.
#
# Reference versions verified working at the time of original setup, kept here
# only as an audit trail (not consumed by the script):
#   # Rust stable as of 2026-04: 1.87.0 (rustup-init reports the channel)
#   # uv as of 2026-04: 0.6.x
#   # VS Code as of 2026-04: 1.99.x

# -- OpenAI Codex CLI ----------------------------------------------------------
# Standalone release installed by scripts/00_install_codex_cli.sh via
# https://chatgpt.com/codex/install.sh --release "$CODEX_CLI_VERSION".
# (--release is a documented flag of that installer; it also honours
# CODEX_NON_INTERACTIVE=1.)
#
# One release for two packages. Codex also runs a local app-server daemon (the
# process the VS Code Codex extension talks to) that is a separate, separately
# versioned package under ~/.codex/packages/app-server-daemon; the standalone
# installer above never touches it, and an old one (0.159.0) could not serve
# gpt-6.2-sol on a ChatGPT sign-in. 00_install_codex_cli.sh therefore also runs
# Codex's own `codex app-server daemon update --from-cli --yes` ("Copy and pin
# this CLI package"), which makes the daemon exactly this release (Codex names
# the copy releases/local-<64 hex>-<target>) and pins it against Codex's
# automatic updates (a pinned daemon has no auto-update-version file). Plain `daemon update` is NOT used: it
# ignores CODEX_RELEASE and installs whatever "latest" is.
#
# Keep this as an exact release pin. Before changing it, install and exercise the
# candidate release, run `codex --version` and `codex doctor`, complete a model
# turn, run `codex app-server daemon version` (managedCodexVersion and
# appServerVersion must both equal the new pin), and confirm the installer's final
# managed-state check passes on a re-run.
#
# Codex can self-update in place, so the live release trees may drift past this
# pin. 00_install_codex_cli.sh prunes every non-pinned release directory of both
# packages and re-asserts this exact version whenever it runs. A daemon NEWER
# than this pin (for example after a hand-run `codex app-server daemon update`)
# makes the next run refuse, never downgrade: bump this pin, then re-run.
CODEX_CLI_VERSION=0.177.1

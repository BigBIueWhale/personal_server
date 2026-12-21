#!/usr/bin/env bash
# scripts/00_install_claude_code.sh — install Claude Code CLI and configure
# Extra-high effort, full autonomy (bypassPermissions), and privacy/anti-nag
# defaults for Opus 5.6 with 1M context (claude-opus-5-6[1m]).
#
# WHY THIS IS THE FIRST SCRIPT
# ----------------------------
# This is `00_` (run before `01_…`) on purpose. Once Claude Code is
# installed and configured, Claude itself can guide the user through (or
# simply execute) the remaining numbered scripts. Setting it up first turns
# every later step into "ask Claude" instead of "follow the README".
#
# WHAT IT DOES (in order; each step is idempotent — see CONFIGURATION SAFETY)
# ------------------------------------------------------------------------
#   (0) Check: every managed item in (c)-(e) is checked before anything is
#       changed, so a refusal leaves the machine as it was.
#   (a) Install: pipe Anthropic's official binary installer
#       (https://claude.ai/install.sh) into bash. Lands the binary at
#       /home/<user>/.local/bin/claude. Re-running updates it on the latest
#       channel when a newer release is available.
#   (b) PATH: ensure /home/<user>/.local/bin is on PATH via /home/<user>/
#       .bashrc (so subsequent terminal sessions can run `claude`). Skipped
#       if any `export PATH=…` line already references `.local/bin`.
#   (c) bashrc env block: append a marker-delimited block to
#       /home/<user>/.bashrc with eight env exports that set Opus 5.6 (1M
#       context) as the default model of the main session and of every
#       subagent that names no model of its own, Extra-high effort, the 128K
#       output ceiling, and opt-outs for error reporting, feedback
#       surveys, `/feedback` transcript uploads, and memory sync to the
#       account. Marker text is fixed and the block is verified byte-for-byte
#       on re-run.
#   (d) settings.json: merge twenty-six managed keys (fifteen top-level, two
#       under permissions, eight under env, one under modelSettings) into
#       /home/<user>/.claude/settings.json for Opus 5.6 (1M context, and
#       auto-compaction at 1M rather than Claude Code's own 400K),
#       Extra-high effort, full autonomy (permissions.defaultMode =
#       "bypassPermissions", permissions.denyInsteadOfPrompting = true,
#       skipDangerousModePermissionPrompt = true, switchModelsOnFlag =
#       false), privacy/UI preferences (feedbackDrafts =
#       "off", feedbackSurveyRate = 0, spinnerTipsEnabled = false, plus env
#       opt-outs), and account isolation: nothing from this machine is
#       mirrored to or stored in the claude.ai account, and nothing from the
#       account is pushed onto this machine (see ACCOUNT ISOLATION below).
#       Pre-existing user-set keys are preserved. If any managed key differs,
#       the script REFUSES.
#   (e) CLAUDE.md: create /home/<user>/.claude/CLAUDE.md with the adaptive-
#       thinking nudge text. If the file already exists with different
#       content, the script REFUSES.
#
# CONFIGURATION SAFETY (by design — re-running this script is safe)
# ---------------------------------------------------------------
# The binary is updated from Anthropic's latest channel on every run.
# Configuration writes are decisions per managed item: already-correct →
# no-op; absent → write; exactly as the previous revision of this script
# left it → upgrade in place; anything else → REFUSE LOUDLY. Every item is
# checked before anything is changed, the binary included, so a refusal
# leaves the machine as it was. Concretely:
#
#   - The .bashrc env block is bracketed by `# >>> claude code config …`
#     and `# <<< claude code config …` markers. On re-run we extract the
#     existing block and compare to what we'd write. Match → skipped.
#     Byte-identical to the previous revision's block → replaced in place,
#     every other byte of .bashrc kept. Any other mismatch (anyone — you,
#     Claude, an editor — changed a line inside the markers) → fatal. Fix
#     the block by hand or delete it entirely.
#   - settings.json is parsed as JSON. Each managed key is decided on its
#     own: present-and-equal → leave alone; absent → set; holding the value
#     the previous revision of this script wrote → upgraded; any other value
#     → fatal. Values compare type-strictly (1 is not true). A key added
#     since the previous revision has no previous value, so it upgrades only
#     from absent. Unmanaged keys are preserved untouched. The merged file is written via a
#     tempfile + atomic rename, so a SIGINT mid-write cannot corrupt
#     settings.json.
#   - CLAUDE.md is created only if absent. If it exists with our exact
#     bytes, no-op. If it exists with anything else, fatal.
#
# It does NOT silently double-append, double-edit, or revert user
# configuration changes.
#
# RUN AS THE DESKTOP USER (NOT sudo)
# ----------------------------------
# Claude Code installs into /home/<user>/.local/bin/claude and stores
# config under /home/<user>/.claude/. Running as root would land
# everything in /root/, useless to the desktop user. The script enforces
# this with require_non_root.
#
# Usage:
#   bash scripts/00_install_claude_code.sh
#   CLAUDE_CONFIG_DIR=~/.claude-account2 bash scripts/00_install_claude_code.sh
#       (another account's config folder: its settings.json and CLAUDE.md;
#       the .bashrc block and the binary are shared, so they are already current)
#
# After it finishes, open a new shell (or `source ~/.bashrc`) so the new
# env block takes effect, then run `claude` and walk through the
# authentication flow on first launch.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib/common.sh"

require_non_root
require_ubuntu_noble
require_command curl
require_command python3

TARGET_USER="$(id -un)"
TARGET_HOME="$HOME"
[ "$TARGET_HOME" = "/home/$TARGET_USER" ] \
    || die "expected HOME=/home/$TARGET_USER, got '$TARGET_HOME' — refusing to write into a non-standard home"

BASHRC="$TARGET_HOME/.bashrc"
[ -f "$BASHRC" ] || die "$BASHRC does not exist — this script edits .bashrc and cannot proceed"

# The config folder: ~/.claude, or the one Claude Code's own CLAUDE_CONFIG_DIR
# names, for a second account on the same machine. It must sit in this home.
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$TARGET_HOME/.claude}"
CLAUDE_DIR="${CLAUDE_DIR%/}"
case "$CLAUDE_DIR" in
    "$TARGET_HOME"/*) ;;
    *) die "CLAUDE_CONFIG_DIR='$CLAUDE_DIR' is not a folder under $TARGET_HOME — refusing" ;;
esac
SETTINGS="$CLAUDE_DIR/settings.json"
CLAUDEMD="$CLAUDE_DIR/CLAUDE.md"
LOCAL_BIN="$TARGET_HOME/.local/bin"
CLAUDE_BIN="$LOCAL_BIN/claude"

# ---------------------------------------------------------------------------
# Managed configuration
# ---------------------------------------------------------------------------
#
# Why each .bashrc export — recap (full justification is in the repo's commit
# history; values are verified against Anthropic's current docs):
#
#   CLAUDE_CODE_EFFORT_LEVEL=xhigh
#       The environment variable sets Extra-high effort for Opus 5.6 in
#       terminal and GUI launches, including subagents. Opus 5.6 otherwise
#       defaults to `medium`.
#
#   ANTHROPIC_MODEL='claude-opus-5-6[1m]'
#       Pin the exact model with its 1M-context suffix, the ID Claude Code's
#       /model writes for Opus 5.6 (1M context). The full ID does not drift
#       with the `opus` alias when a later Opus ships.
#
#   CLAUDE_CODE_SUBAGENT_MODEL='claude-opus-5-6[1m]'
#       The default model of every subagent, including built-in Explore and
#       Plan, that names no model of its own. A subagent whose definition
#       names a model (a `model:` line in ~/.claude/agents/*.md) gets that
#       model.
#
#   (no CLAUDE_CODE_SUBAGENT_MODEL_FORCE here; settings.json sets it to "0")
#       FORCE=1, which earlier revisions exported, applies the default even to
#       a subagent whose definition names another model, and does so
#       silently: the subagent's type still reads as the model it asked for
#       while it runs as the default (seen 2026-12-08: agents defined as
#       claude-fable-5-2[1m] ran as Opus for days). settings.json's env sets
#       it to "0" so that a shell started before the upgrade, still holding
#       the old FORCE=1, cannot force it either.
#
#   CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000
#       Raise the per-response output ceiling to Opus 5.6's max (128k) so
#       that adaptive thinking + the answer have room to breathe (they
#       share this budget).
#
#   DISABLE_ERROR_REPORTING=1
#       Opt out of sending Claude Code internal error messages and stack
#       traces to Anthropic's third-party error tracking service (otherwise
#       enabled by default on Pro/Max plans since v2.1.198). Unlike
#       DISABLE_TELEMETRY or CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC, this
#       does NOT disable GrowthBook feature-flag evaluation (preserving
#       Remote Control, synced skills/plugins, advisor, and idle compaction).
#
#   CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1
#       Disable the "How is Claude doing this session?" survey and its
#       follow-up transcript-share prompt without disabling feature flags.
#
#   DISABLE_FEEDBACK_COMMAND=1
#       Disable `/feedback`, `/bug`, `/share`, and Claude-drafted feedback
#       uploads (which otherwise upload transcripts to GCS for 5 years).
#
#   CLAUDE_CODE_DISABLE_ORG_MEMORY=1
#       Keep auto-memory on this machine only. Claude Code 2.1.317 can sync
#       the memory directory with "memory stores" held in the claude.ai
#       account (personal and team), which then appear on every machine
#       signed in to that account. The sync is rolled out server-side
#       (feature flag `tengu_haze_glass`) and allowed by the organisation's
#       `allow_memory_sync` policy, so it can switch on without any local
#       change; this variable is the client's own off switch, checked before
#       either of them. Local auto-memory keeps working.
#
# ACCOUNT ISOLATION (the settings.json keys added in this revision)
# -----------------------------------------------------------------
# Threat model: someone who takes over the claude.ai account, from anywhere,
# without touching this machine. They should find nothing of this machine's
# work in the account, and be unable to run anything here through it. Every
# key below is read from user settings by Claude Code 2.1.317 (descriptions
# quoted from its settings schema):
#
#   autoUploadSessions = false
#       "Mirror local sessions to claude.ai as view-only". Off: transcripts
#       stay in ~/.claude/projects on this disk.
#   remoteControlAtStartup = false, disableRemoteControl = true
#       Remote Control relays a live session through claude.ai/code and lets
#       the account drive it. Sessions here run with bypassPermissions, so an
#       account takeover would mean running commands on this machine.
#       Disabling it also blocks `claude remote-control`, `--rc` and the
#       in-session toggle.
#   syncClaudeAiSkills = false, syncClaudeAiPlugins = false
#       Skills and plugins enabled on claude.ai are downloaded into every
#       signed-in Claude Code; a plugin can carry hooks and MCP servers that
#       run here. Off: nothing more is downloaded, and previously synced ones
#       are moved to ~/.claude/{skills,plugins}/.trash at the next launch.
#   disableClaudeAiConnectors = true
#       claude.ai MCP connectors (mail, drive, documents and any custom
#       remote MCP server added to the account) are not fetched or connected
#       here, so the account cannot add tools to these sessions, and session
#       content is not sent to those services.
#   enableArtifact = false
#       The Artifact tool publishes pages to the claude.ai account (private,
#       but stored there). Off: Claude cannot put work from this machine into
#       the account.
#
# These are client settings. claude.ai's own settings (model training,
# memory from chats, past-chat search) are separate and are set in the
# account itself.
#
# Marker convention: a fixed begin/end pair so the block can be located,
# verified, or removed deterministically across re-runs.
#
# PREVIOUS_BLOCKS, and PREVIOUS / PREVIOUS_ENV in settings_merge, are exactly
# what the preceding revisions of this script wrote. Those values, and only
# those, are upgraded in place -- the .bashrc block as a whole, settings.json
# key by key; any other difference from the current values is a hand edit and
# is refused.

MARKER_BEGIN='# >>> claude code config (managed by 00_install_claude_code.sh) >>>'
MARKER_END='# <<< claude code config (managed by 00_install_claude_code.sh) <<<'

read -r -d '' EXPECTED_BLOCK <<EOF || true
$MARKER_BEGIN
# Lock in Extra-high thinking effort for Opus 5.6 (1M context).
# DO NOT EDIT lines inside this block by hand — 00_install_claude_code.sh
# will refuse to run if anything inside the markers has been changed.
# To customize, delete the entire block (markers and all), edit the script
# to match what you want, then re-run.
export CLAUDE_CODE_EFFORT_LEVEL=xhigh
export ANTHROPIC_MODEL='claude-opus-5-6[1m]'
export CLAUDE_CODE_SUBAGENT_MODEL='claude-opus-5-6[1m]'
export CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000
export DISABLE_ERROR_REPORTING=1
export CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1
export DISABLE_FEEDBACK_COMMAND=1
export CLAUDE_CODE_DISABLE_ORG_MEMORY=1
$MARKER_END
EOF

# The blocks earlier revisions wrote, newest first.
read -r -d '' PREVIOUS_BLOCK_1 <<EOF || true
$MARKER_BEGIN
# Lock in Extra-high thinking effort for Opus 5.5 (1M context).
# DO NOT EDIT lines inside this block by hand — 00_install_claude_code.sh
# will refuse to run if anything inside the markers has been changed.
# To customize, delete the entire block (markers and all), edit the script
# to match what you want, then re-run.
export CLAUDE_CODE_EFFORT_LEVEL=xhigh
export ANTHROPIC_MODEL='claude-opus-5-5[1m]'
export CLAUDE_CODE_SUBAGENT_MODEL='claude-opus-5-5[1m]'
export CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000
export DISABLE_ERROR_REPORTING=1
export CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1
export DISABLE_FEEDBACK_COMMAND=1
export CLAUDE_CODE_DISABLE_ORG_MEMORY=1
$MARKER_END
EOF

read -r -d '' PREVIOUS_BLOCK_2 <<EOF || true
$MARKER_BEGIN
# Lock in Extra-high thinking effort for Opus 5.5 (1M context).
# DO NOT EDIT lines inside this block by hand — 00_install_claude_code.sh
# will refuse to run if anything inside the markers has been changed.
# To customize, delete the entire block (markers and all), edit the script
# to match what you want, then re-run.
export CLAUDE_CODE_EFFORT_LEVEL=xhigh
export ANTHROPIC_MODEL='claude-opus-5-5[1m]'
export CLAUDE_CODE_SUBAGENT_MODEL='claude-opus-5-5[1m]'
export CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1
export CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000
export DISABLE_ERROR_REPORTING=1
export CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1
export DISABLE_FEEDBACK_COMMAND=1
export CLAUDE_CODE_DISABLE_ORG_MEMORY=1
$MARKER_END
EOF

read -r -d '' PREVIOUS_BLOCK_3 <<EOF || true
$MARKER_BEGIN
# Lock in Extra-high thinking effort for Opus 5.5 (1M context).
# DO NOT EDIT lines inside this block by hand — 00_install_claude_code.sh
# will refuse to run if anything inside the markers has been changed.
# To customize, delete the entire block (markers and all), edit the script
# to match what you want, then re-run.
export CLAUDE_CODE_EFFORT_LEVEL=xhigh
export ANTHROPIC_MODEL='claude-opus-5-5[1m]'
export CLAUDE_CODE_SUBAGENT_MODEL='claude-opus-5-5[1m]'
export CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1
export CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000
export DISABLE_ERROR_REPORTING=1
export CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1
export DISABLE_FEEDBACK_COMMAND=1
$MARKER_END
EOF

read -r -d '' PREVIOUS_BLOCK_4 <<EOF || true
$MARKER_BEGIN
# Lock in Extra-high thinking effort for Opus 5.5 (1M context).
# DO NOT EDIT lines inside this block by hand — 00_install_claude_code.sh
# will refuse to run if anything inside the markers has been changed.
# To customize, delete the entire block (markers and all), edit the script
# to match what you want, then re-run.
export CLAUDE_CODE_EFFORT_LEVEL=xhigh
export ANTHROPIC_MODEL='claude-opus-5-5[1m]'
export CLAUDE_CODE_SUBAGENT_MODEL='claude-opus-5-5[1m]'
export CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1
export CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000
$MARKER_END
EOF

read -r -d '' PREVIOUS_BLOCK_5 <<EOF || true
$MARKER_BEGIN
# Lock in Extra-high thinking effort for Opus 5.5 (1M context).
# DO NOT EDIT lines inside this block by hand — 00_install_claude_code.sh
# will refuse to run if anything inside the markers has been changed.
# To customize, delete the entire block (markers and all), edit the script
# to match what you want, then re-run.
export CLAUDE_CODE_EFFORT_LEVEL=xhigh
export ANTHROPIC_MODEL='claude-opus-5-5'
export CLAUDE_CODE_SUBAGENT_MODEL='claude-opus-5-5'
export CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1
export CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000
$MARKER_END
EOF

CLAUDEMD_CONTENT='This account'\''s work usually involves subtle infrastructure and
system-config tasks where wrong answers are expensive. Multi-step
reasoning is expected for any non-trivial change. Think carefully
before committing to a plan or making file edits. Verify assumptions
against actual file contents rather than memory of "typical" patterns.
'

# The state helpers below print one word or die. Capture them with a plain
# assignment (STATE="$(helper)") so a refusal stops the script: inside a test
# or `case` the failure would be swallowed.

# Prints the .bashrc env block state: absent, current or previous. Dies on
# unbalanced or repeated markers, or a block that is neither.
bashrc_block_state() {
    local n_begin n_end existing
    n_begin="$(grep -cFx "$MARKER_BEGIN" "$BASHRC" || true)"
    n_end="$(grep -cFx "$MARKER_END" "$BASHRC" || true)"
    [ "$n_begin" = "$n_end" ] \
        || die "$BASHRC has $n_begin '$MARKER_BEGIN' lines but $n_end '$MARKER_END' lines — markers are unbalanced; refusing to touch"
    [ "$n_begin" -le 1 ] \
        || die "$BASHRC has $n_begin copies of the Claude Code env block — there must be at most one; refusing to touch"
    if [ "$n_begin" = 0 ]; then
        echo absent
        return
    fi
    # First BEGIN line through first END line, inclusive.
    existing="$(awk -v b="$MARKER_BEGIN" -v e="$MARKER_END" '
        $0 == b { p=1 }
        p { print }
        $0 == e { exit }
    ' "$BASHRC")"
    if [ "$existing" = "$EXPECTED_BLOCK" ]; then
        echo current
    elif [ "$existing" = "$PREVIOUS_BLOCK_1" ] || [ "$existing" = "$PREVIOUS_BLOCK_2" ] \
            || [ "$existing" = "$PREVIOUS_BLOCK_3" ] || [ "$existing" = "$PREVIOUS_BLOCK_4" ] \
            || [ "$existing" = "$PREVIOUS_BLOCK_5" ]; then
        echo previous
    else
        die "$(printf 'FATAL: existing Claude Code env block in %s does not match expected content.\nRefusing to overwrite. To proceed:\n  1. Open %s in an editor.\n  2. Delete the entire block (lines from "%s"\n     through "%s" inclusive).\n  3. Re-run this script.' "$BASHRC" "$BASHRC" "$MARKER_BEGIN" "$MARKER_END")"
    fi
}

# Replaces a previous revision's block with EXPECTED_BLOCK, keeping every
# other byte of .bashrc. The new file is written beside the real one (through a
# symlink, if .bashrc is one), keeps its mode, and is renamed over it.
replace_previous_block() {
    python3 - "$BASHRC" "$MARKER_BEGIN" "$MARKER_END" "$EXPECTED_BLOCK" \
        "$PREVIOUS_BLOCK_1" "$PREVIOUS_BLOCK_2" "$PREVIOUS_BLOCK_3" "$PREVIOUS_BLOCK_4" \
        "$PREVIOUS_BLOCK_5" <<'PYEOF'
import os
import sys
import tempfile

path = os.path.realpath(sys.argv[1])
begin, end, expected = (s.encode("utf-8") for s in sys.argv[2:5])
previous_blocks = [s.encode("utf-8") for s in sys.argv[5:]]

with open(path, "rb") as f:
    lines = f.read().splitlines(keepends=True)

begins = [i for i, line in enumerate(lines) if line.removesuffix(b"\n") == begin]
ends = [i for i, line in enumerate(lines) if line.removesuffix(b"\n") == end]
if len(begins) != 1 or len(ends) != 1 or ends[0] < begins[0]:
    sys.exit(f"[fatal] {path}: cannot locate exactly one Claude Code env block")
b, e = begins[0], ends[0]
newline = b"\n" if lines[e].endswith(b"\n") else b""
existing = b"".join(lines[b:e + 1])
if existing not in [block + newline for block in previous_blocks]:
    sys.exit(f"[fatal] {path}: the Claude Code env block is not a previous revision's block; refusing to replace it")

text = b"".join(lines[:b]) + expected + newline + b"".join(lines[e + 1:])
mode = os.stat(path).st_mode & 0o7777
fd, tmp = tempfile.mkstemp(prefix=".bashrc.new.", dir=os.path.dirname(path))
try:
    with os.fdopen(fd, "wb") as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp, mode)
    os.replace(tmp, path)
except BaseException:
    if os.path.lexists(tmp):
        os.unlink(tmp)
    raise
PYEOF
}

# Decides the settings.json merge and, in write mode, writes the merged result
# to DEST. Prints the state it found: current, previous (some managed keys
# hold the previous revision's values) or missing (some are absent). Exits 2, naming every conflict, on anything else.
#   settings_merge check SETTINGS
#   settings_merge write SETTINGS DEST
settings_merge() {
    python3 - "$@" <<'PYEOF'
import json
import os
import sys

mode, src = sys.argv[1], sys.argv[2]

WANT = {
    "model": "claude-opus-5-6[1m]",
    "effortLevel": "xhigh",
    "showThinkingSummaries": True,
    "skipDangerousModePermissionPrompt": True,
    "switchModelsOnFlag": False,
    "feedbackDrafts": "off",
    "feedbackSurveyRate": 0,
    "spinnerTipsEnabled": False,
    # Account isolation (see ACCOUNT ISOLATION in the header).
    "autoUploadSessions": False,
    "remoteControlAtStartup": False,
    "disableRemoteControl": True,
    "syncClaudeAiSkills": False,
    "syncClaudeAiPlugins": False,
    "disableClaudeAiConnectors": True,
    "enableArtifact": False,
}
WANT_PERMISSIONS = {
    "defaultMode": "bypassPermissions",
    "denyInsteadOfPrompting": True,
}
WANT_ENV = {
    "CLAUDE_CODE_EFFORT_LEVEL": "xhigh",
    "CLAUDE_CODE_SUBAGENT_MODEL": "claude-opus-5-6[1m]",
    "CLAUDE_CODE_SUBAGENT_MODEL_FORCE": "0",
    "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "128000",
    "DISABLE_ERROR_REPORTING": "1",
    "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY": "1",
    "DISABLE_FEEDBACK_COMMAND": "1",
    "CLAUDE_CODE_DISABLE_ORG_MEMORY": "1",
}
# Per model, under the canonical name (no [1m]), where /autocompact saves it.
# Only the keys named here are managed: /effort saves its level in the same entry.
WANT_MODEL_SETTINGS = {
    "claude-opus-5-6": {"autoCompactWindow": 1000000},
}
# Values earlier revisions wrote that this one changes, all of them per key: the
# Opus 5.5 model IDs, with [1m] and (before that) without, and
# CLAUDE_CODE_SUBAGENT_MODEL_FORCE "1", now "0".
PREVIOUS = {
    "model": ("claude-opus-5-5[1m]", "claude-opus-5-5"),
}
PREVIOUS_ENV = {
    "CLAUDE_CODE_SUBAGENT_MODEL": ("claude-opus-5-5[1m]", "claude-opus-5-5"),
    "CLAUDE_CODE_SUBAGENT_MODEL_FORCE": ("1",),
}


def fail(*lines):
    for line in lines:
        print(line, file=sys.stderr)
    sys.exit(2)


def same(a, b):
    return type(a) is type(b) and a == b


def holds(obj, want):
    return all(k in obj and same(obj[k], v) for k, v in want.items())


data = {}
if os.path.lexists(src):
    if not os.path.isfile(src):
        fail(f"[fatal] {src} exists but is not a regular file")
    try:
        with open(src) as f:
            data = json.load(f)
    except json.JSONDecodeError as e:
        fail(f"[fatal] {src} is not valid JSON: {e}")
if not isinstance(data, dict):
    fail(f"[fatal] {src} is not a JSON object (top-level must be {{...}})")
permissions = data.get("permissions", {})
if not isinstance(permissions, dict):
    fail(f"[fatal] {src} has 'permissions' but it is not a JSON object (got {type(permissions).__name__})")
env = data.get("env", {})
if not isinstance(env, dict):
    fail(f"[fatal] {src} has 'env' but it is not a JSON object (got {type(env).__name__})")
model_settings = data.get("modelSettings", {})
if not isinstance(model_settings, dict):
    fail(f"[fatal] {src} has 'modelSettings' but it is not a JSON object (got {type(model_settings).__name__})")
for m in WANT_MODEL_SETTINGS:
    if not isinstance(model_settings.get(m, {}), dict):
        fail(f"[fatal] {src} has 'modelSettings.{m}' but it is not a JSON object (got {type(model_settings[m]).__name__})")

# Each managed key on its own: absent, the wanted value, or a value an earlier
# revision wrote. A file can hold a mix -- /model writes the model key
# alone -- and is upgraded key by key. Any other value is a hand edit.
def previous_value(have, previous, key):
    return key in have and any(same(have[key], v) for v in previous.get(key, ()))


conflicts = [f"  {k}: have {data[k]!r}, want {v!r}"
             for k, v in WANT.items()
             if k in data and not same(data[k], v) and not previous_value(data, PREVIOUS, k)]
conflicts += [f"  permissions.{k}: have {permissions[k]!r}, want {v!r}"
              for k, v in WANT_PERMISSIONS.items()
              if k in permissions and not same(permissions[k], v)]
conflicts += [f"  env.{k}: have {env[k]!r}, want {v!r}"
              for k, v in WANT_ENV.items()
              if k in env and not same(env[k], v) and not previous_value(env, PREVIOUS_ENV, k)]
conflicts += [f"  modelSettings.{m}.{k}: have {model_settings[m][k]!r}, want {v!r}"
              for m, want in WANT_MODEL_SETTINGS.items()
              for k, v in want.items()
              if k in model_settings.get(m, {}) and not same(model_settings[m][k], v)]
if conflicts:
    fail(f"[fatal] existing values in {src} differ from what this script wants:",
         *conflicts,
         "Refusing to overwrite. To proceed: open the file by hand,",
         "either change the values to the wanted ones or delete the",
         "conflicting keys, then re-run this script.")
if (holds(data, WANT) and holds(permissions, WANT_PERMISSIONS) and holds(env, WANT_ENV)
        and all(holds(model_settings.get(m, {}), want) for m, want in WANT_MODEL_SETTINGS.items())):
    state = "current"
elif (any(previous_value(data, PREVIOUS, k) and not same(data[k], v) for k, v in WANT.items())
        or any(previous_value(env, PREVIOUS_ENV, k) and not same(env[k], v) for k, v in WANT_ENV.items())):
    state = "previous"
else:
    state = "missing"

print(state)
if mode == "write":
    data.update(WANT)
    permissions.update(WANT_PERMISSIONS)
    data["permissions"] = permissions
    env.update(WANT_ENV)
    data["env"] = env
    for m, want in WANT_MODEL_SETTINGS.items():
        model_settings.setdefault(m, {}).update(want)
    data["modelSettings"] = model_settings
    with open(sys.argv[3], "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
PYEOF
}

# Prints the CLAUDE.md state: absent or current. Dies on anything else.
claudemd_state() {
    if [ ! -e "$CLAUDEMD" ] && [ ! -L "$CLAUDEMD" ]; then
        echo absent
        return
    fi
    [ -f "$CLAUDEMD" ] || die "$CLAUDEMD exists but is not a regular file — refusing to touch"
    # Byte-exact compare: $(cat ...) would strip trailing newlines.
    printf '%s' "$CLAUDEMD_CONTENT" | cmp -s - "$CLAUDEMD" \
        || die "$(printf 'FATAL: %s already exists with different content.\nRefusing to overwrite. If the existing content is your own customization,\nleave it. If it is stale and you want this script to manage it again,\ndelete the file and re-run.' "$CLAUDEMD")"
    echo current
}

# ---------------------------------------------------------------------------
# (0) check every managed item before changing anything
# ---------------------------------------------------------------------------
#
# A refusal here leaves the machine as it was, binary included. Each write step
# below decides again from the file as it is at that moment.

section "(0) check existing configuration"

BLOCK_STATE="$(bashrc_block_state)"
info "$BASHRC env block: $BLOCK_STATE"
SETTINGS_STATE="$(settings_merge check "$SETTINGS")"
info "$SETTINGS managed keys: $SETTINGS_STATE"
CLAUDEMD_STATE="$(claudemd_state)"
info "$CLAUDEMD: $CLAUDEMD_STATE"

# ---------------------------------------------------------------------------
# (a) install Claude Code via Anthropic's official installer
# ---------------------------------------------------------------------------
#
# The installer downloads a signed native binary for the current platform and
# places it at $HOME/.local/bin/claude. There is no published SHA for
# install.sh itself — Anthropic's chain of trust is on the binary the
# installer fetches, not on install.sh. We therefore do not attempt to
# verify install.sh and just run it the way the docs document it.

INSTALLER_URL="https://claude.ai/install.sh"

section "(a) install/update Claude Code via $INSTALLER_URL"

if [ -e "$CLAUDE_BIN" ]; then
    [ -x "$CLAUDE_BIN" ] || die "$CLAUDE_BIN exists but is not executable — refusing to touch it"
fi
info "downloading and running $INSTALLER_URL (latest channel)"
curl -fsSL "$INSTALLER_URL" | bash
[ -x "$CLAUDE_BIN" ] \
    || die "after running installer, $CLAUDE_BIN does not exist or is not executable — installer must have failed"

# Run --version via full path; we have not yet confirmed PATH includes ~/.local/bin
# in this shell (that's step (b) below).
VER_LINE="$("$CLAUDE_BIN" --version 2>&1 | head -1 || true)"
[ -n "$VER_LINE" ] || die "'$CLAUDE_BIN --version' produced no output"
info "claude --version: $VER_LINE"
CLAUDE_VERSION="${VER_LINE%% *}"
[[ "$CLAUDE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "cannot parse Claude Code version from '$VER_LINE'"
dpkg --compare-versions "$CLAUDE_VERSION" ge 2.1.354 \
    || die "Opus 5.6 requires Claude Code 2.1.354 or later, got $CLAUDE_VERSION"

# ---------------------------------------------------------------------------
# (b) ensure ~/.local/bin is on PATH in ~/.bashrc
# ---------------------------------------------------------------------------
#
# Anthropic's installer may or may not append a PATH line itself (depends
# on shell detection and existing config). We check for ANY `export PATH=…`
# line that mentions `.local/bin` and only append if there is none.
# Tolerant of common variants ($HOME, ${HOME}, /home/<user>, with or
# without quotes).

section "(b) ~/.local/bin on PATH in $BASHRC"

if grep -Eq '^[[:space:]]*export[[:space:]]+PATH=.*\.local/bin' "$BASHRC"; then
    info "$BASHRC already has an 'export PATH=' line that references .local/bin — leaving alone"
else
    info "appending PATH export to $BASHRC (no existing reference to .local/bin found)"
    {
        printf '\n'
        printf '# Added by 00_install_claude_code.sh — claude lives in ~/.local/bin\n'
        printf 'export PATH="$HOME/.local/bin:$PATH"\n'
    } >> "$BASHRC"
fi

# ---------------------------------------------------------------------------
# (c) marker-delimited env block in ~/.bashrc
# ---------------------------------------------------------------------------

section "(c) Claude Code env block in $BASHRC"

BLOCK_STATE="$(bashrc_block_state)"
case "$BLOCK_STATE" in
    current)
        info "Claude Code env block already present and matches expected content — no change"
        ;;
    previous)
        info "replacing the previous revision's Claude Code env block in place"
        replace_previous_block
        ;;
    absent)
        info "appending Claude Code env block to $BASHRC"
        {
            printf '\n'
            printf '%s\n' "$EXPECTED_BLOCK"
        } >> "$BASHRC"
        ;;
    *)
        die "unexpected Claude Code env block state '$BLOCK_STATE'"
        ;;
esac
[ "$(bashrc_block_state)" = current ] \
    || die "$BASHRC Claude Code env block does not match the expected content after writing it"

# ---------------------------------------------------------------------------
# (d) merge managed keys into ~/.claude/settings.json
# ---------------------------------------------------------------------------
#
# Managed keys (top-level):
#     model                  = "claude-opus-5-6[1m]"
#     effortLevel            = "xhigh"          (also applies to older models)
#     showThinkingSummaries  = true             (Opus 5.6 thinks by default;
#                                                show a summary of that thinking)
#     skipDangerousModePermissionPrompt = true  (skip bypass-permissions confirmation)
#     switchModelsOnFlag     = false            (never auto-switch to fallback model)
#     feedbackDrafts         = "off"            (disable SendFeedback tool / transcript drafts)
#     feedbackSurveyRate     = 0                (disable session quality surveys)
#     spinnerTipsEnabled     = false            (disable spinner tips)
#     autoUploadSessions     = false            (no session mirror on claude.ai)
#     remoteControlAtStartup = false            (no Remote Control bridge at start)
#     disableRemoteControl   = true             (no Remote Control at all)
#     syncClaudeAiSkills     = false            (no skills pushed from the account)
#     syncClaudeAiPlugins    = false            (no plugins pushed from the account)
#     disableClaudeAiConnectors = true          (no claude.ai MCP connectors)
#     enableArtifact         = false            (no pages published to the account)
#
# Managed keys (under permissions):
#     permissions.defaultMode = "bypassPermissions"
#     permissions.denyInsteadOfPrompting = true
#         Even with bypassPermissions, some of Claude Code's own checks still
#         stop a tool call on an "approve this command?" prompt (e.g. an
#         `rm -rf` of a path held in a variable). With nobody at the screen,
#         such a call waited for hours (2026-11-11: six hours, overnight).
#         With this key the call is refused at once, Claude is told, and the
#         turn goes on: nothing ever waits for a person. It only refuses;
#         it never allows anything bypassPermissions would not.
#
# Managed keys (under env): duplicates of the bashrc exports, so any
# launch path that doesn't source .bashrc (GNOME/KDE desktop launchers,
# IDE-integrated terminals) still gets Extra-high effort and privacy settings.
#     env.CLAUDE_CODE_EFFORT_LEVEL         = "xhigh"
#     env.CLAUDE_CODE_SUBAGENT_MODEL       = "claude-opus-5-6[1m]"   (a default only)
#     env.CLAUDE_CODE_SUBAGENT_MODEL_FORCE = "0"   (not exported in .bashrc: an
#         explicit off, so a subagent whose definition names a model gets it
#         even under a shell that still holds an earlier revision's FORCE=1)
#     env.CLAUDE_CODE_MAX_OUTPUT_TOKENS    = "128000"
#     env.DISABLE_ERROR_REPORTING          = "1"
#     env.CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY = "1"
#     env.DISABLE_FEEDBACK_COMMAND         = "1"
#     env.CLAUDE_CODE_DISABLE_ORG_MEMORY   = "1"
#
# Managed keys (under modelSettings):
#     modelSettings.claude-opus-5-6.autoCompactWindow = 1000000
#         Unset, Claude Code's `auto` window summarizes the conversation near
#         400K tokens, even with the 1M context. With 1000000 it runs at about
#         967K. The size is saved per model version, so a new Opus starts on
#         `auto` again until it gets its own entry. Everything else under
#         modelSettings, such as other models or an effort level saved by
#         /effort, is left as it is.
#         https://code.claude.com/docs/en/model-config#set-the-auto-compact-window
#
# Behavior on re-run: each managed key is checked individually. If absent
# we set it; if present with the right value we leave it alone; if
# present with the previous revision's value we upgrade it; if present
# with any other value the script aborts with a precise diagnostic (see
# settings_merge). Unmanaged keys (yours: theme, tui, enabledPlugins,
# anything else you've added) are preserved untouched.

section "(d) merge managed keys into $SETTINGS"

mkdir -p "$CLAUDE_DIR"
SETTINGS_STATE="$(settings_merge check "$SETTINGS")"
if [ "$SETTINGS_STATE" = current ]; then
    info "$SETTINGS managed keys already match — no change"
else
    if [ ! -e "$SETTINGS" ]; then
        info "$SETTINGS does not exist — initializing with empty object"
        printf '{}\n' > "$SETTINGS"
    fi
    [ -f "$SETTINGS" ] || die "$SETTINGS exists but is not a regular file"

    # Compute the merged result via python3 (jq is not guaranteed at this
    # stage of the install). Tempfile + atomic rename so a SIGINT mid-write
    # can't corrupt the file; the tempfile takes the original's mode.
    TMP_SETTINGS="$(mktemp "${SETTINGS}.new.XXXXXX")"
    trap 'rm -f -- "$TMP_SETTINGS"' EXIT
    chmod --reference="$SETTINGS" -- "$TMP_SETTINGS"
    SETTINGS_STATE="$(settings_merge write "$SETTINGS" "$TMP_SETTINGS")"
    info "managed keys were: $SETTINGS_STATE"
    python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$TMP_SETTINGS" \
        || die "merged settings.json failed to re-parse — refusing to install it; original $SETTINGS untouched"
    mv -- "$TMP_SETTINGS" "$SETTINGS"
    trap - EXIT
fi
[ "$(settings_merge check "$SETTINGS")" = current ] \
    || die "$SETTINGS managed keys do not match the expected values after writing it"

info "$SETTINGS now contains:"
cat -- "$SETTINGS"

# ---------------------------------------------------------------------------
# (e) ~/.claude/CLAUDE.md adaptive-thinking nudge
# ---------------------------------------------------------------------------
#
# Opus 5.6 always uses adaptive reasoning — there is no API switch to force
# fixed-large thinking. The only documented way to bias the per-turn
# adaptive trigger upward is system-prompt / CLAUDE.md guidance:
# https://platform.claude.com/docs/en/build-with-claude/adaptive-thinking

section "(e) create $CLAUDEMD"

CLAUDEMD_STATE="$(claudemd_state)"
if [ "$CLAUDEMD_STATE" = current ]; then
    info "$CLAUDEMD already present and matches expected content — no change"
else
    printf '%s' "$CLAUDEMD_CONTENT" > "$CLAUDEMD"
    info "created $CLAUDEMD"
fi
[ "$(claudemd_state)" = current ] \
    || die "$CLAUDEMD does not match the expected content after writing it"

# ---------------------------------------------------------------------------
# done
# ---------------------------------------------------------------------------

section "success — Claude Code installed and configured"
info "Open a NEW shell (or run 'source ~/.bashrc') so the new env block takes effect."
info "Then run 'claude' and walk through the authentication flow on first launch."
info "Inside a session, verify Extra-high effort with the '/effort' slash command."

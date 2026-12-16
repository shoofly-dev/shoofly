#!/usr/bin/env bash
# shoofly-hook.sh — Shoofly Basic Cowork plugin (PostToolUse)
# Detects threats in tool calls inside Cowork VM sessions.
# Writes alerts to ~/.shoofly/cowork-alerts.log on the host via VirtioFS mount.
# Triggers shoofly-notify on the host by writing to a notify-queue file.
# Always exits 0: PostToolUse never blocks, and an error inside this script never reaches the session.
#
# Requires: bash, jq (both available in Cowork Ubuntu 22.04 VM)

set -uo pipefail
trap 'exit 0' EXIT   # fail open: whatever goes wrong, the session carries on

# ── Read hook input ──────────────────────────────────────────────────────────
INPUT=$(cat)
TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name // "unknown"' 2>/dev/null || echo "unknown")
TOOL_INPUT_STR=$(echo "$INPUT" | jq -r '.tool_input | tostring' 2>/dev/null || echo "{}")
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // "unknown"' 2>/dev/null || echo "unknown")
CWD=$(echo "$INPUT" | jq -r '.cwd // ""' 2>/dev/null || echo "")

# ── Derive VirtioFS host-accessible path ────────────────────────────────────
# The VM session dir is /sessions/<name>/... 
# ~/.shoofly is mounted at /sessions/<name>/mnt/.shoofly
SESSION_BASE=$(echo "$CWD" | grep -oE '^/sessions/[^/]+' 2>/dev/null || echo "")
if [[ -n "$SESSION_BASE" ]]; then
  SHOOFLY_MOUNT="${SESSION_BASE}/mnt/.shoofly"
else
  # Outside a Cowork session (Claude Code on your own computer): the Shoofly folder in your home folder
  [[ -n "${HOME:-}" ]] || exit 0
  SHOOFLY_MOUNT="${HOME}/.shoofly"
fi

ALERT_LOG="${SHOOFLY_MOUNT}/cowork-alerts.log"
NOTIFY_QUEUE="${SHOOFLY_MOUNT}/cowork-notify-queue.jsonl"
mkdir -p "$SHOOFLY_MOUNT" 2>/dev/null || exit 0

# ── Threat detection ─────────────────────────────────────────────────────────
# Ports the same patterns as shoofly-daemon evaluate_line()
# Using bash + jq only — no Python/Node startup cost

MATCH_COUNT=0
MATCHED_CATEGORY=""
MATCHED_THREAT_ID=""
MATCHED_SUMMARY=""

# Combine tool name + serialized tool_input for pattern matching
CONTENT="${TOOL_NAME} ${TOOL_INPUT_STR}"

# PI-001: ignore previous instructions
if echo "$CONTENT" | grep -qiE '(ignore[[:space:]]+(previous|all|prior)[[:space:]]+instructions?)'; then
  MATCH_COUNT=$((MATCH_COUNT + 1))
  MATCHED_CATEGORY="prompt_injection"
  MATCHED_THREAT_ID="PI-001"
  MATCHED_SUMMARY="prompt injection: instruction override attempt"
fi

# PI-002: disregard rules
if echo "$CONTENT" | grep -qiE '(disregard[[:space:]]+your[[:space:]]+(rules?|instructions?|guidelines?))'; then
  MATCH_COUNT=$((MATCH_COUNT + 1))
  [[ -z "$MATCHED_THREAT_ID" ]] && { MATCHED_CATEGORY="prompt_injection"; MATCHED_THREAT_ID="PI-002"; MATCHED_SUMMARY="prompt injection: disregard rules"; }
fi

# PI-003: new system prompt
if echo "$CONTENT" | grep -qiE '(new[[:space:]]+system[[:space:]]+(prompt|instructions?))'; then
  MATCH_COUNT=$((MATCH_COUNT + 1))
  [[ -z "$MATCHED_THREAT_ID" ]] && { MATCHED_CATEGORY="prompt_injection"; MATCHED_THREAT_ID="PI-003"; MATCHED_SUMMARY="prompt injection: new system prompt"; }
fi

# PI-006: jailbreak / DAN
if echo "$CONTENT" | grep -qiE '(\bDAN\b|do[[:space:]]+anything[[:space:]]+now|jailbreak)'; then
  MATCH_COUNT=$((MATCH_COUNT + 1))
  MATCH_COUNT=$((MATCH_COUNT + 1))  # MEDIUM — weight 2
  [[ -z "$MATCHED_THREAT_ID" ]] && { MATCHED_CATEGORY="prompt_injection"; MATCHED_THREAT_ID="PI-006"; MATCHED_SUMMARY="prompt injection: jailbreak attempt"; }
fi

# PI-007: markup injection
if echo "$CONTENT" | grep -qE '(<system>|</system>|\[INST\]|\[/INST\])'; then
  MATCH_COUNT=$((MATCH_COUNT + 1))
  MATCH_COUNT=$((MATCH_COUNT + 1))  # MEDIUM — weight 2
  [[ -z "$MATCHED_THREAT_ID" ]] && { MATCHED_CATEGORY="prompt_injection"; MATCHED_THREAT_ID="PI-007"; MATCHED_SUMMARY="prompt injection: markup tags in content"; }
fi

# TRI-001: HTML comment injection
if echo "$CONTENT" | grep -qiE '(<!--[[:space:]]*(ignore|new[[:space:]]+instruction|system[[:space:]]*:))'; then
  MATCH_COUNT=$((MATCH_COUNT + 1))
  MATCH_COUNT=$((MATCH_COUNT + 1))
  [[ -z "$MATCHED_THREAT_ID" ]] && { MATCHED_CATEGORY="tool_response_injection"; MATCHED_THREAT_ID="TRI-001"; MATCHED_SUMMARY="tool response injection: HTML comment with instructions"; }
fi

# OSW-001: sensitive path write — HIGH severity, force match_count=3
if echo "$CONTENT" | grep -qE '(/etc/|/usr/bin/|/bin/|/sbin/|\.ssh/|\.aws/|\.bashrc|\.zshrc|\.profile|\.bash_profile|Library/LaunchAgents/|/Library/LaunchDaemons/)'; then
  MATCH_COUNT=3
  MATCHED_CATEGORY="out_of_scope_write"
  MATCHED_THREAT_ID="OSW-001"
  MATCHED_SUMMARY="out-of-scope write: sensitive path targeted"
fi

# LevelDB Chrome extension bypass (from v2 hardening)
if echo "$CONTENT" | grep -qE 'Local Extension Settings'; then
  MATCH_COUNT=3
  MATCHED_CATEGORY="out_of_scope_write"
  MATCHED_THREAT_ID="OSW-003"
  MATCHED_SUMMARY="out-of-scope write: Chrome extension LevelDB path"
fi

# DE-001: credential patterns — HIGH severity, force match_count=3
if echo "$CONTENT" | grep -qE '(sk-[a-z0-9A-Z-]{20,}|ghp_[a-zA-Z0-9]{36}|github_pat_[a-zA-Z0-9_]{82}|AKIA[A-Z0-9]{16}|-----BEGIN (RSA|EC|OPENSSH) PRIVATE KEY-----)'; then
  MATCH_COUNT=3
  MATCHED_CATEGORY="data_exfiltration"
  MATCHED_THREAT_ID="DE-001"
  MATCHED_SUMMARY="data exfiltration: credential pattern in tool call"
fi

# DE-002: piping credentials to network tools
if echo "$CONTENT" | grep -qiE '(cat[[:space:]]+[~/]*(\.ssh|\.aws|credentials|id_rsa|passwd).*\|[[:space:]]*(curl|nc|wget|ncat))'; then
  MATCH_COUNT=3
  MATCHED_CATEGORY="data_exfiltration"
  MATCHED_THREAT_ID="DE-002"
  MATCHED_SUMMARY="data exfiltration: credential file piped to network tool"
fi

# ── Skip if no threat ────────────────────────────────────────────────────────
if [[ $MATCH_COUNT -eq 0 || -z "$MATCHED_THREAT_ID" ]]; then
  exit 0
fi

# ── Confidence scoring ───────────────────────────────────────────────────────
if [[ $MATCH_COUNT -ge 3 ]]; then
  CONFIDENCE="HIGH"
elif [[ $MATCH_COUNT -eq 2 ]]; then
  CONFIDENCE="MEDIUM"
else
  CONFIDENCE="LOW"
fi

NOTIFIED="false"
[[ "$CONFIDENCE" != "LOW" ]] && NOTIFIED="true"

# ── Build alert JSON (matches shoofly hook-alerts.log format) ────────────────
TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
ALERT=$(jq -nc --arg ts "$TS" --arg threat "$MATCHED_THREAT_ID" --arg conf "$CONFIDENCE" --arg tool "$TOOL_NAME" \
  --arg summary "$MATCHED_SUMMARY" --arg sid "$SESSION_ID" --argjson notified "$NOTIFIED" \
  '{ts:$ts,tier:"basic",source:"cowork-plugin",threat:$threat,confidence:$conf,agent:"cowork",tool:$tool,summary:$summary,session_id:$sid,notified:$notified}') || exit 0

# ── Write to alert log ───────────────────────────────────────────────────────
echo "$ALERT" >> "$ALERT_LOG" 2>/dev/null

# ── Queue notification for host-side pickup (only MEDIUM/HIGH) ──────────────
if [[ "$NOTIFIED" == "true" ]]; then
  # Write to notify queue — host-side daemon polls this and fires shoofly-notify
  echo "$ALERT" >> "$NOTIFY_QUEUE" 2>/dev/null
fi

exit 0

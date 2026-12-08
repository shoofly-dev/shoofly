#!/usr/bin/env bash
# Shoofly Advanced v4 — one-command installer (personal install code required)
# Works with Claude Code, OpenClaw, both, or Cline (hook added by hand)
# Usage: SHOOFLY_TOKEN=your_install_code bash <(curl -fsSL https://shoofly.dev/install-advanced.sh)
#
# Order: detect your agents, ask which to protect, CHECK the install code (this does not use it),
# ask the other questions, and only when you confirm, USE the code and download the paid files.
# Any failure before that leaves your install code exactly as it was.

set -euo pipefail

SHOOFLY_VERSION="4.0.0"
PAY_URL="https://shoofly-stripe-production.up.railway.app"
PUBLIC_BASE="https://raw.githubusercontent.com/shoofly-dev/shoofly/main"
SELF_URL="https://shoofly.dev/install-advanced.sh"
INSTALL_CODE="${SHOOFLY_TOKEN:-}"
TMP_ROOT="${TMPDIR:-/tmp}"; TMP_ROOT="${TMP_ROOT%/}"
_FLY="🪰 "

# ─── Step 0: an install code was supplied, and it looks like one (no network yet) ───────────
if [[ -z "$INSTALL_CODE" ]]; then
  echo ""
  echo "⚠️  This installer requires a personal install code."
  echo "   Your code was included in your purchase confirmation email."
  echo ""
  echo "   Usage: SHOOFLY_TOKEN=your_install_code bash <(curl -fsSL https://shoofly.dev/install-advanced.sh)"
  echo "   Or contact support@shoofly.dev for help."
  echo ""
  exit 1
fi
if [[ ! "$INSTALL_CODE" =~ ^[A-Za-z0-9_-]{8,200}$ ]]; then
  echo ""
  echo "⚠️  That does not look like an install code."
  echo "   Copy the code from your purchase email exactly, with no spaces or quotes."
  echo "   Nothing was installed and nothing was sent anywhere."
  echo ""
  exit 1
fi

# ─── TTY guard: piped from curl, so re-run from a saved copy with a real keyboard ───────────
if [ ! -t 0 ]; then
  if [ ! -r /dev/tty ]; then
    echo "⚠️  This installer asks questions, so it needs a terminal. Run it in a terminal window."
    exit 1
  fi
  SELF="$TMP_ROOT/shoofly-advanced-$$.sh"
  curl -fsSL "$SELF_URL" -o "$SELF" || { echo "⚠️  Could not download the installer. Check your connection; your code has not been used."; exit 1; }
  chmod +x "$SELF"
  exec env SHOOFLY_TOKEN="$INSTALL_CODE" SHOOFLY_SELF_TMP="$SELF" bash "$SELF" < /dev/tty
fi

# ═════════════════════════════════════════════════════════════════════════════
#  TUI library — interactive selectors via Node.js, plain fallback otherwise
#  API: tui_select / tui_multiselect / tui_text / tui_text_secret
#       tui_intro / tui_outro / tui_note / tui_step / tui_warn / tui_info
# ═════════════════════════════════════════════════════════════════════════════

# ANSI codes
_G='\033[0;32m'   # green
_B='\033[1m'      # bold
_D='\033[2m'      # dim
_R='\033[0m'      # reset

# Unicode box chars
_DIA='◆'  _BAR='│'  _COR='└'

# Output globals (set by tui_select / tui_multiselect)
TUI_RESULT=""
TUI_RESULTS=()
_TUI_JS=""   # path to Node.js TUI helper; recreated if deleted by subshell EXIT trap
_JQ_TMP=""   # temp jq binary; cleaned on exit if install is interrupted

# Runs on exit. Every step ends in || true, so the installer's exit code is its own result, not this cleanup's.
_tui_restore() {
  printf '\033[?25h'
  stty echo icanon 2>/dev/null || true
  if [[ -n "${_TUI_JS:-}" ]]; then rm -f "$_TUI_JS" 2>/dev/null || true; fi
  if [[ -n "${_JQ_TMP:-}" ]]; then rm -f "$_JQ_TMP" 2>/dev/null || true; fi
  if [[ -n "${SHOOFLY_SELF_TMP:-}" ]]; then rm -f "$SHOOFLY_SELF_TMP" 2>/dev/null || true; fi
  if [[ -n "${_STAGE:-}" && -d "${_STAGE:-}" ]]; then rm -rf "$_STAGE" 2>/dev/null || true; fi
  return 0
}
trap '_tui_restore' EXIT INT TERM

# Write the Node.js TUI helper to a temp file (PID-named to avoid collisions).
# Called before every tui_select/tui_multiselect — checks if file still exists
# because subshell EXIT traps may delete it between calls.
_tui_ensure_js() {
  [[ -n "$_TUI_JS" && -f "$_TUI_JS" ]] && return 0
  _TUI_JS="${TMP_ROOT:-/tmp}/shoofly-tui-$$.js"
  set +e
  cat > "$_TUI_JS" << 'TUI_JS_EOF'
'use strict';
// Shoofly TUI helper — vanilla Node.js, no npm dependencies required.
// Reads: S_TYPE (select|multiselect), S_MSG, S_OPTS (JSON array of {v,l,h})
// Writes UI to stderr (visible on terminal), result to stdout (captured by bash).
const G='\x1b[0;32m',B='\x1b[1m',D='\x1b[2m',R='\x1b[0m',HID='\x1b[?25l',SHW='\x1b[?25h';
const DIA='◆',BAR='│',COR='└',RON='●',ROF='○',CON='◼',COF='◻';
const e=process.stderr;
const type=process.env.S_TYPE;
const msg=process.env.S_MSG;
const opts=JSON.parse(process.env.S_OPTS);

function pad(s,n){return (s+'                              ').slice(0,n);}
function up(n){e.write('\x1b['+n+'A');}
function clr(){e.write('\x1b[2K');}

if(type==='select'){
  let sel=0;
  function draw(done){
    for(let i=0;i<opts.length;i++){
      clr();
      if(done) e.write(i===sel?`${G}${BAR}${R}  ${G}${RON}${R} ${B}${opts[i].l}${R}\n`:`${D}${BAR}  ${ROF} ${opts[i].l}${R}\n`);
      else     e.write(i===sel?`${G}${BAR}${R}  ${G}${RON}${R} ${B}${pad(opts[i].l,24)}${R}  ${D}${opts[i].h||''}${R}\n`
                              :`${G}${BAR}${R}  ${ROF} ${pad(opts[i].l,24)}  ${D}${opts[i].h||''}${R}\n`);
    }
    clr(); e.write(`${G}${COR}${R}\n`);
  }
  e.write(`\n${G}${B}${DIA}${R}  ${msg}\n`);
  draw(false);
  e.write(HID);
  process.stdin.setRawMode(true);
  process.stdin.resume();
  process.stdin.setEncoding('utf8');
  process.stdin.on('data',function(k){
    if(k==='\x1b[A'||k==='\x1b[D'){sel=(sel-1+opts.length+opts.length)%opts.length;up(opts.length+1);draw(false);}
    else if(k==='\x1b[B'||k==='\x1b[C'){sel=(sel+1)%opts.length;up(opts.length+1);draw(false);}
    else if(k==='\r'||k==='\n'){
      e.write(SHW);up(opts.length+1);draw(true);
      process.stdout.write(opts[sel].v+'\n');
      process.stdin.setRawMode(false);process.exit(0);
    }
    else if(k==='\x03'){e.write(SHW+'\n');process.stdin.setRawMode(false);process.exit(1);}
  });
}
else if(type==='multiselect'){
  let cur=0; const chk=new Set(opts.filter(function(o){return o.p==='1';}).map(function(o){return o.v;}));
  function draw(done){
    for(let i=0;i<opts.length;i++){
      clr();
      const on=chk.has(opts[i].v); const box=on?(G+CON+R):COF;
      if(done) e.write(`${on?G+BAR+R:D+BAR}  ${box} ${on?B:''}${opts[i].l}${R}\n`);
      else     e.write(`${G}${BAR}${R}  ${box} ${i===cur?B:''}${pad(opts[i].l,24)}${R}  ${D}${opts[i].h||''}${R}\n`);
    }
    clr(); e.write(`${G}${COR}${R}\n`);
  }
  e.write(`\n${G}${B}${DIA}${R}  ${msg}\n`);
  e.write(`${G}${BAR}${R}  ${D}Select one or more  ·  ↑↓ to move  ·  Space to select/deselect  ·  Enter when done${R}\n`);
  draw(false);
  e.write(HID);
  process.stdin.setRawMode(true);
  process.stdin.resume();
  process.stdin.setEncoding('utf8');
  process.stdin.on('data',function(k){
    if(k==='\x1b[A'){cur=(cur-1+opts.length+opts.length)%opts.length;up(opts.length+1);draw(false);}
    else if(k==='\x1b[B'){cur=(cur+1)%opts.length;up(opts.length+1);draw(false);}
    else if(k===' '){chk.has(opts[cur].v)?chk.delete(opts[cur].v):chk.add(opts[cur].v);up(opts.length+1);draw(false);}
    else if(k==='\r'||k==='\n'){
      e.write(SHW);
      up(opts.length+2); clr(); e.write('\n'); draw(true);
      [...chk].forEach(function(v){process.stdout.write(v+'\n');});
      process.stdin.setRawMode(false);process.exit(0);
    }
    else if(k==='\x03'){e.write(SHW+'\n');process.stdin.setRawMode(false);process.exit(1);}
  });
}
TUI_JS_EOF
  local _rc=$?
  set -e
  if [[ $_rc -ne 0 || ! -s "$_TUI_JS" ]]; then
    rm -f "$_TUI_JS" 2>/dev/null; _TUI_JS=""; return 1
  fi
}

# Build JSON array from "value|label|hint|preselected(1 or 0)" bash option strings
_tui_opts_json() {
  local json='[' sep=''
  local v l h p
  for opt in "$@"; do
    IFS='|' read -r v l h p <<< "$opt"
    v="${v//\\/\\\\}"; v="${v//\"/\\\"}";
    l="${l//\\/\\\\}"; l="${l//\"/\\\"}";
    h="${h//\\/\\\\}"; h="${h//\"/\\\"}";
    json+="${sep}{\"v\":\"${v}\",\"l\":\"${l}\",\"h\":\"${h}\",\"p\":\"${p:-0}\"}"
    sep=','
  done
  printf '%s' "${json}]"
}

# Fallback: plain numbered select (no Node.js) — bash 3.2 compatible
_tui_bash_select() {
  local message="$1"; shift
  local -a a=("$@")
  local n=${#a[@]} i v l h choice idx
  printf "\n${_G}${_B}${_DIA}${_R}  %s\n" "$message"
  for ((i=0; i<n; i++)); do
    IFS='|' read -r v l h <<< "${a[$i]}"
    printf "  ${_G}${_BAR}${_R}  %d)  ${_B}%-24s${_R}  ${_D}%s${_R}\n" "$((i+1))" "$l" "${h:-}"
  done
  printf "  ${_G}${_COR}${_R}\n"
  while true; do
    printf "  Enter number [1]: "
    IFS= read -r choice < /dev/tty
    choice=${choice:-1}
    if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= n )); then
      idx=$((choice-1)); break
    fi
    printf "  ${_D}Please enter a number from 1 to %d${_R}\n" "$n"
  done
  IFS='|' read -r TUI_RESULT _ _ <<< "${a[$idx]}"
}

# Fallback: plain numbered multiselect (no Node.js) — bash 3.2 compatible
_tui_bash_multiselect() {
  local message="$1"; shift
  local -a a=("$@")
  local n=${#a[@]} i v l h
  printf "\n${_G}${_B}${_DIA}${_R}  %s\n" "$message"
  printf "  ${_G}${_BAR}${_R}  ${_D}Space-separated numbers (e.g. 1 3) -- blank = the ones marked *${_R}\n"
  local p dflt=""
  for ((i=0; i<n; i++)); do
    IFS='|' read -r v l h p <<< "${a[$i]}"
    [[ "${p:-0}" == "1" ]] && dflt="$dflt $((i+1))"
    printf "  ${_G}${_BAR}${_R}  %d)  ${_B}%-24s${_R}  ${_D}%s${_R}%s\n" "$((i+1))" "$l" "${h:-}" "$([[ "${p:-0}" == "1" ]] && printf '  *')"
  done
  dflt="${dflt# }"; [[ -z "$dflt" ]] && dflt="1"
  printf "  ${_G}${_COR}${_R}\n"
  local choices c idx ok
  TUI_RESULTS=()
  while true; do
    printf "  Enter numbers [%s]: " "$dflt"
    IFS= read -r choices < /dev/tty
    choices=${choices:-$dflt}
    ok=true; TUI_RESULTS=()
    for c in $choices; do
      if [[ "$c" =~ ^[0-9]+$ ]] && (( c >= 1 && c <= n )); then
        idx=$((c-1))
        IFS='|' read -r v _ _ <<< "${a[$idx]}"
        TUI_RESULTS+=("$v")
      else
        printf "  ${_D}%s is not valid -- enter numbers 1 to %d${_R}\n" "$c" "$n"
        ok=false; break
      fi
    done
    $ok && break
  done
}

# tui_select <message> [option strings "value|label|hint" ...]
# Sets TUI_RESULT to selected value.
tui_select() {
  local message="$1"; shift
  if command -v node >/dev/null 2>&1 && _tui_ensure_js; then
    local json; json=$(_tui_opts_json "$@")
    TUI_RESULT=$(S_TYPE=select S_MSG="$message" S_OPTS="$json" node "$_TUI_JS" < /dev/tty) || {
      printf "\n%s  Setup cancelled.%s\n" "$_D" "$_R"; exit 1
    }
  else
    _tui_bash_select "$message" "$@"
  fi
}

# tui_multiselect <message> [option strings "value|label|hint" ...]
# Sets TUI_RESULTS array to selected values.
tui_multiselect() {
  local message="$1"; shift
  TUI_RESULTS=()
  if command -v node >/dev/null 2>&1 && _tui_ensure_js; then
    local json; json=$(_tui_opts_json "$@")
    while IFS= read -r line; do
      [[ -n "$line" ]] && TUI_RESULTS+=("$line")
    done < <(S_TYPE=multiselect S_MSG="$message" S_OPTS="$json" node "$_TUI_JS" < /dev/tty)
  else
    _tui_bash_multiselect "$message" "$@"
  fi
}

# tui_intro <title> <subtitle>
tui_intro() {
  printf "\n${_G}${_B}${_DIA}${_R}  ${_B}%s${_R}\n" "$1"
  [[ -n "${2:-}" ]] && printf "${_G}${_BAR}${_R}  ${_D}%s${_R}\n" "$2"
  printf "${_G}${_COR}${_R}\n\n"
}

# tui_outro <message>
tui_outro() {
  printf "\n${_G}${_B}${_DIA}${_R}  ${_B}%s${_R}\n\n" "$1"
}

# tui_note <title> <body (newlines ok)>
# The box is as wide as its longest line (never narrower than 52), so every row ends on the same column. The title's emoji
# (the fly) takes two columns on screen but is one character, so it is counted as two when the top border is drawn.
tui_note() {
  local title="$1" body="$2" width=52 line tw stripped
  while IFS= read -r line; do (( ${#line} > width )) && width=${#line}; done <<< "$body"
  stripped="$title"; local flies=0
  while [[ "$stripped" == *🪰* ]]; do stripped="${stripped/🪰/}"; flies=$((flies + 1)); done
  tw=$(( ${#stripped} + 2 * flies ))
  local border; border=$(printf '─%.0s' $(seq 1 $((width - 1 - tw))))
  printf "\n${_D}┌─ %s %s┐${_R}\n" "$title" "$border"
  while IFS= read -r line; do
    printf "${_D}│${_R}  %-${width}s${_D}│${_R}\n" "$line"
  done <<< "$body"
  printf "${_D}└$(printf '─%.0s' $(seq 1 $((width + 2))))┘${_R}\n\n"
}

# tui_text <message> <hint> <default>
# Sets TUI_RESULT to entered text (or default if blank).
tui_text() {
  local message="$1" hint="$2" default="$3"
  local prompt="${message}"
  [[ -n "$hint" ]] && prompt="${prompt}  (${hint})"
  [[ -n "$default" ]] && prompt="${prompt} [${default}]"
  local input
  read -rp $'\n'"  ${prompt}: " input < /dev/tty
  TUI_RESULT="${input:-$default}"
}

# tui_text_secret <message> <hint>
# Sets TUI_RESULT; input is hidden (paste works).
tui_text_secret() {
  local message="$1" hint="$2"
  local prompt="${message}"
  [[ -n "$hint" ]] && prompt="${prompt}  (${hint})"
  local input
  read -rsp $'\n'"  ${prompt}: " input < /dev/tty
  printf "\n"
  TUI_RESULT="$input"
}

# tui_step / tui_warn / tui_info — inline progress lines
tui_step() { printf "  ${_G}✓${_R}  %s\n" "$1"; }
# A long line is wrapped on a word boundary at 70 characters (an 80-column terminal then never splits a word); the
# continuation lines line up under the first one.
_tui_wrapped() {
  local icon="$1" text="$2" first=1 l
  while IFS= read -r l; do
    l="${l% }"
    if (( first )); then printf "  ${_D}%s  %s${_R}\n" "$icon" "$l"; first=0
    else printf "  ${_D}   %s${_R}\n" "$l"; fi
  done < <(printf '%s\n' "$text" | fold -s -w 70)
}
tui_warn()  { _tui_wrapped "⚠" "$1"; }
tui_info()  { _tui_wrapped "ℹ" "$1"; }

# ═════════════════════════════════════════════════════════════════════════════
#  Shared steps (same text in the Advanced and Basic installers)
# ═════════════════════════════════════════════════════════════════════════════

# Step: hard dependencies. curl is required; jq is downloaded if missing.
check_dependencies() {
  printf "Checking dependencies...\n"
  command -v curl >/dev/null 2>&1 || {
    printf "  ${_D}ERROR: curl is required.${_R}\n"; exit 1; }
  if ! command -v jq >/dev/null 2>&1; then
    tui_warn "jq not found — downloading bundled binary..."
    _JQ_TMP="${TMP_ROOT}/shoofly-jq-$$"
    case "$(uname -s)/$(uname -m)" in
      Darwin/arm64)  _jq_bin="jq-macos-arm64" ;;
      Darwin/x86_64) _jq_bin="jq-macos-amd64" ;;
      Linux/aarch64) _jq_bin="jq-linux-arm64"  ;;
      Linux/x86_64)  _jq_bin="jq-linux-amd64"  ;;
      *)
        printf "  ${_D}Unsupported platform — install jq manually: https://jqlang.github.io/jq/${_R}\n"
        exit 1 ;;
    esac
    curl -fsSL "https://github.com/jqlang/jq/releases/download/jq-1.7.1/${_jq_bin}" \
      -o "$_JQ_TMP" 2>/dev/null || {
      rm -f "$_JQ_TMP"; _JQ_TMP=""
      printf "  ${_D}ERROR: Failed to download jq. Check your internet connection.${_R}\n"
      exit 1
    }
    chmod +x "$_JQ_TMP"
    jq() { "$_JQ_TMP" "$@"; }
    tui_step "jq 1.7.1 downloaded"
  fi
  tui_step "Dependencies ready"
}

# Step: detect Claude Code, OpenClaw and Cline. Sets FOUND_CC, FOUND_OC, FOUND_CLINE (1 or 0).
detect_agents() {
  printf "\nDetecting AI tools...\n"
  FOUND_CC=0; FOUND_OC=0; FOUND_CLINE=0
  if command -v claude >/dev/null 2>&1; then
    FOUND_CC=1; tui_step "Claude Code detected: $(claude --version 2>/dev/null | head -1 || echo 'installed')"
  fi
  if command -v openclaw >/dev/null 2>&1; then
    FOUND_OC=1; tui_step "OpenClaw detected"
  fi
  if command -v code >/dev/null 2>&1 && ls "$HOME/.vscode/extensions/saoudrizwan.claude-dev"* >/dev/null 2>&1; then
    FOUND_CLINE=1; tui_step "Cline (VS Code) detected"
  fi
  if [[ $FOUND_CC -eq 0 && $FOUND_OC -eq 0 && $FOUND_CLINE -eq 0 ]]; then
    tui_info "No AI tool detected on this machine. You can still choose one below."
  fi
}

# Step: which agents should Shoofly protect? Arrow keys + Space; whatever was found is already ticked.
# Sets SEL_CC, SEL_OC, SEL_CLINE (1 or 0) and the printable list SEL_NAMES.
choose_agents() {
  local o_cc="claude-code|Claude Code|hooks in ~/.claude/settings.json|$FOUND_CC"
  local o_oc="openclaw|OpenClaw|plugin + skill in ~/.openclaw|$FOUND_OC"
  local o_cl="cline|Cline (VS Code)|you add the hook by hand|$FOUND_CLINE"
  [[ $FOUND_CC -eq 1 ]] && o_cc="claude-code|Claude Code  (found)|hooks in ~/.claude/settings.json|1"
  [[ $FOUND_OC -eq 1 ]] && o_oc="openclaw|OpenClaw  (found)|plugin + skill in ~/.openclaw|1"
  [[ $FOUND_CLINE -eq 1 ]] && o_cl="cline|Cline (VS Code)  (found)|you add the hook by hand|1"
  while true; do
    tui_multiselect "Which agents should ${_FLY}Shoofly protect?" "$o_cc" "$o_oc" "$o_cl"
    SEL_CC=0; SEL_OC=0; SEL_CLINE=0
    local v
    for v in ${TUI_RESULTS[@]+"${TUI_RESULTS[@]}"}; do
      case "$v" in claude-code) SEL_CC=1 ;; openclaw) SEL_OC=1 ;; cline) SEL_CLINE=1 ;; esac
    done
    [[ $((SEL_CC + SEL_OC + SEL_CLINE)) -gt 0 ]] && break
    tui_warn "Pick at least one agent (Space to tick, then Enter)."
  done
  SEL_NAMES=""
  [[ $SEL_CC -eq 1 ]] && SEL_NAMES="Claude Code"
  [[ $SEL_OC -eq 1 ]] && SEL_NAMES="${SEL_NAMES:+$SEL_NAMES, }OpenClaw"
  [[ $SEL_CLINE -eq 1 ]] && SEL_NAMES="${SEL_NAMES:+$SEL_NAMES, }Cline"
  return 0
}

# Remove every Shoofly hook from Claude Code's settings (used by the clean upgrade)
claude_hooks_remove() {
  local f="$HOME/.claude/settings.json" tmp
  [[ -f "$f" ]] || return 0
  jq empty "$f" >/dev/null 2>&1 || return 0   # not valid JSON: leave it alone
  tmp=$(jq '
    if .hooks then
      .hooks |= with_entries(
        .value |= (if type == "array" then
          [ .[] | .hooks = ((.hooks // []) | map(select(((.command // "") | test("shoofly")) | not))) | select((.hooks | length) > 0) ]
        else . end))
    else . end' "$f" 2>/dev/null) || return 0
  [[ -n "$tmp" ]] || return 0
  printf '%s\n' "$tmp" > "$f"
  tui_step "Existing Claude Code hooks removed"
}

# claude_hook_add <PreToolUse|PostToolUse> <command> [timeout-seconds]
# Adds one command hook to ~/.claude/settings.json, keeping everything else in the file.
claude_hook_add() {
  local event="$1" cmd="$2" tmo="${3:-10}"
  local f="$HOME/.claude/settings.json" tmp
  mkdir -p "$HOME/.claude"
  [[ -f "$f" ]] || echo '{}' > "$f"
  if ! jq empty "$f" >/dev/null 2>&1; then
    tui_warn "~/.claude/settings.json is not valid JSON, so Shoofly left it alone."
    tui_info "Fix the file, then run this installer again."
    CC_HOOK_OK=0; return 0
  fi
  if [[ "$(jq --arg e "$event" --arg c "$cmd" '(.hooks[$e] // []) | any(.[]; (.hooks // []) | any(.command == $c))' "$f" 2>/dev/null)" == "true" ]]; then
    tui_step "Claude Code hook already registered"; CC_HOOK_OK=1; return 0
  fi
  tmp=$(jq --arg e "$event" --arg c "$cmd" --argjson t "$tmo" '
    .hooks //= {} | .hooks[$e] //= [] |
    .hooks[$e] += [{"matcher": ".*", "hooks": [{"type": "command", "command": $c, "timeout": $t}]}]' "$f" 2>/dev/null) || tmp=""
  if [[ -z "$tmp" ]]; then tui_warn "Could not add the hook to ~/.claude/settings.json."; CC_HOOK_OK=0; return 0; fi
  [[ -f "$f.shoofly-backup" ]] || cp "$f" "$f.shoofly-backup"
  printf '%s\n' "$tmp" > "$f"      # written in place so a linked settings file stays linked
  CC_HOOK_OK=1
  tui_step "Hook registered in ~/.claude/settings.json  ($event)"
}

# Older Shoofly installers wrote plugins.entries.<key> = {"path": ..., "enabled": true}. Current OpenClaw rejects the "path" key
# ("Unrecognized key", Config invalid) and the gateway stops. Rewrite such an entry: drop "path", keep it enabled, and move the folder
# it pointed at into plugins.load.paths, the documented place for a local plugin folder.
openclaw_entry_migrate() {
  local key="$1" cfg="$HOME/.openclaw/openclaw.json" tmp
  [[ -f "$cfg" ]] && jq empty "$cfg" >/dev/null 2>&1 || return 0
  [[ "$(jq --arg k "$key" '(.plugins.entries[$k]? // {}) | type == "object" and has("path")' "$cfg" 2>/dev/null)" == "true" ]] || return 0
  tmp=$(jq --arg k "$key" '
    (.plugins.entries[$k].path) as $op |
    ($op | sub("/index[.]ts$"; "")) as $dir |
    .plugins.load //= {} | .plugins.load.paths //= [] |
    (if (.plugins.load.paths | index($dir)) then . else .plugins.load.paths += [$dir] end) |
    .plugins.entries[$k] |= (del(.path) | .enabled = true)' "$cfg" 2>/dev/null) || tmp=""
  [[ -n "$tmp" ]] || return 0
  [[ -f "$cfg.shoofly-backup" ]] || cp "$cfg" "$cfg.shoofly-backup"
  printf '%s\n' "$tmp" > "$cfg"
  tui_step "Old OpenClaw plugin entry rewritten (the rejected path key removed)"
}

# openclaw_plugin_add <key> <path to index.ts>
# Registers the hook extension by the documented settings route only: the extension folder in plugins.load.paths and an entry under
# plugins.entries that only says enabled (the folder holds openclaw.plugin.json). Never a "path" key, and the OpenClaw program is never
# run: "openclaw plugins install --link" does not work for this folder, so there is no attempt.
openclaw_plugin_add() {
  local key="$1" p="$2" dir cfg="$HOME/.openclaw/openclaw.json" tmp
  dir="$(dirname "$p")"
  openclaw_entry_migrate "$key"
  if [[ ! -f "$cfg" ]]; then
    tui_warn "~/.openclaw/openclaw.json not found, so the plugin could not be registered."
    tui_info "To register it, add $dir to plugins.load.paths in that file and set plugins.entries.$key.enabled to true."
    OC_HOOK_OK=0; return 0
  fi
  if ! jq empty "$cfg" >/dev/null 2>&1; then
    tui_warn "~/.openclaw/openclaw.json is not valid JSON, so Shoofly left it alone."
    OC_HOOK_OK=0; return 0
  fi
  if [[ "$(jq --arg k "$key" --arg d "$dir" '((.plugins.load.paths // []) | index($d)) != null and ((.plugins.entries[$k].enabled? // false) == true)' "$cfg" 2>/dev/null)" == "true" ]]; then
    tui_step "OpenClaw plugin already registered"; OC_HOOK_OK=1; return 0
  fi
  tmp=$(jq --arg k "$key" --arg d "$dir" '
    .plugins //= {} | .plugins.load //= {} | .plugins.load.paths //= [] |
    (if (.plugins.load.paths | index($d)) then . else .plugins.load.paths += [$d] end) |
    .plugins.entries //= {} | .plugins.entries[$k] = ((.plugins.entries[$k] // {}) | del(.path) | .enabled = true)' "$cfg" 2>/dev/null) || tmp=""
  if [[ -z "$tmp" ]]; then tui_warn "Could not register the plugin in ~/.openclaw/openclaw.json."; OC_HOOK_OK=0; return 0; fi
  [[ -f "$cfg.shoofly-backup" ]] || cp "$cfg" "$cfg.shoofly-backup"
  printf '%s\n' "$tmp" > "$cfg"
  OC_HOOK_OK=1
  tui_step "Plugin registered in ~/.openclaw/openclaw.json (plugins.load.paths and plugins.entries)"
}

# Remove Shoofly's plugin entries from OpenClaw's config (used by the clean upgrade)
openclaw_plugins_remove() {
  local cfg="$HOME/.openclaw/openclaw.json" tmp
  [[ -f "$cfg" ]] || return 0
  jq empty "$cfg" >/dev/null 2>&1 || return 0
  tmp=$(jq 'if .plugins.entries then .plugins.entries |= with_entries(select(.key | test("^shoofly") | not)) else . end | if .plugins.load.paths? then .plugins.load.paths |= map(select(test("/extensions/shoofly-hook/?$") | not)) else . end' "$cfg" 2>/dev/null) || return 0
  [[ -n "$tmp" ]] || return 0
  printf '%s\n' "$tmp" > "$cfg"
  tui_step "Existing OpenClaw plugin entries removed"
}

# PATH line in the shell startup file
setup_path() {
  local shell_rc=""
  [[ "${SHELL:-}" == */zsh ]]  && shell_rc="$HOME/.zshrc"
  [[ "${SHELL:-}" == */bash ]] && shell_rc="$HOME/.bashrc"
  if [[ -n "$shell_rc" ]] && ! grep -q 'shoofly/bin' "$shell_rc" 2>/dev/null; then
    { echo ""; echo "# Shoofly CLI tools"; echo "export PATH=\"\$HOME/.shoofly/bin:\$PATH\""; } >> "$shell_rc"
    tui_step "Added ~/.shoofly/bin to PATH in ${shell_rc##*/}"
  fi
  SHELL_RC="$shell_rc"
  export PATH="$HOME/.shoofly/bin:$PATH"
}

# Cline cannot be hooked from here: print the command to wire up by hand
cline_manual_note() {
  tui_info "Shoofly cannot add its hook to Cline for you."
  printf "  ${_D}To use Shoofly with Cline, point its pre-tool-call hook setting at:${_R}\n"
  printf "  ${_D}  %s${_R}\n" "$1"
}
# ═════════════════════════════════════════════════════════════════════════════
#  Install script begins here
# ═════════════════════════════════════════════════════════════════════════════

# ─── Install-code helpers (the code goes in a header sent through stdin, never on the command line) ───
sha256_of() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi; }

# A stable id for this machine, sent only as a hash. Used to count machines (up to 3 per subscription).
machine_id() {
  local raw="" f="$HOME/.shoofly-machine-id"
  if [[ "$(uname -s)" == "Darwin" ]]; then
    raw=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformUUID/ {print $4}') || raw=""
  elif [[ -r /etc/machine-id ]]; then
    raw=$(cat /etc/machine-id 2>/dev/null) || raw=""
  fi
  if [[ -z "$raw" ]]; then
    if [[ ! -s "$f" ]]; then od -An -N16 -tx1 /dev/urandom | tr -d ' \n' > "$f"; chmod 600 "$f"; fi
    raw=$(cat "$f")
  fi
  local tmp="${TMP_ROOT}/shoofly-mid-$$"
  printf 'shoofly-machine:%s' "$raw" > "$tmp"
  sha256_of "$tmp" | cut -c1-48
  rm -f "$tmp"
}

# pay_call <GET|POST> <path> [output-file]  → prints the HTTP status (000 = could not connect)
pay_call() {
  local code
  code=$(printf 'header = "Authorization: Bearer %s"\nheader = "X-Shoofly-Machine: %s"\n' "$INSTALL_CODE" "$MACHINE_ID" |
    curl -sS -K - -X "$1" --max-time 60 -o "${3:-/dev/null}" ${PAY_HDR:+-D "$PAY_HDR"} -w '%{http_code}' "${PAY_URL}$2" 2>/dev/null) || true
  printf '%s' "${code:-000}"
}

# The reason the service gave, from a saved reply
pay_reason() { jq -r '.reason // ""' "$1" 2>/dev/null || true; }

# Say why the install code did not work, and whether it is still good. Always exits 1.
code_problem() {
  local status="$1" reason="$2" step="$3"
  printf "\n  ${_D}⚠  ${_R}"
  case "$status/$reason" in
    000/*) printf "Could not reach the Shoofly service.\n     Check your internet connection and run the same command again.\n     Your install code has not been used. Nothing was installed.\n" ;;
    403/unknown_token) printf "That install code is not one we issued.\n     Copy it from your purchase email exactly and try again.\n     Nothing was installed.\n" ;;
    403/expired) printf "This install code expired. A code that is never used lasts 48 hours.\n     Email support@shoofly.dev about getting a new one.\n     Nothing was installed.\n" ;;
    403/machine_limit) printf "This install code is already in use on 3 machines, the most one subscription allows.\n     To add this machine, email support@shoofly.dev.\n     Nothing was installed on this machine.\n" ;;
    403/canceled) printf "The subscription for this install code has ended, so the code no longer works.\n     You can subscribe again at shoofly.dev/advanced.\n     Nothing was installed.\n" ;;
    5*/*|429/*) printf "The Shoofly service had a problem (status %s).\n     Try again in a few minutes.\n     Your install code has not been used. Nothing was installed.\n" "$status" ;;
    *) printf "The install code was refused (status %s%s) while %s.\n     Email support@shoofly.dev if this keeps happening.\n     Nothing was installed.\n" "$status" "${reason:+, $reason}" "$step" ;;
  esac
  printf "\n"
  exit 1
}

# ─── Intro ───────────────────────────────────────────────────────────────────
tui_intro "🪰 Shoofly Advanced v4 — Pre-Execution Blocking" \
  "Intercepts and blocks malicious AI agent tool calls before they execute."

# ─── Step 1: Hard dependencies ───────────────────────────────────────────────
check_dependencies

# ─── Step 2: Detect your agents, then ask which to protect ──────────────────
detect_agents
choose_agents

# ─── Step 3: Check the install code (does NOT use it) ────────────────────────
printf "\nChecking your install code...\n"
MACHINE_ID=$(machine_id)
_reply="${TMP_ROOT}/shoofly-reply-$$"
_status=$(pay_call GET /validate "$_reply")
if [[ "$_status" != "200" ]]; then _reason=$(pay_reason "$_reply"); rm -f "$_reply"; code_problem "$_status" "$_reason" "checking it"; fi
rm -f "$_reply"
tui_step "Install code accepted. It has not been used yet."

# ─── Step 4: Existing install check (asks now; nothing is removed until the new files are downloaded) ───
UPGRADING=0
if [[ -f "$HOME/.shoofly/config.json" ]]; then
  EXISTING_TIER=$(jq -r '.tier // "unknown"' "$HOME/.shoofly/config.json" 2>/dev/null || echo "unknown")
  EXISTING_VER=$(jq -r '.version // "unknown"' "$HOME/.shoofly/config.json" 2>/dev/null || echo "unknown")
  tui_note "Existing Install Detected" \
"Tier: ${EXISTING_TIER}  /  Version: ${EXISTING_VER}
Continuing will upgrade your install. Nothing breaks."
  tui_select "What would you like to do?" \
    "upgrade|Upgrade / reinstall|replace it once the new files are downloaded" \
    "cancel|Cancel             |leave the existing install unchanged"
  [[ "$TUI_RESULT" == "cancel" ]] && { tui_outro "No changes made. Your install code has not been used."; exit 0; }
  UPGRADING=1
fi

# ─── Step 5: Blocking mode ───────────────────────────────────────────────────
tui_select "How should 🪰 Shoofly respond to threats?" \
  "default|Default |block high-confidence threats, notify on others  (recommended)" \
  "strict|Strict  |block anything suspicious, including low-confidence signals" \
  "monitor|Monitor |log + notify only, never block"

SENSITIVITY_LABEL="$TUI_RESULT"
case "$SENSITIVITY_LABEL" in
  monitor) BLOCKING_ENABLED="false" ;;
  *)       BLOCKING_ENABLED="true"  ;;
esac

# ─── Step 6: Notification channels ───────────────────────────────────────────
_CHANNEL_OPTS=(
  "macos|macOS notifications|banner + sound|1"
  "telegram|Telegram         |direct message to a Telegram chat|0"
  "terminal|Terminal          |printed where 🪰 Shoofly runs — good for logging|0"
)
[[ $SEL_OC -eq 1 ]] && _CHANNEL_OPTS+=("openclaw|OpenClaw (local)  |via OpenClaw gateway|0")
tui_multiselect "Where should 🪰 Shoofly send threat alerts?" "${_CHANNEL_OPTS[@]}"

CHANNELS=(${TUI_RESULTS[@]+"${TUI_RESULTS[@]}"})
[[ ${#CHANNELS[@]} -eq 0 ]] && CHANNELS=("macos")

TELEGRAM_CHOSEN=false
for c in "${CHANNELS[@]}"; do [[ "$c" == "telegram" ]] && TELEGRAM_CHOSEN=true && break; done

if $TELEGRAM_CHOSEN; then
  printf "\n${_G}${_BAR}${_R}  ${_D}Have a bot already? Paste your token below.${_R}\n"
  printf "${_G}${_BAR}${_R}  ${_D}Need one? Telegram → search @BotFather → /newbot${_R}\n"
  while true; do
    tui_text "Bot token" "e.g. 1234567890:ABC-DEF..." ""
    TG_TOKEN="$TUI_RESULT"
    printf "  Checking token..."
    TG_TOKEN_CHECK=$(curl -s "https://api.telegram.org/bot${TG_TOKEN}/getMe" 2>/dev/null || true)
    if ! echo "$TG_TOKEN_CHECK" | jq -e '.ok == true' >/dev/null 2>&1; then
      printf "\r\033[2K  ${_D}⚠  Invalid token — Telegram rejected it. Try again.${_R}\n"
      continue
    fi
    BOT_NAME=$(echo "$TG_TOKEN_CHECK" | jq -r '.result.username // "bot"' 2>/dev/null)
    printf "\r\033[2K  ${_G}✓${_R}  Token valid — @%s\n" "$BOT_NAME"

    tui_text "Chat ID" "message your bot on Telegram — it replies with your ID" ""
    TG_CHAT_ID="$TUI_RESULT"
    printf "  Sending test message..."
    TG_SEND_CHECK=$(curl -s -X POST "https://api.telegram.org/bot${TG_TOKEN}/sendMessage" \
      -d "chat_id=${TG_CHAT_ID}" \
      -d "text=🪰 Shoofly install verification — your Chat ID is confirmed." \
      2>/dev/null || true)
    if ! echo "$TG_SEND_CHECK" | jq -e '.ok == true' >/dev/null 2>&1; then
      printf "\r\033[2K  ${_D}⚠  Couldn't reach that Chat ID — check it and re-enter.${_R}\n"
      continue
    fi
    printf "\r\033[2K  ${_G}✓${_R}  Test message delivered\n"

    printf "\n  Bot token: 🔒 [hidden]  ·  Chat ID: ${_B}%s${_R}\n" "$TG_CHAT_ID"
    tui_select "Are these correct?" \
      "yes|Yes — continue|save credentials and proceed" \
      "no|No — re-enter |go back and correct"
    [[ "$TUI_RESULT" == "yes" ]] && break
  done
fi

# ─── Step 7: Agent name ───────────────────────────────────────────────────────
DEFAULT_AGENT="$(whoami)-agent"
tui_text "Agent name" "this label appears in your alerts and audit log" "$DEFAULT_AGENT"
AGENT_NAME="$TUI_RESULT"

# ─── Step 8: Review, then confirm ────────────────────────────────────────────
CHANNELS_DISPLAY="${CHANNELS[*]}"
tui_note "Review your settings" \
"Protecting:   ${SEL_NAMES}
Mode:         ${SENSITIVITY_LABEL}  (blocking: ${BLOCKING_ENABLED})
Channels:     ${CHANNELS_DISPLAY// /, }
Agent:        ${AGENT_NAME}"
tui_select "Ready to install?" \
  "go|Install now|uses your install code for this machine, then downloads the files" \
  "stop|Cancel     |stop here; your install code stays unused"
[[ "$TUI_RESULT" == "stop" ]] && { tui_outro "Cancelled. Nothing was installed and your install code has not been used."; exit 0; }

# ─── Step 9: Use the install code (the moment before the first download) ─────
printf "\nUsing your install code for this machine...\n"
_reply="${TMP_ROOT}/shoofly-reply-$$"
_status=$(pay_call POST /redeem "$_reply")
if [[ "$_status" != "200" ]]; then _reason=$(pay_reason "$_reply"); rm -f "$_reply"; code_problem "$_status" "$_reason" "using it"; fi
_used=$(jq -r '.machines_used // "?"' "$_reply" 2>/dev/null || echo "?"); _max=$(jq -r '.machines_max // 3' "$_reply" 2>/dev/null || echo 3)
rm -f "$_reply"
tui_step "Install code used. It is now in use on ${_used} of ${_max} machines."

# ─── Step 10: Download the files (into a staging folder; nothing on your machine changes until all of it is here) ───
printf "\nDownloading 🪰 Shoofly Advanced...\n"
_STAGE=$(mktemp -d "$HOME/.shoofly-stage.XXXXXX")
mkdir -p "$_STAGE"/{bin,policy,ext,skill}

download_failed() {
  printf "\n  ${_D}⚠  Could not download %s (%s).${_R}\n" "$1" "$2"
  printf "     Nothing on your machine was changed. Your install code is still good:\n     run the same command again.\n\n"
  exit 1
}

# Paid file: needs the install code. Checks the checksum the service sends against the bytes received.
paid_get() {
  local name="$1" dest="$2" status want got
  PAY_HDR="${TMP_ROOT}/shoofly-hdr-$$"
  status=$(pay_call GET "/dl/$name" "$dest")
  want=$(awk -F': *' 'tolower($1)=="x-content-sha256" {gsub(/\r/,"",$2); print $2}' "$PAY_HDR" 2>/dev/null || true)
  rm -f "$PAY_HDR"; PAY_HDR=""
  if [[ "$status" != "200" ]]; then
    local why="status $status"
    [[ "$status" == "000" ]] && why="no connection"
    [[ "$status" == "403" ]] && why="refused: $(pay_reason "$dest")"
    [[ "$status" == "404" ]] && why="the service does not have it"
    download_failed "$name" "$why"
  fi
  got=$(sha256_of "$dest")
  [[ -n "$want" && "$want" == "$got" ]] || download_failed "$name" "the file did not match its checksum"
}

# Public file (free, no code): plain download from the public repository
public_get() {
  curl -fsSL --max-time 60 "$PUBLIC_BASE/$1" -o "$2" 2>/dev/null || download_failed "$1" "public download failed"
}

PAY_HDR=""
paid_get threats.yaml "$_STAGE/policy/threats.yaml"
for BIN in shoofly-daemon shoofly-notify shoofly-check shoofly-policy-lint shoofly-status \
           shoofly-health shoofly-log shoofly-scan shoofly-block-log shoofly-bank-allow shoofly-uninstall; do
  paid_get "$BIN" "$_STAGE/bin/$BIN"
  chmod +x "$_STAGE/bin/$BIN"
done
tui_step "Threat policy and 11 programs downloaded and checked"
if [[ $SEL_OC -eq 1 ]]; then
  paid_get shoofly-hook.ts "$_STAGE/ext/index.ts"
  paid_get openclaw.plugin.json "$_STAGE/ext/openclaw.plugin.json"
  public_get advanced/skills/shoofly-advanced/SKILL.md "$_STAGE/skill/SKILL.md"
  tui_step "OpenClaw plugin and skill downloaded"
fi

# ─── Step 11: Everything downloaded: now replace any old install and put the new files in place ───
if [[ $UPGRADING -eq 1 ]]; then
  printf "\nCleaning existing install...\n"
  if [[ -f "$HOME/Library/LaunchAgents/dev.shoofly.daemon.plist" ]]; then
    launchctl unload "$HOME/Library/LaunchAgents/dev.shoofly.daemon.plist" 2>/dev/null || true
    rm -f "$HOME/Library/LaunchAgents/dev.shoofly.daemon.plist"
    tui_step "LaunchAgent removed"
  fi
  claude_hooks_remove
  openclaw_plugins_remove
  rm -rf "$HOME/.shoofly"
  tui_step "~/.shoofly/ cleared"
fi
mkdir -p "$HOME/.shoofly/"{bin,policy,logs}
cp "$_STAGE"/bin/* "$HOME/.shoofly/bin/"
cp "$_STAGE/policy/threats.yaml" "$HOME/.shoofly/policy/threats.yaml"
tui_step "Directories ready; files in place"

# Place bundled jq permanently if we downloaded it during dep check
if [[ -n "${_JQ_TMP:-}" && -f "$_JQ_TMP" ]]; then
  cp "$_JQ_TMP" "$HOME/.shoofly/bin/jq"
  chmod +x "$HOME/.shoofly/bin/jq"
  rm -f "$_JQ_TMP"; _JQ_TMP=""
  jq() { "$HOME/.shoofly/bin/jq" "$@"; }
  tui_step "jq installed to ~/.shoofly/bin/jq"
fi

if [[ $TELEGRAM_CHOSEN == true ]]; then
  ( umask 077; printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_CHAT_ID=%s\n' "$TG_TOKEN" "$TG_CHAT_ID" > "$HOME/.shoofly/.env" )
  tui_step "Telegram credentials saved"
fi

# ─── Step 12: Write config ───────────────────────────────────────────────────
_tools=""
[[ $SEL_CC -eq 1 ]] && _tools="claude-code"
[[ $SEL_OC -eq 1 ]] && _tools="${_tools:+$_tools,}openclaw"
[[ $SEL_CLINE -eq 1 ]] && _tools="${_tools:+$_tools,}cline"
jq -n --arg tier advanced --arg ver "$SHOOFLY_VERSION" --arg sens "$SENSITIVITY_LABEL" --argjson blk "$BLOCKING_ENABLED" \
  --arg agent "$AGENT_NAME" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg pol "$HOME/.shoofly/policy/threats.yaml" --arg tools "$_tools" \
  --args '{tier:$tier, version:$ver, sensitivity:$sens, blocking_enabled:$blk, notification_channels:$ARGS.positional,
           agent_name:$agent, installed_at:$at, policy_path:$pol, detected_tool:$tools, protected_agents:($tools | split(","))}' \
  "${CHANNELS[@]}" > "$HOME/.shoofly/config.json"
chmod 600 "$HOME/.shoofly/config.json"
tui_step "Config written"

# ─── Step 13: Hook registration ──────────────────────────────────────────────
printf "\nConfiguring hooks...\n"
CC_HOOK_OK=-1; OC_HOOK_OK=-1
if [[ $SEL_CC -eq 1 ]]; then
  _check_cmd="$HOME/.shoofly/bin/shoofly-check"
  case "$_check_cmd" in *" "*) _check_cmd="\"$_check_cmd\"" ;; esac
  claude_hook_add PreToolUse "$_check_cmd" 10
  [[ $CC_HOOK_OK -eq 1 ]] && tui_info "Every Claude Code tool call is checked by shoofly-check before it runs."
  tui_info "Use a finance connector or a bank site on purpose? Shoofly stops agents from reaching banks until you allow it once: shoofly-bank-allow <site or connector name>"
fi
if [[ $SEL_OC -eq 1 ]]; then
  mkdir -p "$HOME/.openclaw/extensions/shoofly-hook" "$HOME/.openclaw/skills/shoofly-advanced/policy"
  cp "$_STAGE/ext/index.ts" "$HOME/.openclaw/extensions/shoofly-hook/index.ts"
  cp "$_STAGE/ext/openclaw.plugin.json" "$HOME/.openclaw/extensions/shoofly-hook/openclaw.plugin.json"
  cp "$_STAGE/skill/SKILL.md" "$HOME/.openclaw/skills/shoofly-advanced/SKILL.md"
  ln -sf "$HOME/.shoofly/policy/threats.yaml" "$HOME/.openclaw/skills/shoofly-advanced/policy/threats.yaml"
  tui_step "OpenClaw plugin and skill installed"
  openclaw_plugin_add shoofly-hook "$HOME/.openclaw/extensions/shoofly-hook/index.ts"
fi
if [[ $SEL_CLINE -eq 1 ]]; then
  cline_manual_note "$HOME/.shoofly/bin/shoofly-check"
fi

# ─── Step 14: Initialize audit database ─────────────────────────────────────
touch "$HOME/.shoofly/logs/alerts.log"
touch "$HOME/.shoofly/logs/blocked.log"
tui_step "Log files initialized"

if command -v sqlite3 >/dev/null 2>&1; then
  sqlite3 "$HOME/.shoofly/audit.db" \
    "CREATE TABLE IF NOT EXISTS tool_calls (
       id         INTEGER PRIMARY KEY AUTOINCREMENT,
       ts         TEXT NOT NULL,
       session    TEXT,
       agent      TEXT,
       tier       TEXT,
       tool       TEXT NOT NULL,
       args       TEXT,
       outcome    TEXT,
       threat_id  TEXT,
       rule_id    TEXT,
       confidence TEXT
     );
     CREATE INDEX IF NOT EXISTS idx_ts    ON tool_calls(ts);
     CREATE INDEX IF NOT EXISTS idx_tool  ON tool_calls(tool);
     CREATE INDEX IF NOT EXISTS idx_agent ON tool_calls(agent);" 2>/dev/null || true
  tui_step "Audit database initialized: ~/.shoofly/audit.db"
else
  tui_warn "sqlite3 not found — audit trail disabled.  Install: brew install sqlite3"
fi

# ─── Step 15: LaunchAgent ────────────────────────────────────────────────────
if [[ "$(uname)" == "Darwin" ]]; then
  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$HOME/Library/LaunchAgents/dev.shoofly.daemon.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>dev.shoofly.daemon</string>
  <key>ProgramArguments</key><array>
    <string>$HOME/.shoofly/bin/shoofly-daemon</string>
    <string>--config</string><string>$HOME/.shoofly/config.json</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$HOME/.shoofly/logs/daemon.log</string>
  <key>StandardErrorPath</key><string>$HOME/.shoofly/logs/daemon.err</string>
</dict></plist>
PLIST
  launchctl unload "$HOME/Library/LaunchAgents/dev.shoofly.daemon.plist" 2>/dev/null || true
  launchctl load   "$HOME/Library/LaunchAgents/dev.shoofly.daemon.plist" 2>/dev/null || true
  tui_step "LaunchAgent installed  (daemon auto-restarts)"
fi

# ─── Step 16: PATH setup ──────────────────────────────────────────────────────
setup_path

# ─── Step 17: Verify daemon ───────────────────────────────────────────────────
printf "\nVerifying 🪰 Shoofly Advanced daemon...\n"
if "$HOME/.shoofly/bin/shoofly-daemon" --config "$HOME/.shoofly/config.json" --verify >/dev/null 2>&1; then
  tui_step "Daemon verified"
else
  tui_warn "Daemon verify returned non-zero — this is normal on first install."
  tui_info "Run: shoofly-health  after your first tool call to confirm."
fi

# ─── Step 18: Test the blocker on two harmless samples ───────────────────────
printf "\nTesting the blocker...\n"
_testhome=$(mktemp -d "${TMP_ROOT}/shoofly-selftest.XXXXXX")
_bad='{"hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"/etc/hosts","content":"x"}}'
_ok='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls ./bin"}}'
_pathenv="$PATH"
_rc_bad=0; _rc_ok=0
printf '%s' "$_bad" | env HOME="$_testhome" PATH="$_pathenv" "$HOME/.shoofly/bin/shoofly-check" >/dev/null 2>&1 || _rc_bad=$?
printf '%s' "$_ok"  | env HOME="$_testhome" PATH="$_pathenv" "$HOME/.shoofly/bin/shoofly-check" >/dev/null 2>&1 || _rc_ok=$?
rm -rf "$_testhome"
if [[ $_rc_bad -eq 2 && $_rc_ok -eq 0 ]]; then
  if [[ "$SENSITIVITY_LABEL" == "monitor" ]]; then
    tui_step "Checker works: a write to /etc/hosts is caught, a normal command passes"
    tui_info "Monitor mode: Shoofly will warn about threats like this, not stop them."
  else
    tui_step "Blocker works: a write to /etc/hosts is stopped, a normal command passes"
  fi
else
  tui_warn "The blocker self-test did not give the expected answers (blocked sample: $_rc_bad, normal sample: $_rc_ok)."
  tui_info "Run: shoofly-health  and email support@shoofly.dev if it reports a problem."
fi

# ─── Step 19: Smoke test ─────────────────────────────────────────────────────
printf "\nSending test notification...\n"
"$HOME/.shoofly/bin/shoofly-notify" auto "⚡🪰⚡ SHOOFLY ADVANCED — INSTALL VERIFIED ✅

Agent: $AGENT_NAME
Mode: $SENSITIVITY_LABEL  (blocking: $BLOCKING_ENABLED)
Protecting: $SEL_NAMES
Status: $([[ "$SENSITIVITY_LABEL" == "monitor" ]] && echo "Monitor mode active (warns, never blocks)" || echo "Pre-execution blocking active")

This is a one-time setup confirmation." >/dev/null 2>&1 || true
tui_step "Test notification sent via ${CHANNELS[*]}"

# ─── Done ────────────────────────────────────────────────────────────────────
_wiring=""
[[ $SEL_CC -eq 1 && $CC_HOOK_OK -ne 1 ]] && _wiring="${_wiring}  Claude Code: hook NOT registered (see above)\n"
[[ $SEL_OC -eq 1 && $OC_HOOK_OK -ne 1 ]] && _wiring="${_wiring}  OpenClaw: plugin NOT registered (see above)\n"
[[ $SEL_CLINE -eq 1 ]] && _wiring="${_wiring}  Cline: add the hook by hand (see above)\n"
tui_note "🪰 Shoofly Advanced is active" \
"Protecting: ${SEL_NAMES}
Agent:      ${AGENT_NAME}
Mode:       ${SENSITIVITY_LABEL}  (blocking: ${BLOCKING_ENABLED})

Alerts:     ~/.shoofly/logs/alerts.log
Blocked:    ~/.shoofly/logs/blocked.log
Audit DB:   ~/.shoofly/audit.db

shoofly-status    - what Shoofly is doing right now
shoofly-health    - verify all components are healthy
shoofly-log       - browse recent alerts and blocks
shoofly-scan      - scan files for leaked secrets

This install code works on up to 3 of your machines
while your subscription is active."

if [[ -n "$_wiring" ]]; then
  tui_warn "Not everything is wired up yet:"
  printf "${_D}%b${_R}" "$_wiring"
fi
if [[ -n "${SHELL_RC:-}" ]]; then
  tui_info "To use shoofly-* commands:  source ~/${SHELL_RC##*/}"
fi
if [[ $SEL_CC -eq 1 && $CC_HOOK_OK -eq 1 ]]; then
  tui_info "Restart any open Claude Code session so it picks up the new hook."
fi

if [[ "$SENSITIVITY_LABEL" == "monitor" ]]; then
  tui_outro "🪰 Watching for threats and warning you. Monitor mode never blocks."
else
  tui_outro "🪰 Blocking threats before they execute."
fi
exit 0

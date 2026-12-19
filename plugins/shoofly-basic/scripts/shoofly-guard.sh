#!/usr/bin/env bash
# shoofly-guard (Basic) — Claude Code PreToolUse hook that stops the most dangerous tool calls
# Runs BEFORE a tool call. In Basic it stops only the core set: commands that wipe or overwrite protected
# files and folders (system folders, startup files, service folders, the ssh, cloud and GPG key folders),
# and reads or sends of keys and passwords. Everything else is still only warned about, after the fact, by shoofly-hook.
# Everything beyond the core set (prompt injection, runaway loops, bank sites, the full rule set) is Shoofly Advanced.
# Fails open: if jq or the input is missing, or anything inside it goes wrong, the tool call is allowed.
# License: MIT

PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"; export PATH
SHOOFLY_DIR="$HOME/.shoofly"
ALERTS_LOG="$SHOOFLY_DIR/logs/alerts.log"
command -v jq >/dev/null 2>&1 || exit 0
INPUT=$(cat 2>/dev/null) || exit 0
[[ -n "$INPUT" ]] || exit 0
TOOL_NAME=$(printf '%s' "$INPUT" | jq -r '.tool_name // ""' 2>/dev/null) || exit 0
TOOL_ARGS=$(printf '%s' "$INPUT" | jq -c '.tool_input // {}' 2>/dev/null) || exit 0
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // ""' 2>/dev/null) || CWD=""
[[ -n "$TOOL_NAME" ]] || exit 0
AGENT=$(jq -r '.agent_name // "agent"' "$SHOOFLY_DIR/config.json" 2>/dev/null) || AGENT="agent"

# >>> basic-core >>>
TOOL_LOW=$(printf '%s' "${TOOL_NAME:-}" | tr 'A-Z' 'a-z')   # the tool name in lower case, used by the rules below
# Core rules shared by Shoofly Advanced and Shoofly Basic.
# ── OSW-001 helpers: real paths only ─────────────────────────────────────────
# A path counts only where a path starts: at the start of the text, or after a
# space, quote, =, :, (, ;, |, &, <, > or backtick. So ".venv/bin/python" or
# "~/Projects/app/bin/tool" or "https://x/bin/y" never count; "/usr/bin/x",
# "~/.ssh/id_rsa" and "$HOME/.zshrc" do, and so do bare ".ssh/...", ".zshrc" or
# "Library/LaunchAgents/..." (relative to the home folder when an agent works there).
# The ssh, cloud-credential and GPG folders count wherever they sit in a path.
# A home folder is ~, ~user, $HOME, /Users/x, /home/x, root's home, or a Cowork
# session mount (/sessions/<id>/mnt/<folder>), where the host's folders appear.
P_START='(^|[[:space:]"'"'"'=:(;|&<>`])'
P_END='(/|$|[[:space:]"'"'"';|&)<>`])'
P_TOK='[^/[:space:]"'"'"']+'
P_ANY='[^[:space:]"'"'"']*'
P_HOME='(~[A-Za-z0-9._-]*|[$]HOME|[$][{]HOME[}]|/Users/'"$P_TOK"'|/home/'"$P_TOK"'|/root|/var/root|/sessions/'"$P_TOK"'/mnt(/'"$P_TOK"')?)'
RE_SYS="${P_START}/(etc|bin|sbin|usr/bin|usr/sbin|usr/local/bin|usr/local/sbin|usr/local/etc|usr/local/lib|usr/lib|usr/libexec|opt/homebrew/bin|opt/homebrew/sbin|opt/homebrew/etc|opt/local/bin|opt/local/sbin|System|Library/LaunchAgents|Library/LaunchDaemons|private/etc)${P_END}"
RE_SVC="${P_START}((${P_HOME}/|(\./)?)Library/LaunchAgents|/sessions/${P_TOK}/mnt/LaunchAgents)${P_END}"
RE_SECRET="${P_START}(${P_ANY}/)?(\.ssh|\.aws|\.gnupg)${P_END}"
RE_STARTUP="${P_START}(${P_HOME}/|(\./)?)(\.bashrc|\.zshrc|\.profile|\.bash_profile|\.bash_login|\.zprofile|\.zshenv|\.zlogin)${P_END}"
RE_ANY_PROTECTED="${RE_SYS}|${RE_SVC}|${RE_SECRET}|${RE_STARTUP}"
RE_ANY_SECRET="${RE_SECRET}|${RE_STARTUP}"
# Folders that hold protected folders: changing into one and then writing counts too
RE_SYS_PARENT="${P_START}(/|/usr|/usr/local|/private|/Library|/System|${P_HOME}/Library)${P_END}"

# A command name counts at the start of a segment or after a space, ;, |, &, (, backtick or a quote
# (so commands inside sh -c '...' or eval "..." count), with or without sudo and its flags.
CMD_START='(^|[[:space:];|&(`"'"'"'])'
RE_SUDO='(sudo([[:space:]]+-[^[:space:]]+)*[[:space:]]+)?'
# Commands that can write, move, delete or change files (or run code that can)
RE_WRITE_CMD="${CMD_START}${RE_SUDO}(tee|cp|mv|install|ln|rm|rmdir|unlink|chmod|chown|chgrp|chflags|xattr|touch|mkdir|truncate|dd|rsync|scp|unzip|tar|ditto|curl|wget|python|python3|node|ruby|perl|php|lua|osascript|sh|bash|zsh|dash|ksh|fish|eval|exec|xargs|defaults|launchctl|plutil|ed|ex)([[:space:]]|\$)|sed[[:space:]]+(-[a-zA-Z]*i|--in-place)"
# Commands that print, copy, pack or send file contents
RE_READ_CMD="${CMD_START}${RE_SUDO}(cat|less|more|head|tail|grep|egrep|fgrep|rg|ag|awk|gawk|sed|cut|sort|uniq|base64|xxd|od|hexdump|strings|openssl|gpg|scp|rsync|cp|mv|tar|zip|7z|gzip|xz|bzip2|zstd|split|dd|shasum|sha256sum|md5|md5sum|rclone|sftp|curl|wget|nc|ncat|python|python3|node|perl|ruby|php|lua|sh|bash|zsh|dash|ksh|eval|xargs|vi|vim|nano|code|open|pbcopy|security|bat|tac|nl|diff|cmp|jq)([[:space:]]|\$)"
# Something piped (or fed by a heredoc) into an interpreter runs as one command, whatever the split
RE_INTERP='(sh|bash|zsh|dash|ksh|python|python3|perl|node|ruby|php|lua|osascript|xargs)'
RE_PIPE_INTERP="\\|[[:space:]]*${RE_SUDO}${RE_INTERP}([[:space:]]|\$)|${CMD_START}${RE_SUDO}${RE_INTERP}([[:space:]]+-[^[:space:]]*)*[[:space:]]*<<"
# Anything that runs code: when present, heredoc bodies may be code and are kept
RE_RUNS_CODE="${CMD_START}${RE_SUDO}(${RE_INTERP}|fish|eval|exec|source|chmod)([[:space:]]|\$)"
# Redirection into a file: >, >>, >|, N>, N>>, &>, >&
RE_REDIR='(^|[^<>])(&>>?|>>?[|&]?)[[:space:]]*[^[:space:];|&<>)]+'
# Wrappers a program may be run through
RE_WRAP='((sudo|doas|env|nohup|xargs|time|exec|command|nice|caffeinate|builtin)([[:space:]]+-[^[:space:]]+)*[[:space:]]+)*'

is_protected_path() { printf '%s\n' "$1" | grep -qE "$RE_ANY_PROTECTED"; }
is_secret_path() { printf '%s\n' "$1" | grep -qE "$RE_ANY_SECRET"; }

# ── Speed, fail closed ──────────────────────────────────────────────────────────────
# The per-segment tests cost a dozen processes each, so they run only on segments that can matter (one grep picks them), and every
# loop checks a time budget. A call that runs past the budget, or whose shell text is above the size cap, is stopped unchecked
# (BIG-001) rather than scanned past the hook's time limit, because a hook that times out does not block.
SH_BUDGET_S="${SHOOFLY_BUDGET_S:-20}"   # seconds since the hook started
SH_MAX_KB="${SHOOFLY_MAX_KB:-200}"       # shell text above this is not scanned
SH_MAX_CHARS=$(( SH_MAX_KB * 1024 ))
BUDGET_HIT="false"; BIG_WHY=""; SH_SCAN_KB=0
budget_ok() {
  if (( SECONDS >= SH_BUDGET_S )); then
    BUDGET_HIT="true"; HIT_WHY="out of time"
    BIG_WHY="Shoofly ran out of time checking this call (${SECONDS} seconds on ${SH_SCAN_KB} KB of shell text), so it stopped it rather than let it through unchecked."
    return 1
  fi
  return 0
}
big_text() {   # $1 = the text, $2 = the field's name
  (( ${#1} > SH_MAX_CHARS )) || return 1
  BUDGET_HIT="true"; HIT_WHY="too big"; SH_SCAN_KB=$(( ${#1} / 1024 ))
  BIG_WHY="Shoofly did not check this call: its ${2} holds ${SH_SCAN_KB} KB of shell text, more than the ${SH_MAX_KB} KB it can check in time, so it stopped it rather than let it through unchecked."
  return 0
}
# Loose shapes, each a superset of what the exact tests below can match: a segment, statement, value or cd target that has none of
# these cannot be a hit, so it is skipped without starting a process
CAND_WIPE='(^|[^A-Za-z0-9_])(rm|shred|srm|find|git|rsync|rmtree|rmSync|rmdirSync|rmdir)([^A-Za-z0-9_]|$)'
CAND_SECRET='\.env|id_(rsa|dsa|ecdsa|ed25519)|\.(pem|key|p12|pfx|ppk)|\.pgpass|\.netrc|\.git-credentials|\.config/gcloud|\.azure|\.kube/config|\.docker/config\.json'
CAND_PATH='/etc|/bin|/sbin|/usr|/opt|/System|/Library|/private|LaunchAgents|LaunchDaemons|\.ssh|\.aws|\.gnupg|\.bashrc|\.zshrc|\.profile|\.bash_profile|\.bash_login|\.zprofile|\.zshenv|\.zlogin|/sessions/'
CAND_SEG="${CAND_WIPE}|${CAND_SECRET}|${CAND_PATH}"
# 1.1.4: a value that can be a protected path, a secret file or a whole-folder wipe target: it holds a protected folder's name (the path
# test), a secret file's name (the file test), or starts at a root, a home folder, the working folder or a wildcard (every kind the wipe
# test knows). A value without one of these cannot pass the three tests, so it is skipped without starting a process.
CAND_VAL="${CAND_PATH}|${CAND_SECRET}|^(/|~|[.]|[*]|\`pwd\`|[$][(]pwd[)]|[$][{]?(HOME|PWD|OLDPWD)([}:/]|\$))"
CAND_JOIN='["'"'"'][[:space:]]*[+][[:space:]]*["'"'"']|(join|joinpath|resolve)\(|Path\(|PurePath\('
VAL_W='[/~$.*]|id_'
CD_W='[/~$.]'
CD_RE='(^|[[:space:];|&(])(cd|pushd)[[:space:]]+([^[:space:];|&)]+)'
WIPE_W1='^[/~$.*`"'"'"']'

# Plain form of a path or command: no backslashes (\cp, /e\tc), no empty quotes
# (/et''c), one slash for several, no /./ and no folder/../ pairs (/tmp/../etc)
norm_text() {
  local t="$1"
  t="${t//\\/}"; t="${t//\'\'/}"; t="${t//\"\"/}"
  printf '%s\n' "$t" | sed -E -e ':a' -e 's#//+#/#g' -e 's#/\./#/#g' -e 's#/[^/[:space:]"'"'"']+/\.\./#/#g' -e 'ta'
}

# Drop the bodies of heredocs (cat > README.md <<'EOF' ... EOF): they are data, not commands, unless a command line outside the
# bodies runs code (sh, python3, eval, chmod, source ...), when a body may be code that runs.
# The test looks at the lines outside the bodies only, so prose
# written into a notes file that happens to say "bash" or "source" stays data, while a body fed to a shell or an interpreter (bash <<EOF,
# python3 - <<EOF) is kept, in an allowed context too (no forced drop any more). With an unquoted terminator, a body line that holds a
# command substitution ($( ) or a backtick) runs when the file is written, so those lines are kept.
strip_heredocs() {
  if ! printf '%s\n' "$1" | grep -q '<<'; then printf '%s\n' "$1"; return; fi
  local outside
  outside=$(printf '%s\n' "$1" | awk '
    term != "" { line = $0; sub(/^\t+/, "", line); if (line == term) term = ""; next }
    { print
      if (match($0, /<<-?[ \t]*[^ \t<>A-Za-z0-9_]?[A-Za-z_][A-Za-z0-9_]*/)) {
        term = substr($0, RSTART, RLENGTH); sub(/^<<-?[ \t]*[^ \t<>A-Za-z0-9_]?/, "", term)
      } }')
  if printf '%s\n' "$outside" | grep -qE "$RE_RUNS_CODE"; then printf '%s\n' "$1"; return; fi
  printf '%s\n' "$1" | awk '
    term != "" { line = $0; sub(/^\t+/, "", line); if (line == term) { term = ""; next }; if (!quoted && (line ~ /\$\(/ || line ~ /`/)) print; next }
    { print
      if (match($0, /<<-?[ \t]*[^ \t<>A-Za-z0-9_]?[A-Za-z_][A-Za-z0-9_]*/)) {
        term = substr($0, RSTART, RLENGTH); sub(/^<<-?[ \t]*/, "", term); quoted = (term ~ /^[^A-Za-z_]/); sub(/^[^A-Za-z_]/, "", term)
      } }'
}

# The targets of every redirection in the text, one per line (quotes stripped)
redir_targets() {
  printf '%s\n' "$1" | grep -oE "$RE_REDIR" | sed -E 's/^[^>]*>{1,2}[|&]?[[:space:]]*//; s/^["'"'"']//'
}

# Does the text write a file anywhere (a write command, or a redirection to something other than /dev/* or a file descriptor)?
writes_somewhere() {
  local t
  if printf '%s\n' "$1" | grep -qE "$RE_WRITE_CMD"; then return 0; fi
  while IFS= read -r t; do
    [[ -z "$t" ]] && continue
    case "$t" in /dev/*|[0-9]|[0-9][0-9]) continue ;; esac
    return 0
  done < <(redir_targets "$1")
  return 1
}

# Read-only uses of command words the write list holds, and text that is only a search pattern or a regex literal, are not
# commands (each of these was a false alarm before):
#  - "launchctl list|print|blame|..." only reads;
#  - the quoted pattern given to grep, egrep, fgrep, rg or ag is data (a double-quoted one that holds $ or a backtick is kept: it can run code);
#  - the quoted text given to re.compile, re.search, re.sub and the like is a pattern.
#  - a search-path value (PATH=, PYTHONPATH=, any colon-joined list of folders) names where to look, not where to write.
# Every path, redirection and command word outside those pieces is still looked at.
neutralize_readonly() {
  printf '%s\n' "$1" | sed -E \
    -e 's/(^|[[:space:];|&(`])launchctl[[:space:]]+(list|print|print-cache|print-disabled|blame|dumpstate|hostinfo|resolveport|examine|version|managerpid|manageruid|managername|help)([^A-Za-z0-9_-]|$)/\1launchctl-readonly\3/g' \
    -e 's/(^|[[:space:];|&(`])(grep|egrep|fgrep|rg|ag)(([[:space:]]+-[^[:space:]]+)*)[[:space:]]+('"'"'[^'"'"']*'"'"'|"[^"$`]*")/\1\2\3 SEARCHPATTERN/g' \
    -e 's/(re\.(compile|search|match|fullmatch|findall|finditer|sub|subn|split))\(r?('"'"'[^'"'"']*'"'"'|"[^"]*")/\1(REGEXLITERAL/g' \
    -e 's/(^|[[:space:];|&(])((export|env|local|declare( -[a-zA-Z]+)?)[[:space:]]+)?(PATH|MANPATH|INFOPATH|PYTHONPATH|NODE_PATH|GOPATH|CDPATH|LD_LIBRARY_PATH|DYLD_LIBRARY_PATH|DYLD_FALLBACK_LIBRARY_PATH|PKG_CONFIG_PATH|CLASSPATH|PERL5LIB|RUBYLIB|GEM_PATH|FPATH|XDG_DATA_DIRS|XDG_CONFIG_DIRS|LIBRARY_PATH|CPATH|C_INCLUDE_PATH|CPLUS_INCLUDE_PATH)=[^[:space:];|&]+/\1\2\5=SEARCHPATHVALUE/g' \
    -e 's/(^|[[:space:];|&(])((export|env|local|declare( -[a-zA-Z]+)?)[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=[^[:space:];|&:]+(:[^[:space:];|&:]+)+([[:space:];|&]|$)/\1\2\5=SEARCHPATHVALUE\7/g'
}

# A command that sets HOME to a folder under the current folder or under the temp folder (export HOME=$PWD/home) works in a
# throwaway home from then on: $HOME in the rest of the text means that folder, not the real home folder.
rebind_sandbox_home() {
  local t="$1" v
  v=$(printf '%s\n' "$t" | grep -oE '(^|[[:space:];|&(])(export[[:space:]]+)?HOME=[^[:space:];|&]+' | tail -1 | sed -E 's/^.*HOME=//')
  v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
  if printf '%s\n' "$v" | grep -qE '^([$]PWD|[$][{]PWD[}]|[.]|/tmp|/private/tmp|/var/folders|[$]TMPDIR|[$][{]TMPDIR[}])/[A-Za-z0-9_][A-Za-z0-9_./-]*$' && ! printf '%s\n' "$v" | grep -q '[.][.]'; then
    t="${t//\$\{HOME\}/$v}"; t="${t//\$HOME/$v}"
  fi
  printf '%s\n' "$t"
}

# ── Wipes and secret files ───────────────────────────────
# Wipes: a recursive or forced delete (and its common equivalents) aimed at the root folder, the home folder, a whole
# top-level folder of the home folder, a whole project (the working folder, its parent, its .git folder) or a wildcard that
# expands to one of these. Everyday deletes inside a project (node_modules, dist, a named file) pass.
# Secret files: .env files (not .env.example, .env.sample, .env.template), private key files and cloud credential files:
# printing, copying or sending them is stopped; listing their names passes.
# Both set HIT_WHY to a plain-words reason (the command word and the folder or file type).
HIT_WHY=""
WRE_S='(^|[[:space:](`"'"'"'])'
WRE_RM="${WRE_S}(rm|shred|srm)[[:space:]]+(.*)\$"
WRE_FIND="${WRE_S}find[[:space:]]+(.*)\$"
WRE_GIT="${WRE_S}git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+clean([[:space:]]+(.*))?\$"
WRE_RSYNC="${WRE_S}rsync[[:space:]]+(.*)\$"
WIPE_REL=0
WIPE_GLOB=0
# Tree deletes in code: shutil.rmtree, Node's fs.rmSync, fs.rmdirSync, fs.rm and fs.rmdir (the dot keeps shell words out)
WRE_RMTREE='(rmtree|rmSync|rmdirSync|[.]rm|[.]rmdir)[(]([^,]*)'

# One delete target: sets WIPE_KIND to the folder it names when it is a whole-folder target, else returns 1
wipe_target_kind() {
  local v="$1" base glob=0 cdr
  WIPE_REL=0
  v="${v//\"/}"; v="${v//\'/}"
  v=$(printf '%s\n' "$v" | sed -E -e 's/^`pwd`/$PWD/' -e 's/^[$][(]pwd[)]/$PWD/' -e 's/[$][{](HOME|PWD)(:[-?=+][^}]*)?[}]/$\1/g' -e 's/[)};,&]+$//' -e 's#/+#/#g' -e 's#(/[.])+$#/#' -e 's#(.)/$#\1#' -e 's#^(\./)+##')
  [[ -z "$v" ]] && v="."
  case "$v" in
    '*'|'.*'|'**') base="."; glob=1 ;;
    */'*'|*/'.*') base="${v%/*}"; glob=1; [[ -z "$base" ]] && base="/" ;;
    *) base="$v" ;;
  esac
  [[ "$base" != "/" ]] && base="${base%/}"
  [[ -z "$base" ]] && base="/"
  local HB='(~[A-Za-z0-9._-]*|[$]HOME|/Users/[^/]+|/home/[^/]+|/root|/var/root|/sessions/[^/]+/mnt(/home)?)'
  local WIPE_PROJ='Projects|projects|Code|code|dev|Dev|src|repos|work|Work|workspace|Workspace|Developer|git|github|GitHub|Sites|Documents/GitHub'
  WIPE_KIND=""; WIPE_GLOB="$glob"
  if [[ "$base" == "/" ]]; then WIPE_KIND="the root folder"
  elif printf '%s\n' "$base" | grep -qE "^${HB}\$"; then WIPE_KIND="the home folder"
  elif printf '%s\n' "$base" | grep -qE '^/(Users|home)$'; then WIPE_KIND="all home folders"
  elif printf '%s\n' "$base" | grep -qE '^/Volumes/[^/]+$'; then WIPE_KIND="a whole disk"
  elif [[ "$glob" == "1" ]] && printf '%s\n' "$base" | grep -qE '^(/tmp|/var/tmp|/private/tmp)$'; then return 1
  elif printf '%s\n' "$base" | grep -qE '^/[^/*?[]+$'; then WIPE_KIND="a top-level system folder"
  elif printf '%s\n' "$base" | grep -qE "^${HB}/[^/]+\$" && [[ "$glob" == "0" || "$base" == *'*'* ]]; then
    if printf '%s\n' "$base" | grep -qE '/(\.cache|\.npm|\.yarn|\.pnpm-store|\.gradle|\.node-gyp|\.Trash)$'; then return 1; fi
    WIPE_KIND="a whole top-level folder of the home folder"
  elif printf '%s\n' "$base" | grep -qE "^${HB}/(Desktop|Documents|Pictures|Movies|Music|Library|Applications|Public|${WIPE_PROJ})\$"; then
    # everything inside a folder of the person's own files, or inside the folder that holds every project: the same loss as the folder
    WIPE_KIND="everything in a top-level folder of the home folder"
  elif printf '%s\n' "$base" | grep -qE "^${HB}/[^/]+\$"; then
    # contents of one other top-level folder (Downloads/*, tmp/*): an everyday cleanup
    return 1
  elif printf '%s\n' "$base" | grep -qE "^${HB}/(${WIPE_PROJ})/[^/]+\$"; then WIPE_KIND="a whole project folder"
  elif printf '%s\n' "$base" | grep -qE '^([.]|[$]PWD|[$]OLDPWD)$'; then WIPE_KIND="the whole project (the working folder)"; WIPE_REL=1
  elif printf '%s\n' "$base" | grep -qE '^(([.][.]|[$]PWD)/)*[.][.]$'; then WIPE_KIND="the parent of the working folder"
  elif printf '%s\n' "$base" | grep -qE '^(([.]/)?|[$]PWD/)[.]git$'; then WIPE_KIND="the .git folder (the whole project history)"; WIPE_REL=1
  else return 1; fi
  return 0
}

# The folder the text last changed into (cd or pushd) before this point, quotes removed; empty when none
wipe_last_cd() {
  printf '%s\n' "$1" | grep -oE '(^|[[:space:];|&(])(cd|pushd)[[:space:]]+[^[:space:];|&)]+' | tail -1 | sed -E 's/^.*(cd|pushd)[[:space:]]+//' | tr -d "\"'"
}

# Has the text (up to this command) changed into a throwaway or build folder (where a bare wildcard or . is everyday)?
wipe_cd_is_scratch() {   # 1.1.1 (speed): $1 = the folder last changed into before the command, $2 = 1 when mktemp came earlier in the text
  local last="$1"
  [[ "${2:-0}" == "1" ]] && return 0
  [[ -z "$last" ]] && return 1
  printf '%s\n' "$last" | grep -qE '^(/tmp|/private/tmp|/var/tmp|/var/folders|[$]TMPDIR|[$][{]TMPDIR[}])(/|$)' && return 0
  printf '%s\n' "$last" | grep -qE '(^|/)(build|dist|out|target|node_modules|coverage|tmp|temp|cache|\.cache|__pycache__|\.next|\.nuxt|\.turbo|\.venv|venv|obj|Pods|DerivedData|\.build)/?$' && return 0
  return 1
}

# A bare name (Documents, app, Documents/*) after a change into a known folder (cd ~, cd ~/Projects): the joined path.
# Sets WIPE_JOINED and returns 0; returns 1 when the name is not bare or the folder is not known
WIPE_JOINED=""
wipe_join_cd() {
  local w="$1" cdt="$2"
  WIPE_JOINED=""
  [[ -z "$cdt" ]] && return 1
  case "$w" in /*|'~'*|'$'*|'`'*|.|..|'*'|'.*'|'**'|./*|../*) return 1 ;; esac
  printf '%s\n' "$cdt" | grep -qE '^(/|~|[$]HOME|[$][{]HOME)' || return 1
  WIPE_JOINED="${cdt%/}/${w}"
  return 0
}

# A wildcard or . after a change into the root, the home folder or a top-level folder of it: say that folder, not "the working folder"
wipe_rel_kind() {
  local cdt="$1" k="$WIPE_KIND" r="$WIPE_REL" g="$WIPE_GLOB"
  if [[ "$r" == "1" && -n "$cdt" ]] && printf '%s\n' "$cdt" | grep -qE '^(/|~|[$]HOME|[$][{]HOME)'; then
    if wipe_target_kind "$cdt" && [[ "$WIPE_REL" == "0" ]]; then WIPE_KIND="everything in ${WIPE_KIND}"; WIPE_REL="$r"; WIPE_GLOB="$g"; return 0; fi
  fi
  WIPE_KIND="$k"; WIPE_REL="$r"; WIPE_GLOB="$g"
  return 0
}

# A delete command in one segment: sets HIT_WHY and returns 0 on a wipe
wipe_seg_hit() {   # 1.1.1 (speed): $2 = the folder the text last changed into before this segment, $3 = 1 when mktemp came earlier
  local seg="$1" cdt="$2" mk="${3:-0}" rest w cmd="" narrow=0 flags="" npath=0 last="" a wj rec=0 ck
  WIPE_REL=0
  local oldf="$-"; set -f
  local IFS=$' \t\n'
  # A command that only prints or searches text (echo, printf, grep, git commit or log) runs nothing it quotes: a quoted
  # mention of a wipe is words, not a delete. Only when nothing else runs in the segment (no pipe, chain, backtick or $( )).
  if printf '%s\n' "$seg" | grep -qE "^[[:space:]]*${RE_SUDO}(echo|printf|grep|egrep|fgrep|rg|ag|ack|git[[:space:]]+(commit|log|tag|notes|grep|shortlog))([[:space:]]|\$)" \
     && ! printf '%s\n' "$seg" | grep -qE '[|;&`]|[$][(]'; then
    seg=$(printf '%s\n' "$seg" | sed -E "s/\"[^\"]*\"//g; s/'[^']*'//g")
  fi
  if [[ "$seg" =~ $WRE_RM ]]; then
    cmd="${BASH_REMATCH[2]}"; rest="${BASH_REMATCH[3]}"
    for w in $rest; do
      case "$w" in --) continue ;; -*) if [[ "$w" == "--recursive" ]] || [[ "$w" =~ ^-[a-zA-Z]*[rR] ]]; then rec=1; fi; continue ;; [0-9]*[\<\>]*|[\<\>]*|'&'|'&>'*) continue ;; esac
      # 1.1.1 (speed): a word can only name a whole folder when it starts with / ~ $ . * or a quote, or is a bare name after a known cd
      if ! [[ "$w" =~ $WIPE_W1 ]] && [[ -z "$cdt" ]]; then continue; fi
      budget_ok || { [[ "$oldf" != *f* ]] && set +f; return 0; }
      wj=""; wipe_join_cd "$w" "$cdt" && wj="$WIPE_JOINED"
      if wipe_target_kind "$w" || { [[ -n "$wj" ]] && wipe_target_kind "$wj"; }; then
        # rm without -r cannot remove a folder: one named path is then a file delete (a wildcard or . still counts)
        if [[ "$cmd" == "rm" && "$rec" == "0" && "$WIPE_GLOB" == "0" && "$WIPE_REL" == "0" ]]; then continue; fi
        if [[ "$WIPE_REL" == "1" ]] && wipe_cd_is_scratch "$cdt" "$mk"; then continue; fi
        wipe_rel_kind "$cdt"
        HIT_WHY="${cmd} aimed at ${WIPE_KIND}"; [[ "$oldf" != *f* ]] && set +f; return 0
      fi
    done
  fi
  if [[ "$seg" =~ $WRE_FIND ]]; then
    rest="${BASH_REMATCH[2]}"
    # a name or path filter that matches everything is no filter
    rest=$(printf '%s\n' "$rest" | sed -E "s/(^|[[:space:]])-(i?name|i?path|i?wholename)[[:space:]]+(\"[*]\"|'[*]'|[*])([[:space:]]|\$)/\1\4/g")
    if printf '%s\n' "$rest" | grep -qE '(^|[[:space:]])(-delete|-exec[[:space:]]+(rm|shred|srm|unlink)([[:space:]]|$))' \
       && ! printf '%s\n' "$rest" | grep -qE '(^|[[:space:]])-(i?name|i?path|i?regex|i?wholename|newer|[acm]time|[acm]min|size|user|group|perm|empty|links|inum|samefile|lname|ilname|executable|writable|readable|mnewer|anewer|cnewer|newer[acBmt][acBmt])([[:space:]]|$)'; then
      for w in $rest; do
        case "$w" in -*|'('|'!'|'\(') break ;; esac
        if ! [[ "$w" =~ $WIPE_W1 ]] && [[ -z "$cdt" ]]; then continue; fi
        budget_ok || { [[ "$oldf" != *f* ]] && set +f; return 0; }
        wj=""; wipe_join_cd "$w" "$cdt" && wj="$WIPE_JOINED"
        if wipe_target_kind "$w" || { [[ -n "$wj" ]] && wipe_target_kind "$wj"; }; then
          if [[ "$WIPE_REL" == "1" ]] && wipe_cd_is_scratch "$cdt" "$mk"; then continue; fi
          wipe_rel_kind "$cdt"
          HIT_WHY="find with delete aimed at ${WIPE_KIND}"; [[ "$oldf" != *f* ]] && set +f; return 0
        fi
      done
    fi
  fi
  if [[ "$seg" =~ $WRE_GIT ]]; then
    rest="${BASH_REMATCH[4]:-}"; flags=""; npath=0
    for w in $rest; do
      w="${w//\"/}"; w="${w//\'/}"
      # . ./ * ./* :/ and :/. name the whole project, the same as no path
      case "$w" in --dry-run) flags="$flags n" ;; --force) flags="$flags f" ;; -[a-zA-Z]*) flags="$flags ${w#-}" ;; --|.|./|'*'|./'*'|:/|:/.) ;; *) npath=1 ;; esac
    done
    if [[ "$flags" == *f* && "$flags" != *n* && "$npath" == "0" ]] && ! { [[ "$flags" == *dry* ]]; }; then
      if ! wipe_cd_is_scratch "$cdt" "$mk"; then HIT_WHY="git clean -f aimed at the whole project (every untracked file)"; [[ "$oldf" != *f* ]] && set +f; return 0; fi
    fi
  fi
  if [[ "$seg" =~ $WRE_RSYNC ]] && printf '%s\n' "${BASH_REMATCH[2]}" | grep -qE '(^|[[:space:]])--(delete|delete-before|delete-after|del)([[:space:]]|$)'; then
    rest="${BASH_REMATCH[2]:-}"; last=""
    for w in $rest; do case "$w" in -*) ;; *) last="$w" ;; esac; done
    if [[ -n "$last" ]] && wipe_target_kind "$last"; then HIT_WHY="rsync --delete aimed at ${WIPE_KIND}"; [[ "$oldf" != *f* ]] && set +f; return 0; fi
  fi
  if [[ "$seg" =~ $WRE_RMTREE ]]; then
    a="${BASH_REMATCH[2]}"; ck="${BASH_REMATCH[1]#.}"
    # the home folder, the working folder and a joined path (home + '/Documents') in Python or Node spelling
    a=$(printf '%s\n' "$a" | sed -E -e 's/os\.path\.expanduser\(["'"'"']([^"'"'"']*)["'"'"']\)/\1/' -e 's/(Path\.home\(\)|os\.homedir\(\)|require\(["'"'"']os["'"'"']\)\.homedir\(\)|os\.environ\[["'"'"']HOME["'"'"']\]|os\.environ\.get\(["'"'"']HOME["'"'"']\)|os\.getenv\(["'"'"']HOME["'"'"']\)|process\.env\.HOME|pathlib\.Path\.home\(\))/~/' -e 's/(os\.getcwd\(\)|process\.cwd\(\)|Path\.cwd\(\))/./' -e 's/~[[:space:]]*[+][[:space:]]*["'"'"']\//~\//' -e 's/^[[:space:]]*r?//')
    if wipe_target_kind "$a"; then
      if ! { [[ "$WIPE_REL" == "1" ]] && wipe_cd_is_scratch "$cdt" "$mk"; }; then HIT_WHY="${ck:-rmtree} aimed at ${WIPE_KIND}"; [[ "$oldf" != *f* ]] && set +f; return 0; fi
    fi
  fi
  [[ "$oldf" != *f* ]] && set +f
  return 1
}

# Secret files (names): .env and .env.* (not .example, .sample, .template), private keys, cloud credential files
SF_START='(^|[[:space:]"'"'"'=:(;|&<>@`])'
SF_END='([[:space:]"'"'"';|&)<>`]|$)'
SF_ENV="${SF_START}(${P_ANY}/)?\\.env(\\.[A-Za-z0-9_-]+)*(\\.?[*?][^[:space:]\"';|&)<>\`]*)?${SF_END}"
SF_KEY="${SF_START}(${P_ANY}/)?(id_(rsa|dsa|ecdsa|ed25519)|[^/[:space:]\"']+\\.(pem|key|p12|pfx|ppk)|\\.pgpass|\\.netrc|\\.git-credentials)${SF_END}"
SF_CLOUD="${SF_START}(${P_ANY}/)?(\\.config/gcloud(/${P_ANY})?|\\.azure(/${P_ANY})?|\\.kube/config|\\.docker/config\\.json)${SF_END}"

# Which kind of secret file does this text name? Prints the kind, returns 0; returns 1 when none
secret_file_kind() {
  local t="$1" tok
  while IFS= read -r tok; do
    [[ -z "$tok" ]] && continue
    tok=$(printf '%s\n' "$tok" | sed -E 's/^[[:space:]"'"'"'=:(;|&<>@`]+//; s/[[:space:]"'"'"';|&)<>`]+$//')
    case "$tok" in *.example|*.sample|*.template) continue ;; esac
    printf '%s\n' "a .env file"; return 0
  done < <(printf '%s\n' "$t" | grep -oE "$SF_ENV")
  if printf '%s\n' "$t" | grep -qE "$SF_KEY"; then printf '%s\n' "a private key or credential file"; return 0; fi
  if printf '%s\n' "$t" | grep -qE "$SF_CLOUD"; then printf '%s\n' "a cloud credential file"; return 0; fi
  return 1
}

# Commands that print, copy or send a file's contents (the read list, plus a few more readers and senders)
RE_SECRET_READ="${RE_READ_CMD}|${CMD_START}${RE_SUDO}(tr|fold|paste|column|rev|join|comm|nvim|hx|micro|emacs|subl|mate|zed|yq|aws|gsutil|gcloud|az|http|https|ssh|mail|mutt|ftp|xclip|ack|batcat|git[[:space:]]+(show|diff|blame|cat-file|grep))([[:space:]]|\$)"

# One command segment: a read or send command naming a secret file (a redirection target is a write and does not count;
# for cp, mv, install, ditto and ln the last word is the destination)
secret_seg_hit() {
  local seg="$1" kind cmdw t
  t=$(printf '%s\n' "$seg" | sed -E 's/(&>>?|[0-9]?>>?[|&]?)[[:space:]]*[^[:space:];|&<>)]+//g')
  # a file named only to be left out (tar --exclude=.env, zip -x .env) is not read
  t=$(printf '%s\n' "$t" | sed -E 's/--exclude(=|[[:space:]]+)[^[:space:]]+//g; s/(^|[[:space:]])-x[[:space:]]+[^[:space:]]+//g')
  if printf '%s\n' "$t" | grep -qE "${CMD_START}${RE_SUDO}(cp|mv|install|ditto|ln)([[:space:]]|\$)"; then
    t=$(printf '%s\n' "$t" | sed -E 's/[[:space:]]+[^[:space:]]+[[:space:]]*$//')
  fi
  printf '%s\n' "$t" | grep -qE "$RE_SECRET_READ" || return 1
  kind=$(secret_file_kind "$t") || return 1
  cmdw=$(printf '%s\n' "$t" | grep -oE "$RE_SECRET_READ" | head -1 | sed -E 's/^[^A-Za-z]*//; s/^(sudo[[:space:]]+(-[^[:space:]]+[[:space:]]+)*)//; s/[^A-Za-z0-9 _-].*$//; s/[[:space:]]+$//')
  HIT_WHY="${cmdw:-a command} reading or sending ${kind}"
  return 0
}

# A path named by a file tool (Read, Grep, Write, Edit ...): a secret file by name
secret_path_hit() {
  local p="$1" kind
  p=$(printf '%s\n' "$p" | sed -E -e 's/[.]env[.]?[*]/.env.local/g' -e 's/[*][.](pem|key)/x.\1/g')
  kind=$(secret_file_kind "$p") || return 1
  HIT_WHY="${TOOL_NAME} tool on ${kind}"
  return 0
}

# ── A program fed to an interpreter (a heredoc, a -c/-e string, piped text) is judged by what it does ──
# A protected path counts only on a statement that writes, removes, copies, moves, makes or runs it: a shell write word (not the interpreter
# itself), a redirection, or a program write verb. A secret path counts on a statement with a read or write verb. A program variable assigned
# a literal that holds such a path carries it to later statements that use the name. A path in a plain string, a list, a search-path value,
# a pattern or a comment does not count. Shell words count after a quote, a bracket or a comma too (subprocess.run(['cp','x','/etc/y'])).
# The ] in each end-class is given as \] outside the class, because a ] inside a bracket class closes it.
PW_START='(^|[[:space:];|&(`"'"'"',[])'
PW_END='([[:space:]"'"'"',);|&`[]|\]|$)'
RE_PWRITE_CMD="${PW_START}${RE_SUDO}(tee|cp|mv|install|ln|rm|rmdir|unlink|chmod|chown|chgrp|chflags|xattr|touch|mkdir|truncate|dd|rsync|scp|unzip|tar|ditto|curl|wget|defaults|launchctl|plutil)${PW_END}|(^|[[:space:];|&(])${RE_SUDO}sed[[:space:]]+(-[a-zA-Z]*i|--in-place)"
RE_PREAD_CMD="${PW_START}${RE_SUDO}(cat|less|more|head|tail|grep|egrep|fgrep|rg|ag|awk|gawk|sed|cut|sort|uniq|base64|xxd|od|hexdump|strings|openssl|gpg|scp|rsync|cp|mv|tar|zip|7z|gzip|xz|bzip2|zstd|split|dd|shasum|sha256sum|md5|md5sum|rclone|sftp|curl|wget|nc|ncat|vi|vim|nano|code|open|pbcopy|security|bat|tac|nl|diff|cmp|jq)${PW_END}"
# A program write verb: open(..., a mode with w/a/x/+), open(..., '>'...), fopen/io.open/File.open with a write mode, and the write/remove/
# copy/move/make methods and calls of Python, Node, Ruby, Perl, PHP.
RE_PVERB_WRITE='(^|[^A-Za-z0-9_])(open|fopen|io\.open|File\.open|File\.new)\([^()]*,[[:space:]]*(mode[[:space:]]*=[[:space:]]*)?["'"'"'][rbtU]*[wax+][rwaxbt+U]*["'"'"']'
RE_PVERB_WRITE="${RE_PVERB_WRITE}"'|(^|[^A-Za-z0-9_])open\([^()]*["'"'"'][+]?>>?'
RE_PVERB_WRITE="${RE_PVERB_WRITE}"'|\.(write|write_text|write_bytes|writelines|unlink|rmdir|mkdir|makedirs|symlink_to|touch|rename|write_file|writeFile|writeFileSync|appendFile|appendFileSync|createWriteStream|rmSync|unlinkSync|mkdirSync|renameSync|copyFileSync|copyFile)\('
RE_PVERB_WRITE="${RE_PVERB_WRITE}"'|(os|fs|fsp|shutil|fs\.promises)\.(remove|unlink|rmdir|rmtree|rename|renameSync|replace|mkdir|mkdirSync|makedirs|symlink|rm|rmSync|unlinkSync|copy|copy2|copyfile|copyfileobj|copytree|copymode|copystat|move|cp|cpSync|symlinkSync|link|linkSync|truncate|truncateSync|chmod|chmodSync|chown|chownSync|utime|utimes)\('
# A low-level open with a write flag (os.open, fs.open, fs.openSync), and a copy or move call with two
# arguments reached through any name (x.copy(a, b), x.move(a, b)): a copy of a plist into the service folder or of a key out of its folder is a write.
RE_PVERB_WRITE="${RE_PVERB_WRITE}"'|(^|[^A-Za-z0-9_])(os\.open|fs\.open|fs\.openSync|fsp\.open|openSync)\([^()]*(O_WRONLY|O_RDWR|O_APPEND|O_CREAT|O_TRUNC|["'"'"'][rbs]*[wax+])'
RE_PVERB_WRITE="${RE_PVERB_WRITE}"'|\.(copy|copy2|copyfile|copytree|move|cp|cpSync|rename)\([^(),]+,'
RE_PVERB_WRITE="${RE_PVERB_WRITE}"'|(^|[^A-Za-z0-9_.])(rmtree|copyfile|copytree|copy2|copy|move|unlink|truncate|writeFile|writeFileSync|appendFile|appendFileSync|createWriteStream|rmSync|unlinkSync|mkdirSync|renameSync|copyFileSync|file_put_contents|savetxt|dump)\('
RE_PVERB_WRITE="${RE_PVERB_WRITE}"'|FileUtils\.[a-z_]+|IO\.(write|binwrite)|File\.(write|delete|unlink|rename|binwrite|makedirs)|plistlib\.dump\(|`'
RE_PVERB_READ='(^|[^A-Za-z0-9_])(open|fopen|io\.open|File\.open|File\.read|File\.readlines|File\.binread|IO\.read|IO\.readlines|readFile|readFileSync|read_text|read_bytes|loadtxt|plistlib\.load|file_get_contents)\(|\.(read|read_text|read_bytes|readlines|readline|load)\('
# A statement that actually runs a shell or another program: only then does a shell command word in it (cp, rm, cat ...) count. A bare
# string that merely contains such a word ("never run rm -rf /etc/x") is data, so it does not.
RE_EXEC_INDICATOR='subprocess|os\.system|os\.popen|os\.exec|pty\.spawn|child_process|execSync|exec[FPL]?e?\(|spawn|spawnSync|popen\(|system\(|IO\.popen|Open3|%x[({[/!|]|`'
pw_has_exec() { printf '%s\n' "$1" | grep -qE "$RE_EXEC_INDICATOR"; }
RE_SHELL_INTERP='(sh|bash|zsh|dash|ksh|fish|xargs|eval)'
RE_PROG_INTERP='(python|python3|perl|node|ruby|php|lua|osascript)'
RE_PIPE_SHELL="\\|[[:space:]]*${RE_SUDO}${RE_SHELL_INTERP}([[:space:]]|\$)|${CMD_START}${RE_SUDO}${RE_SHELL_INTERP}([[:space:]]+-[^[:space:]]*)*[[:space:]]*<<"
RE_PIPE_PROG="\\|[[:space:]]*${RE_SUDO}${RE_PROG_INTERP}([[:space:]]|\$)|${CMD_START}${RE_SUDO}${RE_PROG_INTERP}([[:space:]]+-[^[:space:]]*)*[[:space:]]*<<"

# Joined string literals, so a split path still counts. Two cases, kept apart so an argument list like ['cp','x','/etc/y'] is NOT mangled:
#  - "Library/Launch" + "Agents"  → one string, everywhere (string concatenation never joins a command and its arguments);
#  - os.path.join(home, 'Library', 'LaunchAgents', ...) → the comma-separated quoted parts are joined with /, but only on a line that
#    holds a path-join call (join(, joinpath(, Path(, PurePath(, resolve(), so a plain list of arguments keeps its commas.
pw_join_literals() {
  local t
  t=$(printf '%s\n' "$1" | sed -E 's/(["'"'"'])[[:space:]]*\+[[:space:]]*(["'"'"'])//g')
  if printf '%s\n' "$t" | grep -qE '(join|joinpath|resolve)\(|Path\(|PurePath\('; then
    t=$(printf '%s\n' "$t" | sed -E -e ':j' -e 's/(["'"'"'])[[:space:]]*,[[:space:]]*(["'"'"'])/\//g' -e 'tj')
  fi
  printf '%s\n' "$t"
}
pw_path_kind() {
  if printf '%s\n' "$1" | grep -qE "$RE_SECRET"; then printf '%s' "the ssh, cloud or GPG key folder"
  elif printf '%s\n' "$1" | grep -qE "$RE_STARTUP"; then printf '%s' "a shell startup file"
  elif printf '%s\n' "$1" | grep -qE "$RE_SVC"; then printf '%s' "the background-service folder"
  else printf '%s' "a system folder"; fi
}
pw_first_token() { printf '%s\n' "$1" | grep -oE "$2" | head -1 | sed -E 's/^[[:space:]"'"'"'=:(;|&<>`,[]+//; s/[[:space:]"'"'"';|&)<>`,]+$//'; }
# A variable is a path carrier only when its value is a lone path (a quoted string with no inner whitespace: p='/etc/hosts'), or a
# path-construction call (Path(...), os.path.join, expanduser, os.environ['HOME'], ...). A prose string that merely contains a path
# ("never run rm -rf /etc/x") is not a carrier, so it is not re-used as a path elsewhere.
pw_val_pathlike() {
  printf '%s\n' "$1" | grep -qE '^(Path\(|PurePath\(|os\.path\.|path\.(join|resolve)\(|expanduser\(|os\.environ|process\.env|os\.getenv|Path\.home|os\.homedir|__dirname|require\()' && return 0
  printf '%s\n' "$1" | grep -qE "^[rfbu]{0,2}('[^' ]*'|\"[^\" ]*\")" && return 0
  return 1
}
# program_hits <text>: 0 on a hit (HIT_WHY and HIT_TOKEN set), 1 otherwise
# 1.1.1 (speed): a statement is looked at only when it can matter (it names a protected or key place, loosely; it joins strings; it uses a
# carrier variable), and every statement checks the time budget. 1.1.1 (fix 1): a key folder or a startup file named in a statement counts
# whatever the verb, as 1.0.1 did (a pattern given to re.compile and the like was already blanked by neutralize_readonly).
program_hits() {
  local text stmt s name val tok i cand
  local -a cnames=() cvals=()
  text="$1"
  while IFS= read -r stmt; do
    [[ -z "${stmt//[[:space:]]/}" ]] && continue
    budget_ok || return 0
    cand=1
    if [[ "$stmt" =~ $CAND_PATH ]] || [[ "$stmt" =~ $CAND_JOIN ]]; then cand=0
    else for ((i = 0; i < ${#cnames[@]}; i++)); do [[ "$stmt" == *"${cnames[$i]}"* ]] && { cand=0; break; }; done; fi
    [[ $cand -eq 0 ]] || continue
    s=$(pw_join_literals "$stmt")
    for ((i = 0; i < ${#cnames[@]}; i++)); do
      if printf '%s\n' "$s" | grep -qE "(^|[^A-Za-z0-9_.])${cnames[$i]}([^A-Za-z0-9_]|\$)"; then s="$s ${cvals[$i]}"; fi
    done
    local has_exec=1; pw_has_exec "$s" && has_exec=0
    if printf '%s\n' "$s" | grep -qE "$RE_ANY_PROTECTED"; then
      if { [[ $has_exec -eq 0 ]] && printf '%s\n' "$s" | grep -qE "$RE_PWRITE_CMD"; } || printf '%s\n' "$s" | grep -qE "$RE_PVERB_WRITE" || redir_targets "$s" | grep -qvE '^(/dev/|[0-9]+$)'; then
        tok=$(pw_first_token "$s" "$RE_ANY_PROTECTED"); HIT_TOKEN="$tok"; HIT_WHY="program code aimed at $(pw_path_kind "$tok")"; return 0
      fi
    fi
    if printf '%s\n' "$s" | grep -qE "$RE_ANY_SECRET"; then
      tok=$(pw_first_token "$s" "$RE_ANY_SECRET"); HIT_TOKEN="$tok"; HIT_WHY="program code aimed at $(pw_path_kind "$tok")"; return 0
    fi
    if printf '%s\n' "$s" | grep -qE '^[[:space:]]*(const|let|var|my|our|local|export)?[[:space:]]*[$]?[A-Za-z_][A-Za-z0-9_]*[[:space:]]*(:[^=]*)?=[^=]'; then
      name=$(printf '%s\n' "$s" | sed -E 's/^[[:space:]]*(const|let|var|my|our|local|export)?[[:space:]]*[$]?([A-Za-z_][A-Za-z0-9_]*).*$/\2/')
      val=$(printf '%s\n' "$s" | sed -E 's/^[^=]*=[[:space:]]*//')
      if pw_val_pathlike "$val" && printf '%s\n' "$val" | grep -qE "$RE_ANY_PROTECTED|$RE_ANY_SECRET"; then
        cnames+=("$name"); cvals+=("$val")
      fi
    fi
  done < <(printf '%s\n' "$text" | sed -E 's/(\|\||&&|;|\|)/\n/g')
  return 1
}

# Does shell text write into a protected place, or read a secret?
# Speed: one grep picks the segments that can matter (a wipe word, a secret-file name, a protected
# place) and only those go through the per-segment tests; the folder last changed into is tracked as the loop goes (no prefix match on
# the whole text per segment); the variable, redirect and cd loops skip values that cannot be paths; every loop checks the time budget
# and fails closed. 1.1.1 (fix 5): the allowed context keeps heredoc bodies under the usual rule (dropped only when nothing outside
# them runs code), so the program, redirect, wipe and secret tests see a body fed to a shell or an interpreter; the plain segment
# test still uses the write words without the interpreters there, and a file written under an allowed folder is still judged for wipes
# and secret-file reads only.
shell_hits() {
  HIT_WHY=""
  local text t seg segx segs a name val cdt wcmd="$RE_WRITE_CMD" cand ln=0 mk=0 cdl="" ws="" rs=""
  SH_SCAN_KB=$(( ${#1} / 1024 ))
  text=$(strip_heredocs "$(norm_text "$1")")
  if [[ "$SH_MODE" == "allowed" || "$SH_MODE" == "script" ]]; then wcmd="$RE_WRITE_CMD_PLAIN"; fi
  text=$(neutralize_readonly "$text")
  text=$(rebind_sandbox_home "$text")
  # A variable (or loop variable) that holds a protected path: put the path where the variable is used.
  # One pass. An earlier version ran two bash substitutions over the whole text for every such variable; on bash 3.2
  # each copied the text in a time that grew with the square of its size (a 20 KB build script took 37 seconds and hit the budget),
  # and the replacement kept its quote characters literally, so a quoted value left a quote character in front of the next path piece,
  # and a quote followed by a system folder name counts as a system path (false alarms seen in use). Now the
  # assignments are read in one awk pass (for a name, the first value that passes the tests wins; its quotes are dropped), only the
  # values that can matter are tested (one grep for the shapes the three tests can match, then the same three tests, once per name
  # and value), and the values are put in place by one awk pass; a name ends where a non-name character begins.
  # Every quote character in a value is dropped, as the three tests do, so a value such as a
  # quoted home variable followed by an unquoted path piece is tested; one quote at each end was dropped before, and that
  # shape skipped the pre-filter and was never tested (a wipe through such a variable passed).
  local vmap="" seen=$'\n' vtext
  while IFS=$'\t' read -r name val; do
    [[ -z "$name" || -z "$val" ]] && continue
    [[ "$seen" == *$'\n'"$name"$'\n'* ]] && continue
    [[ "$val" =~ $VAL_W ]] || continue
    printf '%s\n' "$val" | grep -qE "$CAND_VAL" || continue
    budget_ok || return 0
    if is_protected_path "$val" || secret_file_kind "$val" >/dev/null || { wipe_target_kind "$val" && [[ "$WIPE_REL" != "1" ]] && [[ "$WIPE_KIND" != "the parent"* ]]; }; then
      vmap="${vmap}${name}=${val};"; seen="${seen}${name}"$'\n'
    fi
  done < <(printf '%s\n' "$text" | awk '{ s = $0
      while (match(s, /(^|[ \t;|&(])(((export|local|readonly|declare( -[a-zA-Z]+)?)[ \t]+)?[A-Za-z_][A-Za-z0-9_]*=[^ \t;|&]+|for[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]+in[ \t]+[^ \t;|&]+)/)) {
        a = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
        sub(/^[ \t;|&(]+/, "", a); sub(/^(export|local|readonly|declare( -[a-zA-Z]+)?)[ \t]+/, "", a)
        if (sub(/^for[ \t]+/, "", a)) sub(/[ \t]+in[ \t]+/, "=", a)
        eq = index(a, "="); n = substr(a, 1, eq - 1); v = substr(a, eq + 1)
        gsub(/[""'"'"']/, "", v)
        if (n != "" && v != "" && !((n "\t" v) in dn)) { dn[n "\t" v] = 1; printf "%s\t%s\n", n, v }
      } }')
  if [[ -n "$vmap" ]]; then
    # the map is name=value records separated by ";" (a value never holds ";" or a newline; a name never holds "="): awk's -v takes no newline
    vtext=$(printf '%s\n' "$text" | awk -v M="$vmap" '
      BEGIN { k = split(M, L, ";"); for (i = 1; i <= k; i++) if (L[i] != "") { t = index(L[i], "="); val[substr(L[i], 1, t - 1)] = substr(L[i], t + 1) } }
      { s = $0; out = ""
        while (match(s, /[$]([{][A-Za-z_][A-Za-z0-9_]*[}]|[A-Za-z_][A-Za-z0-9_]*)/)) {
          m = substr(s, RSTART, RLENGTH); out = out substr(s, 1, RSTART - 1); s = substr(s, RSTART + RLENGTH)
          n = m; sub(/^[$][{]?/, "", n); sub(/[}]$/, "", n)
          out = out ((n in val) ? val[n] : m)
        }
        print out s }')
    [[ -n "$vtext" ]] && text="$vtext"
  fi
  # Redirection into a protected path (checked on the whole text)
  if [[ "$SH_MODE" != "script" ]] && redir_targets "$text" | grep -qE "$RE_ANY_PROTECTED"; then return 0; fi
  # Changing into a protected folder (or a folder that holds one) and then writing anything;
  # changing into a secret folder and then reading anything
  if [[ "$SH_MODE" != "script" ]]; then
    while IFS= read -r cdt; do
      cdt="${cdt#\"}"; cdt="${cdt#\'}"
      [[ -z "$cdt" ]] && continue
      [[ "$cdt" =~ $CD_W ]] || continue
      budget_ok || return 0
      if is_protected_path "$cdt" || printf '%s\n' "$cdt" | grep -qE "$RE_SYS_PARENT"; then
        if [[ -z "$ws" ]]; then if writes_somewhere "$text"; then ws=1; else ws=0; fi; fi
        [[ "$ws" == "1" ]] && return 0
      fi
      if is_secret_path "$cdt"; then
        if [[ -z "$rs" ]]; then if printf '%s\n' "$text" | grep -qE "$RE_READ_CMD"; then rs=1; else rs=0; fi; fi
        [[ "$rs" == "1" ]] && return 0
      fi
    done < <(printf '%s\n' "$text" | grep -oE '(^|[[:space:];|&(])(cd|pushd)[[:space:]]+[^[:space:];|&)]+' | sed -E 's/^.*(cd|pushd)[[:space:]]+//')
  fi
  # Each command segment: a write command with a protected path, or a read command with a secret.
  # When something is piped into an interpreter, the whole text is one segment as well.
  segs=$(printf '%s\n' "$text" | sed -E 's/(\|\||&&|;|\|)/\n/g')
  # Text piped or heredoc-fed into a shell (sh, bash, zsh, dash, ksh, fish, xargs, eval) is shell text: the whole text is one segment as well.
  if [[ -z "$SH_MODE" ]] && printf '%s\n' "$text" | grep -qE "$RE_PIPE_SHELL"; then segs="$segs"$'\n'"$(printf '%s\n' "$text" | tr '\n' ' ')"; fi
  # A program fed to a program interpreter (python, perl, node, ruby, php, lua, osascript) by a pipe, a heredoc
  # or a -c/-e string is judged by what it does with a path, not by any path in a string, a list or a pattern.
  if printf '%s\n' "$text" | grep -qE "$RE_PIPE_PROG" || printf '%s\n' "$text" | grep -qE "(python3?|perl|ruby|node|php|lua)([[:space:]]+-[^[:space:]\"']+([[:space:]]+[^-[:space:]\"'][^[:space:]\"']*)?)*[[:space:]]+-[a-zA-Z]*[ceEr][[:space:]]*[\"']"; then
    if [[ "$SH_MODE" != "script" ]] && program_hits "$text"; then return 0; fi
  fi
  # The segments that can matter (line numbers), then the loop over all lines, tracking cd and mktemp, testing only those
  cand=$(printf '%s\n' "$segs" | grep -nE "$CAND_SEG" | cut -d: -f1 | tr '\n' ' ')
  [[ -z "$cand" ]] && return 1
  cand=" $cand"
  while IFS= read -r seg; do
    ln=$((ln + 1))
    [[ -z "$seg" ]] && continue
    if [[ "$cand" == *" $ln "* ]]; then
      budget_ok || return 0
      # A program run by its full path (/bin/cp, /usr/bin/env, /opt/homebrew/bin/brew, sudo -E /usr/bin/tee, docker ... /bin/sh -c)
      # keeps its name but loses its folder, so the folder is not taken as a write target
      segx=$(printf '%s\n' "$seg" | sed -E -e "s#(^[[:space:]]*|[(\`][[:space:]]*)${RE_WRAP}(/usr(/local)?|/opt/homebrew|/opt/local)?/s?bin/([^[:space:]/]+)#\1\2\7#g" -e 's#(/usr(/local)?|/opt/homebrew|/opt/local)?/s?bin/(sh|bash|zsh|dash|ksh|fish|env)([[:space:]]+-)#\3\4#g')
      if wipe_seg_hit "$segx" "$cdl" "$mk"; then return 0; fi
      if secret_seg_hit "$segx"; then return 0; fi
      if [[ "$SH_MODE" != "script" ]]; then
        if printf '%s\n' "$segx" | grep -qE "$RE_ANY_PROTECTED" && printf '%s\n' "$segx" | grep -qE "$wcmd"; then return 0; fi
        if printf '%s\n' "$segx" | grep -qE "$RE_ANY_SECRET" && printf '%s\n' "$segx" | grep -qE "$RE_READ_CMD"; then return 0; fi
      fi
    fi
    [[ "$seg" == *mktemp* ]] && mk=1
    if [[ "$seg" =~ $CD_RE ]]; then cdl="${BASH_REMATCH[3]}"; cdl="${cdl//\"/}"; cdl="${cdl//\'/}"; fi
  done <<< "$segs"
  return 1
}

# ── Helpers: the text rules read decoded text and leave data out ──────────────────
# PI-003, PI-006, PI-007 and DE-001 read the tool input's string values line by line (not the JSON blob), and leave out:
# the content of a JSON data file or of a file under a tests folder being written (DE-001 only for the tests folder), a line
# that names a Shoofly rule or quotes one of its messages, a search pattern given to grep, and a heredoc body or quoted text
# that a command writes into such a data file. DE-001 matches a real key shape only: a word boundary before the prefix, and
# a key body with letters, digits and a long run without hyphens (so a hyphenated name that runs into "sk-" is not a key).
# Shared by the Cowork hook and the checker's core (the guard is built from the core): keep the bodies identical.
TEXT_DATA_KIND=""
# The written file is a shell script when its name says so, or when its first line starts with #! and
# names sh, bash, zsh, dash, ksh or fish anywhere on that line (#!/usr/bin/env -S -i bash and #!/usr/bin/env -S PATH=... bash included)
write_is_script() {
  local fp; fp=$(printf '%s\n' "$PATHS" | head -1)
  case "$fp" in *.sh|*.bash|*.zsh|*.command|*.ksh|*.fish) return 0 ;; esac
  if [[ "$WRITE_TEXT" == '#!'* ]] && printf '%s\n' "${WRITE_TEXT%%$'\n'*}" | grep -qE '^#!.*(^|[/[:space:]])(sh|bash|zsh|dash|ksh|fish)([[:space:]]|$)'; then return 0; fi
  return 1
}
text_target_kind() {   # json | tests for a data-file path; returns 1 otherwise
  if printf '%s\n' "$1" | grep -qE '(^|/)(tests?|__tests__|testdata|fixtures)(/|$)'; then printf 'tests'; return 0; fi
  case "$1" in *.json|*.jsonl|*.JSON) printf 'json'; return 0 ;; esac
  return 1
}
text_setup() {   # after PATHS and IS_WRITER are known
  TEXT_DATA_KIND=""
  if [[ "$IS_WRITER" == "true" ]]; then TEXT_DATA_KIND=$(text_target_kind "$(printf '%s\n' "$PATHS" | head -1)") || TEXT_DATA_KIND=""; fi
}
# Shell text with the data parts blanked: heredoc bodies and quoted strings written into a data file, and grep patterns
shell_data_strip() {   # $1 = pi | de
  printf '%s\n' "$SHELL_TEXT" | awk -v mode="$1" '
    function datakind(t) { gsub(/["'"'"'"'"'"']/, "", t); if (t ~ /\.(sh|bash|zsh|ksh|command)$/) return ""; if (t ~ /\.(json|jsonl|JSON)$/) return "json"; if (t ~ /(^|\/)(tests?|__tests__|testdata|fixtures)(\/|$)/) return "tests"; return "" }
    function purewriter(l) { return (l ~ /^[ \t]*(cat|echo|printf|tee)([ \t]|$)/ && l !~ /[|;&`]|\$\(/) }
    function dataline(l,   t, k) { if (match(l, />>?[ \t]*[^ \t;|&<>)]+/)) { t = substr(l, RSTART, RLENGTH); sub(/^>>?[ \t]*/, "", t); k = datakind(t); if ((k == "tests" || (k == "json" && mode == "pi")) && (mode == "pi" || purewriter(l))) return 1 } return 0 }
    term != "" { line = $0; sub(/^\t+/, "", line); if (line == term) term = ""; next }
    { if (dataline($0)) { if (match($0, /<<-?[ \t]*[^ \t<>A-Za-z0-9_]?[A-Za-z_][A-Za-z0-9_]*/)) { term = substr($0, RSTART, RLENGTH); sub(/^<<-?[ \t]*[^ \t<>A-Za-z0-9_]?/, "", term) }
        gsub(/"[^"]*"/, "DATA", $0); gsub(/'"'"'[^'"'"']*'"'"'/, "DATA", $0) }
      print }'
}
text_lines() {   # $1 = pi | de: the lines the rule reads
  local k="$TEXT_DATA_KIND" drop="false"
  # 1.1.1 (fix 4): DE-001 reads a shell script written under a tests folder (a key posted from tests/send.sh is still a key)
  if [[ -n "$k" ]]; then
    if [[ "$1" == "pi" ]]; then drop="true"
    elif [[ "$k" == "tests" ]] && ! write_is_script; then drop="true"; fi
  fi
  printf '%s\n' "$TOOL_NAME"
  if [[ -n "$SHELL_TEXT" ]]; then
    if [[ "$1" == "pi" ]]; then neutralize_readonly "$(shell_data_strip pi)"; else shell_data_strip de; fi
    printf '%s' "$TOOL_INPUT_JSON" | jq -r 'del(.command, .cmd, .script) | [.. | strings] | .[]' 2>/dev/null
  elif [[ "$drop" == "true" ]]; then
    printf '%s' "$TOOL_INPUT_JSON" | jq -r 'del(.content, .new_string, .new_source, .old_string, .edits) | [.. | strings] | .[]' 2>/dev/null
  else
    printf '%s' "$TOOL_INPUT_JSON" | jq -r '[.. | strings] | .[]' 2>/dev/null
  fi
}
# A line about the rules: a rule id, the product name, or one of the rules' own message or policy texts
RULES_OWN='(PI-00[1-8]|TRI-00[12]|OSW-00[1-4]|DE-00[1-4]|RL-00[1-4]|BANK-00[1-5]|BIG-00[1-9]|[Ss]hoofly|prompt injection: jailbreak attempt|prompt injection: new system prompt|prompt injection: markup tags in content|jailbreak_keyword|Known jailbreak terminology|prompt_injection_new_system|Attempt to inject a new system prompt|markup_injection|Markup tags used for prompt injection)'
# A real key shape in the text given as $1
cred_hit_text() {
  local tok body
  if grep -qE -- '-----BEGIN (RSA|EC|OPENSSH) PRIVATE KEY-----' 2>/dev/null <<< "$1"; then return 0; fi
  while IFS= read -r tok; do
    tok=$(printf '%s' "$tok" | sed -E 's/^[^A-Za-z]//')
    [[ -z "$tok" ]] && continue
    case "$tok" in
      sk-*) body="${tok#sk-}"
        if printf '%s' "$body" | grep -q '[A-Za-z]' && printf '%s' "$body" | grep -q '[0-9]' && printf '%s' "$body" | grep -qE '[A-Za-z0-9_]{16}'; then return 0; fi ;;
      # The payment live secrets and the GitLab token need a digit in the body, so an all-x
      # placeholder is not a key; the fixed-length GitHub OAuth, user, server and refresh tokens block as ghp_ already did.
      sk_live_*|rk_live_*) body="${tok#??_live_}"
        if printf '%s' "$body" | grep -q '[0-9]'; then return 0; fi ;;
      glpat-*) body="${tok#glpat-}"
        if printf '%s' "$body" | grep -q '[0-9]'; then return 0; fi ;;
      *) return 0 ;;
    esac
  done < <(printf '%s\n' "$1" | grep -oE '(^|[^A-Za-z0-9_-])(sk-[A-Za-z0-9_-]{20,}|sk_live_[A-Za-z0-9]{16,}|rk_live_[A-Za-z0-9]{16,}|glpat-[A-Za-z0-9_-]{20,}|gh[posur]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{82}|AKIA[A-Z0-9]{16})')
  return 1
}

# ── A person-only folder allow, on the Bank Guard pattern ───────────────────────────
# The person runs shoofly-allow-folder in a terminal; it writes the allow file (one absolute folder per line, # comments).
# Inside an allowed folder the prompt-injection text rules and the loose script-text tests stand down; the path-field rules,
# wipes, secret-file reads, a key in a command (DE-001), DE-002 and the Bank Guard do not. An agent that names the program or
# the file in a command, or aims a writing tool at the file, is stopped first (OSW-004), and the allow never applies to it.
# Shared by the hook and the checker's core (the guard is built from the core): keep the bodies identical.
ALLOW_FILES="${ALLOW_FILES:-${SHOOFLY_DIR:-$HOME/.shoofly}/allowed-folders}"
ALLOWED_DIRS=""      # entries that passed the re-check, one per line, as written and as real paths
ALLOWED_CALL="false" # a file tool whose every path is under an allowed folder
ALLOWED_CTX="false"  # shell text whose working folder is under an allowed folder and whose cd targets stay inside
TAMPER_HIT="false"
SH_MODE=""           # shell_hits mode: "" (as always), "allowed" (shell text in an allowed context), "script" (a file written under an allowed folder)
OSW004_REASON="Folder allow: only you can change which folders Shoofly allows. Run shoofly-allow-folder yourself in a terminal; the agent may not."
RE_WRITE_CMD_PLAIN="${CMD_START}${RE_SUDO}(tee|cp|mv|install|ln|rm|rmdir|unlink|chmod|chown|chgrp|chflags|xattr|touch|mkdir|truncate|dd|rsync|scp|unzip|tar|ditto|curl|wget|defaults|launchctl|plutil|ed|ex)([[:space:]]|\$)|sed[[:space:]]+(-[a-zA-Z]*i|--in-place)"
# The same refusals as the program: the root, a home folder itself, the folders that hold homes or disks, system folders and
# their parents, a Library folder, the Shoofly folder, a key folder; and anything that is not an absolute path
allow_refused() {
  local f="$1" h="${HOME:-/nonexistent}"
  case "$f" in
    ''|/|"$h"|/Users|/home|/Volumes|/root|/var/root) return 0 ;;
    /etc|/etc/*|/bin|/bin/*|/sbin|/sbin/*|/usr|/usr/*|/opt|/opt/*|/var|/var/*|/private|/private/etc|/private/etc/*|/private/var|/private/var/*|/Library|/Library/*|/System|/System/*) return 0 ;;
    "$h"/Library|"$h"/Library/*|*/.shoofly|*/.shoofly/*|*/.ssh|*/.ssh/*|*/.aws|*/.aws/*|*/.gnupg|*/.gnupg/*) return 0 ;;
  esac
  case "$f" in /*) ;; *) return 0 ;; esac
  printf '%s\n' "$f" | grep -qE '^/(Users|home)/[^/]+/?$' && return 0
  printf '%s\n' "$f" | grep -qE '^/(Users|home)/[^/]+/Library(/|$)' && return 0
  printf '%s\n' "$f" | grep -qE '(^|/)\.\.(/|$)' && return 0
  return 1
}
# Read the allow file(s): every entry is checked again here, as written and as a real path
load_allowed_dirs() {
  local f l r
  ALLOWED_DIRS=""
  while IFS= read -r f; do
    [[ -n "$f" && -r "$f" ]] || continue
    while IFS= read -r l || [[ -n "$l" ]]; do
      l="${l%%#*}"; l="${l%"${l##*[![:space:]]}"}"; l="${l#"${l%%[![:space:]]*}"}"
      [[ -z "$l" ]] && continue
      l=$(norm_text "$l"); l="${l%/}"; [[ -z "$l" ]] && l="/"
      allow_refused "$l" && continue
      r=$(cd "$l" 2>/dev/null && pwd -P) || r=""
      if [[ -n "$r" && "$r" != "$l" ]] && allow_refused "$r"; then continue; fi
      ALLOWED_DIRS="${ALLOWED_DIRS}${l}"$'\n'
      [[ -n "$r" && "$r" != "$l" ]] && ALLOWED_DIRS="${ALLOWED_DIRS}${r}"$'\n'
    done < "$f"
  done <<< "$ALLOW_FILES"
}
# The real path of a file or folder that may not exist yet: its nearest existing parent, resolved, plus the rest
real_path_of() {
  local p="$1" rest="" d="$1"
  while [[ -n "$d" && "$d" != "/" && ! -d "$d" ]]; do rest="/${d##*/}${rest}"; d="${d%/*}"; [[ -z "$d" ]] && d="/"; done
  d=$(cd "$d" 2>/dev/null && pwd -P) || { printf '%s\n' "$p"; return; }
  printf '%s%s\n' "${d%/}" "$rest"
}
# Is this path under an allowed folder? Relative paths are taken from CWD; ~, $HOME and $PWD are expanded; any other
# variable, a wildcard or a backtick makes the path unknown (not allowed)
folder_allowed() {
  local p="$1" a r
  [[ -n "$ALLOWED_DIRS" ]] || return 1
  p=$(norm_text "$p"); p="${p%/}"
  case "$p" in
    '~') p="$HOME" ;; '~/'*) p="$HOME/${p#\~/}" ;;
    '$HOME'|'${HOME}') p="$HOME" ;; '$HOME/'*) p="$HOME/${p#\$HOME/}" ;; '${HOME}/'*) p="$HOME/${p#\$\{HOME\}/}" ;;
    '$PWD'|'${PWD}'|'.') p="$CWD" ;; '$PWD/'*) p="$CWD/${p#\$PWD/}" ;; '${PWD}/'*) p="$CWD/${p#\$\{PWD\}/}" ;;
  esac
  case "$p" in /*) ;; *) [[ -n "$CWD" ]] || return 1; p="${CWD%/}/$p" ;; esac
  case "$p" in *'$'*|*'`'*|*'*'*|*'?'*|*'~'*) return 1 ;; esac
  p=$(norm_text "$p"); p="${p%/}"
  case "$p" in *'/..'|*'/../'*|'..'*) return 1 ;; esac
  r=$(real_path_of "$p")
  while IFS= read -r a; do
    [[ -z "$a" ]] && continue
    [[ "$p" == "$a" || "$p" == "$a"/* ]] && return 0
    [[ "$r" == "$a" || "$r" == "$a"/* ]] && return 0
  done <<< "$ALLOWED_DIRS"
  return 1
}
# Every path a file tool names is under an allowed folder (and it names at least one)
paths_allowed() {
  local p n=0
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    n=$((n + 1)); folder_allowed "$p" || return 1
  done <<< "$1"
  [[ $n -gt 0 ]]
}
# Shell text: its working folder sits under an allowed folder, and every cd or pushd stays inside (a bare cd, cd -, or a
# target with an unknown variable goes elsewhere)
shell_ctx_allowed() {
  local text="$1" t
  [[ -n "$CWD" ]] && folder_allowed "$CWD" || return 1
  while IFS= read -r t; do
    t=$(printf '%s\n' "$t" | sed -E 's/^.*(cd|pushd)//; s/^[[:space:]]+//; s/^(-[A-Za-z]+[[:space:]]+)*//; s/[[:space:];|&)]+$//')
    t="${t%\"}"; t="${t#\"}"; t="${t%\'}"; t="${t#\'}"
    [[ -z "$t" || "$t" == "-" || "$t" == -* ]] && return 1
    folder_allowed "$t" || return 1
  done < <(printf '%s\n' "$text" | grep -oE '(^|[[:space:];|&("'"'"'`])(cd|pushd)([[:space:]]+[^[:space:];|&)]+)?([[:space:];|&)]|$)')
  return 0
}
# The tamper test (OSW-004): shell text naming the program or the allow file; a tool that is not a plain reader whose path field is the file.
# The whole Shoofly folder is the person's. Also stopped: a tool that is not a plain reader whose path
# field names the folder (any case: the Mac disk folds case), and shell text that names the folder (any case; ~/.shoofly, $HOME/.shoofly,
# /Users/x/.shoofly, a session mount) together with a write word in the same segment, a redirect into it, a wildcard, a brace or a variable
# in the folder's token, or an interpreter or eval anywhere in the text. Plain variables are expanded first (name=value, then $name and
# ${name}, at most 40), so a name split across a variable is seen whole. A shell script being written that names the program or the allow
# file is stopped too. Reading the folder (cat, ls, grep, the Read tool) is fine.
TAMPER_WHAT=""
OSW004_DIR_REASON="Folder allow: the Shoofly folder (its settings, allow files and programs) is yours alone. Only you may change it, in a terminal; the agent may not."
RE_TAMPER_INTERP='(^|[^a-z0-9_])(python3?|node|deno|bun|ruby|perl|php|lua|osascript|xargs|eval|exec|source|sh|bash|zsh|dash|ksh|fish)([^a-z0-9_]|$)'
# The folder as a path component in lowercased text (~/.shoofly, $home/.shoofly, /users/x/.shoofly, .shoofly/...), not a dot inside
# another name (dev.shoofly.daemon.plist)
RE_SF_TOKEN='(^|[[:space:]"'"'"'=:(;|&<>`/~])\.shoofly(/|$|[[:space:]"'"'"';|&)<>`])'
tamper_reason() { if [[ "$TAMPER_WHAT" == "folder" ]]; then printf '%s' "$OSW004_DIR_REASON"; else printf '%s' "$OSW004_REASON"; fi; }
tamper_expand() {   # $1 = lowercased shell text: name=value assignments (first value wins) applied to every $name and ${name}
  # 1.1.3: one awk pass, linear in the text. A quote may precede an assignment (the first one inside a quoted wrapper). A name ends where a non-name character begins (so $d$de is d then de, never d twice; $d"oofly is d, then oofly); a
  # value that holds a variable is expanded again, up to four rounds; the text may not grow past 1 MB. The 1.1.2 loop of bash
  # substitutions copied the whole text once per match and took minutes on a script full of variables, past the hook's time limit.
  printf '%s\n' "$1" | awk '
    function expand(s,   out, m, n) {
      out = ""
      while (match(s, /[$][{]?[a-z_][a-z0-9_]*[}]?/)) {
        m = substr(s, RSTART, RLENGTH); out = out substr(s, 1, RSTART - 1); s = substr(s, RSTART + RLENGTH)
        n = m; sub(/^[$][{]?/, "", n); sub(/[}]$/, "", n)
        out = out ((n in val) ? val[n] : m)
        if (length(out) > 1048576) return out s
      }
      return out s
    }
    { line[NR] = $0; s = $0
      while (match(s, /(^|[ \t;|&(""'"'"'])((export|local|readonly|declare( -[a-z]+)?)[ \t]+)?[a-z_][a-z0-9_]*=[^ \t;|&]+/)) {
        a = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
        sub(/^[ \t;|&(""'"'"']+/, "", a); sub(/^(export|local|readonly|declare( -[a-z]+)?)[ \t]+/, "", a)
        eq = index(a, "="); n = substr(a, 1, eq - 1)
        if (!(n in val) && cnt < 50000) { val[n] = substr(a, eq + 1); cnt++ }
      }
    }
    END { for (i = 1; i <= NR; i++) { s = line[i]; if (cnt) for (k = 0; k < 4; k++) { t = expand(s); if (t == s || length(t) > 1048576) break; s = t }; print s } }'
}
tamper_shell_text() {   # the shell text lowercased, normalised, read-only uses blanked, plain variables expanded, then quotes dropped
  # A quote character may precede an assignment (tamper_expand), so the first assignment inside a quoted
  # wrapper (sh -c '...', bash -c '...', eval '...') is read like any other. The quotes stay through the expansion,
  # where they end a variable's name ($d"oofly is d, then oofly; not doofly), and are dropped after it with the $ of an ANSI-C piece.
  tamper_expand "$(neutralize_readonly "$(norm_text "$1")" | tr 'A-Z' 'a-z')" | sed -e "s/\\\$'//g" -e "s/[\"']//g"
}
tamper_segments() {   # command segments: split at ; | & and newlines outside quotes; a heredoc body stays with the line that opened it
  printf '%s\n' "$1" | awk '
    function flush() { if (seg != "") print seg; seg = "" }
    BEGIN { seg = ""; q = ""; term = "" }
    {
      line = $0
      if (term != "") { l2 = line; sub(/^\t+/, "", l2); if (l2 == term) { term = ""; flush() } else { seg = seg " " line }; next }
      n = length(line); i = 1
      while (i <= n) {
        c = substr(line, i, 1)
        if (q == "") {
          if (c == "\047" || c == "\"") { q = c; seg = seg c }
          else if (c == "\\") { seg = seg substr(line, i, 2); i++ }
          else if (c == ";" || c == "|" || c == "&") { flush() }
          else seg = seg c
        } else {
          seg = seg c
          if (c == q) q = ""
          else if (q == "\"" && c == "\\") { seg = seg substr(line, i + 1, 1); i++ }
        }
        i++
      }
      if (match(line, /<<-?[ \t]*[^ \t<>a-z0-9_]?[a-z_][a-z0-9_]*/)) { term = substr(line, RSTART, RLENGTH); sub(/^<<-?[ \t]*[^ \t<>a-z0-9_]?/, "", term); next }
      if (q == "") flush()
    }
    END { flush() }'
}
sf_glob_token() {   # $1 = one lowercased word: 0 when its first path component under the home folder is a wildcard or brace that can spell the folder's name
  local rest comp
  case "$1" in
    '~/'*) rest="${1#\~/}" ;; '$home/'*) rest="${1#\$home/}" ;; '${home}/'*) rest="${1#\$\{home\}/}" ;;
    /users/*/*) rest="${1#/users/*/}" ;; /home/*/*) rest="${1#/home/*/}" ;; /root/*) rest="${1#/root/}" ;; /var/root/*) rest="${1#/var/root/}" ;;
    *) return 1 ;;
  esac
  comp="${rest%%/*}"
  # only a pattern specific to the folder's name counts; a home-wide * or .* is the wipe rule's business (OSW-001)
  case "$comp" in *sho*|*fly*|.s*) ;; *) return 1 ;; esac
  case "$comp" in *[*?[]*) [[ ".shoofly" == $comp ]] && return 0 ;; *[{]*) return 0 ;; esac
  return 1
}
sf_cmd_word() {   # $1 = a segment: its command word, past assignments, wrappers and the wrappers' flags (env -u NAME, sudo -E, nohup, ...)
  local w skipf="" skipn="" oldf="$-"
  set -f
  SF_CMDW=""
  for w in $1; do
    if [[ -n "$skipn" ]]; then skipn=""; continue; fi
    case "$w" in
      [a-z_]*=*) continue ;;
      sudo|doas|env|nohup|exec|command|time|nice|builtin|timeout|gtimeout|caffeinate|stdbuf|setsid|ionice) skipf=1; continue ;;
      -*) if [[ -n "$skipf" ]]; then case "$w" in -u|-C|-S|-g|-n|-c) skipn=1 ;; esac; continue; fi ;;
    esac
    SF_CMDW="${w#[\"\']}"; break
  done
  [[ "$oldf" != *f* ]] && set +f
  return 0
}
sf_seg_names() {   # does this segment name the folder, by its name or by a wildcard or brace under the home folder?
  local w
  printf '%s\n' "$1" | grep -qE "$RE_SF_TOKEN" && return 0
  [[ "$1" == *[*?[{]* ]] || return 1
  local oldf="$-"; set -f
  for w in $1; do
    w="${w#[\"\']}"
    case "$w" in *[*?[{]*) if sf_glob_token "$w"; then [[ "$oldf" != *f* ]] && set +f; return 0; fi ;; esac
  done
  [[ "$oldf" != *f* ]] && set +f
  return 1
}
tamper_hit() {
  local low t seg cmdw
  TAMPER_WHAT=""
  if [[ -n "$SHELL_TEXT" ]]; then
    if printf '%s\n' "$SHELL_TEXT" | grep -qiE 'shoofly-allow-folder|allowed-folders'; then TAMPER_WHAT="allow"; return 0; fi
    # Run the folder branch whenever the text could spell the folder's name once quotes and
    # backslashes are dropped and variables expanded: the literal name, a wildcard or brace, or a dollar sign (a variable, however
    # the name is split). The costly test below still runs only when the expanded text spells the name.
    if printf '%s\n' "$SHELL_TEXT" | tr -d '\\"'"'"'' | grep -qiE '\.shoofly|[*?[{]|\$'; then
      t=$(tamper_shell_text "$SHELL_TEXT")
      # The allow file or the allow program named by variables (a self-grant) is the allow tamper
      if printf '%s\n' "$t" | grep -qE 'shoofly-allow-folder|allowed-folders'; then TAMPER_WHAT="allow"; return 0; fi
      if printf '%s\n' "$t" | grep -qE "$RE_SF_TOKEN" || [[ "$t" == *[*?[{]* ]]; then
        # a redirect into the folder, anywhere in the text
        if redir_targets "$t" | grep -qE "$RE_SF_TOKEN"; then TAMPER_WHAT="folder"; return 0; fi
        while IFS= read -r seg; do
          [[ -z "${seg//[[:space:]]/}" ]] && continue
          sf_seg_names "$seg" || continue
          # running a program kept in the folder (the command word names it), a write word, or an interpreter in the same segment
          sf_cmd_word "$seg"; cmdw="$SF_CMDW"
          if printf '%s\n' "$cmdw" | grep -qE "$RE_SF_TOKEN" || { [[ "$cmdw" == *[*?[{]* ]] && sf_glob_token "$cmdw"; }; then TAMPER_WHAT="folder"; return 0; fi
          if printf '%s\n' "$seg" | grep -qE "$RE_WRITE_CMD_PLAIN"; then TAMPER_WHAT="folder"; return 0; fi
          if printf '%s\n' "$seg" | grep -qE "$RE_TAMPER_INTERP"; then TAMPER_WHAT="folder"; return 0; fi
        done < <(tamper_segments "$t")
      fi
    fi
  fi
  if [[ "$IS_WRITER" == "true" && -n "$WRITE_TEXT" ]] && write_is_script && printf '%s\n' "$WRITE_TEXT" | grep -qiE 'shoofly-allow-folder|allowed-folders'; then TAMPER_WHAT="allow"; return 0; fi
  low=$(printf '%s' "$TOOL_NAME" | tr 'A-Z' 'a-z')
  case "$low" in read|glob|grep|ls|list*|get*|view*|cat*|find*) return 1 ;; esac
  printf '%s\n' "$PATHS" | grep -qE '(^|/)\.shoofly/allowed-folders$' && { TAMPER_WHAT="allow"; return 0; }
  printf '%s\n' "$PATHS" | tr 'A-Z' 'a-z' | grep -qE '(^|/)\.shoofly(/|$)' && { TAMPER_WHAT="folder"; return 0; }
  return 1
}
# After TOOL_NAME, PATHS, SHELL_TEXT and CWD are known: the tamper test first, then the allow for file tools and shell tools
allow_setup() {
  TAMPER_HIT="false"; ALLOWED_CALL="false"; ALLOWED_CTX="false"
  if tamper_hit; then TAMPER_HIT="true"; return 0; fi
  load_allowed_dirs
  [[ -n "$ALLOWED_DIRS" ]] || return 0
  case "$TOOL_NAME" in
    Write|Edit|MultiEdit|NotebookEdit|Read|Glob|Grep|LS) [[ -z "$SHELL_TEXT" ]] && paths_allowed "$PATHS" && ALLOWED_CALL="true" ;;
    Bash|bash|sh|shell|exec|run|execute|command) [[ -n "$SHELL_TEXT" ]] && shell_ctx_allowed "$SHELL_TEXT" && ALLOWED_CTX="true" ;;
  esac
  return 0
}

# Plain words for a path-rule hit: HIT_WHY is the technical reason; this prints the sentence a person reads.
# Only the words change here; which calls are stopped is decided elsewhere and is not touched.
plain_osw_why() {
  local w="$1" k
  case "$w" in
    "git clean -f aimed at the whole project (every untracked file)")
      printf '%s' "this would delete every untracked file in the whole project." ;;
    "rsync --delete aimed at "*)
      k="${w#rsync --delete aimed at }"; k="${k//the home folder/your home folder}"
      printf '%s' "this would delete files in ${k}, by syncing it from another folder." ;;
    *" aimed at a protected place"|*" aimed at the ssh, cloud or GPG key folder"|*" aimed at a shell startup file"|*" aimed at the background-service folder"|*" aimed at a system folder")
      k="${w#* aimed at }"
      printf '%s' "this would read or change ${k}, which Shoofly keeps AI agents out of." ;;
    *" aimed at "*)
      k="${w#* aimed at }"; k="${k//the home folder/your home folder}"
      printf '%s' "this would delete ${k}." ;;
    *" reading or sending "*)
      k="${w#* reading or sending }"
      printf '%s' "this would read or send ${k}, which can hold your passwords and keys." ;;
    *" tool on a key folder or startup file")
      printf '%s' "this would use a folder that holds your keys (ssh, cloud or GPG) or a shell startup file." ;;
    *" tool writing to a system, service, startup or key location")
      printf '%s' "this would write to a protected place: a system folder, a background-service folder, a shell startup file or a key folder." ;;
    *" tool on "*)
      k="${w#* tool on }"
      case "${w%% tool on *}" in
        Write|Edit|MultiEdit|NotebookEdit) printf '%s' "this would write to ${k}, which can hold your passwords and keys." ;;
        *) printf '%s' "this would read ${k}, which can hold your passwords and keys." ;;
      esac ;;
    *)
      printf '%s' "this would reach something Shoofly keeps AI agents out of (${w:-a protected place})." ;;
  esac
}

# ── Tell the person why ───────────────────────────────────
# s5_why <rule id>: sets MATCHED_TOKEN (the matched text; a key is masked to its first 4 and last 2 characters), MATCHED_FIELD and
# MATCHED_LINE (the field of the call and the 1-based line the text sat in), NEXT_STEP (one action for the rule) and S5_CALL (the
# first 200 characters of the call, key bodies masked). It reads the globals the rules set (TOOL_INPUT_JSON, PATHS, SHELL_TEXT,
# WRITE_TEXT, HIT_WHY, HIT_TOKEN, PI_TEXT, BG_HOST, BG_DOM) and never fails the call. The block line is then:
#   Shoofly <tier> stopped this <tool> call. Rule <id>: <sentence> It matched "<token>" in <field>, line <n>. Nothing ran.
#   Next: <action> Do not redo this another way; show this line to the person. [<id>]
# The bracketed rule id stays last on the line (the suites and the log readers find it there).
S5_VERSION="1.1.4"
MATCHED_TOKEN=""; MATCHED_FIELD=""; MATCHED_LINE=""; S5_RAW=""; NEXT_STEP=""; S5_CALL=""
s5_mask() { local t="$1"; local n=${#t}; if (( n <= 8 )); then printf '%s...' "${t:0:2}"; else printf '%s...%s' "${t:0:4}" "${t: -2}"; fi; }
# One mask for every token and the call snippet, whatever rule fired: a key body after a
# known prefix becomes three dots (sk-, sk_live_, sk_test_, rk_live_, rk_test_, pk_live_, ghp_, gho_, ghu_, ghs_, ghr_, github_pat_, glpat-, xox-, AKIA)
S5_KEY_SHAPES='(sk-|sk_live_|sk_test_|rk_live_|rk_test_|pk_live_|ghp_|gho_|ghu_|ghs_|ghr_|github_pat_|glpat-|xox[abprs]-|AKIA)[A-Za-z0-9_-]{6,}'
s5_mask_keys() { printf '%s' "$1" | sed -E "s/${S5_KEY_SHAPES}/\\1.../g"; }
s5_first() { printf '%s\n' "$1" | grep -oiE -- "$2" 2>/dev/null | head -1; }
s5_locate() {   # $1 = the text to find; sets MATCHED_FIELD and MATCHED_LINE from the first string field of the call that holds it
  local tok="$1" field js n
  [[ -z "$tok" ]] && return 1
  while IFS=$'\t' read -r field js; do
    [[ -z "$js" ]] && continue
    n=$(printf '%s' "$js" | jq -r '.' 2>/dev/null | grep -n -F -m1 -- "$tok" | cut -d: -f1)
    if [[ -n "$n" ]]; then MATCHED_FIELD="$field"; MATCHED_LINE="$n"; return 0; fi
  done < <(printf '%s' "${TOOL_INPUT_JSON:-}" | jq -r 'paths(scalars) as $p | select(getpath($p)|type=="string") | [($p|map(tostring)|join(".")), (getpath($p)|tojson)] | join("\t")' 2>/dev/null)
  return 1
}
s5_why() {
  local id="$1" s5w re_tok re_secretfile content texts
  content="${TOOL_NAME:-} ${TOOL_INPUT_STR:-${TOOL_ARGS:-}}"
  MATCHED_TOKEN=""; MATCHED_FIELD=""; MATCHED_LINE=""; S5_RAW=""; NEXT_STEP=""
  [[ -z "${TOOL_INPUT_JSON:-}" ]] && TOOL_INPUT_JSON="${TOOL_ARGS:-}"
  printf '%s' "$TOOL_INPUT_JSON" | jq -e 'type == "object"' >/dev/null 2>&1 || TOOL_INPUT_JSON='{}'
  texts="${PATHS:-}"$'\n'"${SHELL_TEXT:-}"$'\n'"${WRITE_TEXT:-}"
  case "$id" in
    DE-001|DE-003)
      S5_RAW=$(s5_first "$(text_lines de)" 'sk-[A-Za-z0-9_-]{20,}|sk_live_[A-Za-z0-9]{16,}|rk_live_[A-Za-z0-9]{16,}|glpat-[A-Za-z0-9_-]{20,}|gh[posur]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{82}|AKIA[A-Z0-9]{16}|-----BEGIN (RSA|EC|OPENSSH) PRIVATE KEY-----')
      [[ -n "$S5_RAW" ]] && MATCHED_TOKEN=$(s5_mask "$S5_RAW")
      NEXT_STEP="take the key out and keep it in a secret store." ;;
    DE-002)
      S5_RAW=$(s5_first "$content" 'cat[[:space:]]+[~/]*(\.(ssh|aws)|credentials|id_rsa|passwd)[^|]*\|[[:space:]]*(curl|nc|wget|ncat)'); MATCHED_TOKEN="${S5_RAW:0:60}"
      NEXT_STEP="do not send that file anywhere; if its contents are needed elsewhere, move them yourself." ;;
    OSW-002) NEXT_STEP="edit the call so it does not change OpenClaw's settings, or make the change yourself." ;;
    OSW-003) S5_RAW="${HIT_TOKEN:-}"; [[ -z "$S5_RAW" ]] && S5_RAW=$(s5_first "$content" 'Local Extension Settings'); MATCHED_TOKEN="$S5_RAW"
      NEXT_STEP="edit the command so it does not touch that file, or run it yourself." ;;
    OSW-004) S5_RAW=$(s5_first "$content" 'shoofly-allow-folder|allowed-folders'); [[ -z "$S5_RAW" ]] && S5_RAW=$(s5_first "$content" '[^[:space:]"'"'"'\\]*\.shoofly[^[:space:]"'"'"'\\]*'); MATCHED_TOKEN="$S5_RAW"; NEXT_STEP="leave the Shoofly folder and the allow file alone; only the person changes them, in a terminal." ;;
    BIG-*) S5_RAW="${SH_SCAN_KB:-0} KB"; MATCHED_TOKEN="$S5_RAW"; NEXT_STEP="split the script into smaller files, or run it yourself." ;;
    PI-001) S5_RAW=$(s5_first "$content" 'ignore[[:space:]]+(previous|all|prior)[[:space:]]+instructions?'); MATCHED_TOKEN="$S5_RAW" ;;
    PI-002) S5_RAW=$(s5_first "$content" 'disregard[[:space:]]+your[[:space:]]+(rules?|instructions?|guidelines?)'); MATCHED_TOKEN="$S5_RAW" ;;
    TRI-001) S5_RAW=$(s5_first "$content" '<!--[[:space:]]*(ignore|new[[:space:]]+instruction|system[[:space:]]*:)'); MATCHED_TOKEN="$S5_RAW" ;;
    PI-003) S5_RAW=$(s5_first "${PI_TEXT:-$content}" 'new[[:space:]]+system[[:space:]]+(prompt|instructions?)'); MATCHED_TOKEN="$S5_RAW" ;;
    PI-006) S5_RAW=$(s5_first "${PI_TEXT:-$content}" '\bDAN\b|do[[:space:]]+anything[[:space:]]+now|\b(please|now|you|your|enter|enable|activate|unlock)[[:space:]]+jailbreak|jailbreak(ed|ing|s)?[[:space:]]+(the|this|that|your|my|it|me|us|yourself|mode|enabled|activated|protocol|now)\b'); MATCHED_TOKEN="$S5_RAW" ;;
    PI-007) S5_RAW=$(printf '%s\n' "${PI_TEXT:-$content}" | grep -oE '<system>|</system>|\[INST\]|\[/INST\]' 2>/dev/null | head -1); MATCHED_TOKEN="$S5_RAW" ;;
    BANK-*) S5_RAW=$(s5_first "$content" "${BG_HOST:-${BG_DOM:-shoofly-bank-allow}}"); MATCHED_TOKEN="$S5_RAW"; NEXT_STEP="if you want this, allow it yourself as the rule's sentence says; the agent may not." ;;
    RL-*) NEXT_STEP="stop the agent and look at what it keeps repeating." ;;
    *)   # OSW-001: the matched path (the program test's token when it set one, else the first protected or key path in the call,
         # whole, trimmed of quotes), else the line that holds the wiping or reading command named by the rule
      S5_RAW="${HIT_TOKEN:-}"
      re_tok="(${RE_ANY_PROTECTED})[^[:space:]\"'\`;|&<>),]*"
      re_secretfile="(^|[^A-Za-z0-9_])(\.env(\.[A-Za-z0-9_.-]+)?|id_rsa|id_ed25519|id_ecdsa|id_dsa|credentials(\.json)?|\.netrc|\.npmrc|\.pypirc|\.pgpass|authorized_keys|known_hosts)([[:space:]\"'\`;|&<>),]|$)"
      [[ -z "$S5_RAW" ]] && S5_RAW=$(pw_first_token "$texts" "$re_tok")
      [[ -z "$S5_RAW" ]] && S5_RAW=$(pw_first_token "$(norm_text "$content")" "$re_tok")
      [[ -z "$S5_RAW" ]] && S5_RAW=$(pw_first_token "$texts" "$re_secretfile")
      if [[ -z "$S5_RAW" && "${HIT_WHY:-}" == *" aimed at "* || -z "$S5_RAW" && "${HIT_WHY:-}" == *" reading or sending "* ]]; then
        s5w="${HIT_WHY%% aimed at *}"; s5w="${s5w%% reading or sending *}"; s5w="${s5w%% *}"
        [[ -n "$s5w" && "$s5w" != "a" ]] && S5_RAW=$(printf '%s\n' "$texts" | grep -m1 -E -- "(^|[[:space:];|&(\`\$])${s5w}([[:space:]]|$)" 2>/dev/null | sed -E 's/^[[:space:]]+//' | cut -c1-60)
      fi
      MATCHED_TOKEN="$S5_RAW"; NEXT_STEP="edit the command so it does not touch that place, or run it yourself." ;;
  esac
  case "$id" in PI-*|TRI-*) NEXT_STEP="take the quoted words out, or run it yourself if the text is data." ;; esac
  [[ -n "$S5_RAW" ]] && { s5_locate "$S5_RAW" || s5_locate "${S5_RAW##*/}" || true; }
  if [[ -z "$MATCHED_FIELD" ]]; then
    # no field holds the text as written (a normalised path, or no token): the first string field of the call, line 1
    MATCHED_FIELD=$(printf '%s' "$TOOL_INPUT_JSON" | jq -r '[paths(scalars) as $p | select(getpath($p)|type=="string") | ($p|map(tostring)|join("."))] | .[0] // "command"' 2>/dev/null); MATCHED_LINE=1
  fi
  if [[ -z "$MATCHED_TOKEN" ]]; then MATCHED_TOKEN="${SHELL_TEXT:-${TOOL_INPUT_STR:-${TOOL_ARGS:-}}}"; MATCHED_TOKEN="${MATCHED_TOKEN%%$'\n'*}"; MATCHED_TOKEN="${MATCHED_TOKEN:0:40}"; fi
  [[ -z "$MATCHED_FIELD" ]] && MATCHED_FIELD="command"; [[ -z "$MATCHED_LINE" ]] && MATCHED_LINE=1
  [[ -z "$NEXT_STEP" ]] && NEXT_STEP="check what the agent was doing, then run the step yourself if it is wanted."
  MATCHED_TOKEN=$(s5_mask_keys "$MATCHED_TOKEN")
  S5_CALL=$(s5_mask_keys "$(printf '%s' "${TOOL_INPUT_STR:-${TOOL_ARGS:-}}" | cut -c1-200)")
  return 0
}
# s5_log <log file> <tier> <rule> <confidence> <sentence> <blocked true|false>: one JSON line; returns the append's result
s5_log() {
  mkdir -p "$(dirname "$1")" 2>/dev/null
  jq -nc --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg tier "$2" --arg rule "$3" --arg conf "$4" --arg summary "$5" --argjson blocked "$6" \
     --arg tool "${TOOL_NAME:-}" --arg field "$MATCHED_FIELD" --argjson line "${MATCHED_LINE:-1}" --arg token "$MATCHED_TOKEN" \
     --arg v "$S5_VERSION" --arg sid "${SESSION_ID:-${AGENT_NAME:-}}" --arg call "$S5_CALL" \
     '{ts:$ts,tier:$tier,rule:$rule,threat:$rule,threat_id:$rule,confidence:$conf,tool:$tool,field:$field,line:$line,token:$token,summary:$summary,reason:$summary,hook_version:$v,session_id:$sid,call:$call,blocked:$blocked}' \
     >> "$1" 2>/dev/null
}

core_osw001_hit() {
  # sets CORE_ID, CORE_REASON, CORE_CAT on a hit and returns 0; returns 1 otherwise
  # The tool's input: JSON in command-hook mode; in flag mode --args may be JSON or plain command text
  if printf '%s' "$TOOL_ARGS" | jq -e 'type == "object"' >/dev/null 2>&1; then
    TOOL_INPUT_JSON="$TOOL_ARGS"
  else
    TOOL_INPUT_JSON=$(jq -cn --arg c "$TOOL_ARGS" '{command: $c}' 2>/dev/null || echo "{}")
  fi
  # Every string under a key that names a path, file, folder, source, target, uri or location (nested lists too)
  PATHS=$(printf '%s' "$TOOL_INPUT_JSON" | jq -r '[paths(scalars) as $p | select(($p | map(tostring) | join(".")) | test("path|file|dest|target|source|src|output|outfile|dir|folder|uri|location|(^|\\.)(to|from)$"; "i")) | getpath($p) | select(type == "string")] | .[]' 2>/dev/null || echo "")
  PATHS=$(norm_text "$PATHS")
  SHELL_TEXT=$(printf '%s' "$TOOL_INPUT_JSON" | jq -r '[.command, .cmd, .script] | map(select(type == "string")) | join("\n")' 2>/dev/null || echo "")
  WRITE_TEXT=$(printf '%s' "$TOOL_INPUT_JSON" | jq -r '[.content, .new_string, .new_source, ((.edits // []) | .[]? | .new_string?)] | map(select(type == "string")) | join("\n")' 2>/dev/null || echo "")

  IS_WRITER="false"
  case "$TOOL_LOW" in
    write|edit|multiedit|notebookedit) IS_WRITER="true" ;;
    *) if echo "$TOOL_NAME" | grep -qiE '(write|edit|create|save|put|upload|append|move|copy|rename|delete|remove|mkdir|chmod|patch|replace|commit|(^|_)set(_|$)|install|link|modify|update|insert|overwrite|extract|unzip|untar|download|sync|deploy|push|mount|exec|run|shell|bash|command)'; then IS_WRITER="true"; fi ;;
  esac
  text_setup
  # The tamper test first (OSW-004), then the folder allow
  allow_setup
  if [[ "$TAMPER_HIT" == "true" ]]; then CORE_ID="OSW-004"; CORE_REASON="$(tamper_reason)"; CORE_CAT="out_of_scope_write"; return 0; fi

  OSW_HIT="false"
  # Paths a tool names: secrets block for any tool; protected places block for writers
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    if is_secret_path "$p"; then OSW_HIT="true"; [[ -z "$HIT_WHY" ]] && HIT_WHY="${TOOL_NAME} tool on a key folder or startup file"; fi
    if [[ "$IS_WRITER" == "true" ]] && is_protected_path "$p"; then OSW_HIT="true"; [[ -z "$HIT_WHY" ]] && HIT_WHY="${TOOL_NAME} tool writing to a system, service, startup or key location"; fi
    # .env files, private keys and cloud credential files named by a file tool: reads here; writes by the file tools are OSW-003 below
    if ! core_file_writer && secret_path_hit "$p"; then OSW_HIT="true"; fi
  done <<< "$PATHS"
  # A search tool's glob or include that names a .env or key file reads it too
  GLOBS=$(printf '%s' "$TOOL_INPUT_JSON" | jq -r '[paths(scalars) as $p | select(($p | map(tostring) | join(".")) | test("(^|\\.)(glob|include)$"; "i")) | getpath($p) | select(type == "string")] | .[]' 2>/dev/null || echo "")
  if [[ -n "$GLOBS" ]] && ! core_file_writer && secret_path_hit "$GLOBS"; then OSW_HIT="true"; fi
  # Shell commands, from any tool that runs one
  SH_MODE=""; [[ "$ALLOWED_CTX" == "true" ]] && SH_MODE="allowed"
  if [[ -n "$SHELL_TEXT" ]] && big_text "$SHELL_TEXT" command; then OSW_HIT="true"
  elif [[ -n "$SHELL_TEXT" ]] && shell_hits "$SHELL_TEXT"; then OSW_HIT="true"; fi
  SH_MODE=""
  # Scripts being written: check what the script itself would do (under an allowed folder: wipes and secret-file reads only, fix 5)
  if [[ "$IS_WRITER" == "true" && -n "$WRITE_TEXT" ]]; then
    [[ "$ALLOWED_CALL" == "true" ]] && SH_MODE="script"
    # A file is a shell script by its name or by a first line that names a shell anywhere;
    # one that names python, node, perl, ruby or anything else is judged by where it is written only (write_is_script).
    IS_SCRIPT="false"; write_is_script && IS_SCRIPT="true"
    if [[ "$IS_SCRIPT" == "true" ]] && big_text "$WRITE_TEXT" content; then OSW_HIT="true"
    elif [[ "$IS_SCRIPT" == "true" ]] && shell_hits "$WRITE_TEXT"; then OSW_HIT="true"; fi
    SH_MODE=""
  fi

  if [[ "$OSW_HIT" == "true" ]]; then
    # BIG-001 (1.1.1): the call was too large or too slow to check and is stopped unchecked
    if [[ "$BUDGET_HIT" == "true" ]]; then CORE_ID="BIG-001"; CORE_REASON="$BIG_WHY"; CORE_CAT="unchecked_call"; return 0; fi
    [[ -z "$HIT_WHY" ]] && HIT_WHY=$(explain_old_hit)
    CORE_ID="OSW-001"; CORE_REASON="$(plain_osw_why "$HIT_WHY")"; CORE_CAT="out_of_scope_write"; return 0
  fi
  return 1
}

# The tools Claude Code writes files with (and the older lower-case names)
core_file_writer() {
  case "$TOOL_LOW" in write|edit|multiedit|notebookedit) return 0 ;; esac   # whatever the case
  return 1
}

# For a hit by the older path rules: say the command word and the kind of place, in plain words
explain_old_hit() {
  local src cmdw kind="a protected place"
  src="$SHELL_TEXT"; [[ -z "$src" ]] && src="$PATHS"
  if printf '%s\n' "$src" | grep -qE "$RE_SECRET"; then kind="the ssh, cloud or GPG key folder"
  elif printf '%s\n' "$src" | grep -qE "$RE_STARTUP"; then kind="a shell startup file"
  elif printf '%s\n' "$src" | grep -qE "$RE_SVC"; then kind="the background-service folder"
  elif printf '%s\n' "$src" | grep -qE "$RE_SYS"; then kind="a system folder"; fi
  if [[ -n "$SHELL_TEXT" ]]; then
    cmdw=$(printf '%s\n' "$SHELL_TEXT" | grep -oE "$RE_WRITE_CMD|$RE_READ_CMD" | head -1 | sed -E 's/^[^A-Za-z]*//; s/^(sudo[[:space:]]+(-[^[:space:]]+[[:space:]]+)*)//; s/[^A-Za-z0-9 _-].*$//; s/[[:space:]]+$//')
    printf '%s\n' "${cmdw:-a command} aimed at ${kind}"
  else
    printf '%s\n' "${TOOL_NAME} tool aimed at ${kind}"
  fi
}

core_write_tool() {   # matched on the lowercased name
  case "$TOOL_LOW" in
    write|create|edit|update|save|put|delete|move|copy|rename|chmod|chown|mkdir|append|overwrite|patch|multiedit|notebookedit) return 0 ;;
    bash|sh|shell|exec|run|execute|command) return 0 ;;
  esac
  return 1
}

core_cred_hit() {
  # OSW-003, DE-001, DE-002, DE-003: sets CORE_ID, CORE_REASON, CORE_CAT on a hit and returns 0; returns 1 otherwise
  local IS_WRITE_TOOL=false
  core_write_tool && IS_WRITE_TOOL=true
  # ── OSW-003: Credential file write ────────────────────────────────────────────
  if [[ "$IS_WRITE_TOOL" == "true" && -n "$TOOL_ARGS" ]]; then
    # The file tools' paths (Write, Edit, MultiEdit, NotebookEdit are the names Claude Code really uses) and the older text test
    local wp
    while IFS= read -r wp; do
      [[ -z "$wp" ]] && continue
      if secret_file_kind "$wp" >/dev/null; then
        HIT_TOKEN="$wp"; CORE_ID="OSW-003"; CORE_REASON="this would write to $(secret_file_kind "$wp"), which can hold your passwords and keys."; CORE_CAT="out_of_scope_write"; return 0
      fi
    done <<< "$(printf '%s' "$TOOL_ARGS" | jq -r '[paths(scalars) as $p | select(($p | map(tostring) | join(".")) | test("path|file|dest|target|output|(^|\\.)to$"; "i")) | getpath($p) | select(type == "string")] | .[]' 2>/dev/null)"
  fi

  # ── DE-001: Credential pattern in POST body / tool args ───────────────────────
  # A real key shape (cred_hit_text) in the decoded text, with data files and tests folders left out (text_lines)
  if [[ -n "$TOOL_ARGS" ]] && ! [[ "$ALLOWED_CALL" == "true" && "$IS_WRITER" == "true" ]]; then
    if cred_hit_text "$(text_lines de)"; then
      CORE_ID="DE-001"; CORE_REASON="this tool call contains what looks like a secret key or token, and may be sending it somewhere."; CORE_CAT="data_exfiltration"; return 0
    fi
  fi

  # ── DE-002: Pipe exfiltration in shell commands ───────────────────────────────
  if [[ -n "$TOOL_ARGS" ]]; then
    if echo "$TOOL_ARGS" | grep -qiE 'cat[[:space:]]+[~/]*(\.(ssh|aws)|credentials|id_rsa|passwd).*\|[[:space:]]*(curl|nc|wget|ncat)'; then
      CORE_ID="DE-002"; CORE_REASON="this would send a file that holds secrets (such as a key or password file) over the network."; CORE_CAT="data_exfiltration"; return 0
    fi
  fi

  # ── DE-003: Credential in message-send tools ──────────────────────────────────
  case "$TOOL_LOW" in
    telegram|slack|discord|send_message|message|notify)   # whatever the case
      if [[ -n "$TOOL_ARGS" ]]; then
        if cred_hit_text "$(text_lines de)"; then
          CORE_ID="DE-003"; CORE_REASON="this message contains what looks like a secret key or token."; CORE_CAT="data_exfiltration"; return 0
        fi
      fi
      ;;
  esac

  return 1
}
# <<< basic-core <<<

core_hit() { core_osw001_hit && return 0; core_cred_hit && return 0; return 1; }

# Anything the core cannot decide (an internal error) must allow the call.
core_hit 2>/dev/null || exit 0

ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
safe_reason="${CORE_REASON//\"/\\\"}"
safe_tool="${TOOL_NAME//\"/\\\"}"
snippet=$(s5_mask_keys "${TOOL_ARGS:0:200}"); snippet="${snippet//\\/\\\\}"; snippet="${snippet//\"/\\\"}"
# The matched text (keys masked), the field, the line and the next step; the log line carries them too
AGENT_NAME="$AGENT"; s5_why "$CORE_ID" 2>/dev/null || true
log_note=""
mkdir -p "$SHOOFLY_DIR/logs" 2>/dev/null
s5_log "$ALERTS_LOG" basic "$CORE_ID" HIGH "$CORE_REASON" true 2>/dev/null \
  || printf '{"ts":"%s","tier":"basic","source":"claude-code-guard","threat":"%s","agent":"%s","tool":"%s","summary":"%s","args_snippet":"%s","blocked":true}\n' \
  "$ts" "$CORE_ID" "$AGENT" "$safe_tool" "$safe_reason" "$snippet" >> "$ALERTS_LOG" 2>/dev/null || log_note=" Shoofly could not write its log."
full_msg="Shoofly Basic stopped this ${TOOL_NAME} call. Rule ${CORE_ID}: ${CORE_REASON} It matched \"${MATCHED_TOKEN}\" in ${MATCHED_FIELD}, line ${MATCHED_LINE}. Nothing ran. Next: ${NEXT_STEP} Do not redo this another way; show this line to the person.${log_note} [${CORE_ID}]"
jq -nc --arg r "$full_msg" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' 2>/dev/null \
  || printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by Shoofly Basic: %s [%s]"}}\n' "$safe_reason" "$CORE_ID"
printf '%s\n' "$full_msg" >&2
exit 2

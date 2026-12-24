# shellcheck shell=bash
# lib-conduct.sh — shared by the conduct scripts; source it, do not run it.
# Bash 3.2: no associative arrays, no mapfile, no ${var,,}.

# Start time of a process. ps prints local time, so the writer and every reader
# of a pid file ("<pid> <start time>") pin TZ and locale.
conduct_lstart() {
  TZ=UTC0 LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null |
    sed 's/^[[:space:]]*//; s/[[:space:]]*$//' || true
}

# Print the PID in <pid-file> only while both it and its start time match.
conduct_live_pid() {
  local line="" pid="" recorded=""
  [[ -f "$1" ]] || return 1
  IFS= read -r line <"$1" || true
  read -r pid recorded <<<"$line"
  [[ "$pid" =~ ^[1-9][0-9]*$ && "$pid" -gt 1 && -n "$recorded" ]] || return 1
  [[ "$(conduct_lstart "$pid")" == "$recorded" ]] || return 1
  printf '%s' "$pid"
}

# frontmatter_value <file> <key|block.key>: first word of the value, unquoted.
frontmatter_value() {
  local file=$1 key=$2
  [[ -f "$file" && ! -L "$file" ]] || return 0
  awk -v key="$key" '
    { sub(/\r$/, "") }
    NR == 1 && /^---[[:space:]]*$/ { fm = 1; next }
    fm == 1 && /^---[[:space:]]*$/ { exit }
    fm != 1 { next }
    /^[^[:space:]#]/ { block = $0; sub(/:.*/, "", block) }
    {
      line = $0
      if (key ~ /\./) {
        split(key, part, ".")
        if (block != part[1] || line !~ "^[[:space:]]+" part[2] ":") next
        sub(/^[[:space:]]+/, "", line)
      } else if (index(line, key ":") != 1) next
      sub(/^[^:]*:[[:space:]]*/, "", line)
      gsub(/["'\'']/, "", line)
      sub(/[[:space:]].*$/, "", line)
      print line
      exit
    }
  ' "$file"
}

# The notes file that goes with a plan.
conduct_notes_of() {
  printf '%s.notes.md' "${1%.md}"
}

# SHA-256 of a regular file, or "none" when there is none. Fails for a symlink,
# an unreadable file or a missing hash tool.
conduct_file_sha() {
  local out
  [[ ! -L "$1" ]] || return 1
  if [[ ! -f "$1" ]]; then
    printf 'none'
    return 0
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    out=$(sha256sum <"$1") || return 1
  else
    out=$(shasum -a 256 <"$1") || return 1
  fi
  out=${out%% *}
  [[ "$out" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s' "$out"
}

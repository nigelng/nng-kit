#!/usr/bin/env bash
# relay-lib.sh — shared pure helpers for the relay plugin.
#
# Contract: pure functions only. No `set -e`, no top-level side effects, no
# `exit`. Safe to source into a SessionStart hook that must always exit 0.

# Extract one frontmatter value from between the first two `---` lines.
# Strips surrounding single or double quotes. Prints empty and returns 0 when
# the file or key is missing.
# Usage: relay_get_fm_value <file> <key>
relay_get_fm_value() {
  local file="$1" key="$2"
  [[ -f "$file" ]] || { printf ''; return 0; }
  awk -v key="$key" '
    BEGIN { in_fm = 0; fm_count = 0 }
    /^---[[:space:]]*$/ { fm_count++; in_fm = (fm_count == 1); next }
    fm_count >= 2 { exit }
    in_fm {
      pos = index($0, ":")
      if (pos == 0) next
      k = substr($0, 1, pos - 1)
      v = substr($0, pos + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      gsub(/^["'\'']|["'\'']$/, "", v)
      if (k == key) { print v; exit }
    }
  ' "$file" 2>/dev/null
  return 0
}

# Body text after the closing frontmatter `---`.
# Usage: relay_get_body <file>
relay_get_body() {
  local file="$1"
  [[ -f "$file" ]] || { printf ''; return 0; }
  awk '
    BEGIN { fm_count = 0 }
    /^---[[:space:]]*$/ && fm_count < 2 { fm_count++; next }
    fm_count >= 2 { print }
  ' "$file" 2>/dev/null
  return 0
}

# ISO-8601 timestamp → Unix seconds. Prints 0 on empty / unparseable input.
# Tries GNU date, then BSD date forms (with TZ=UTC for Z and normalized
# numeric offsets for %z, which rejects RFC 3339 colons on BSD).
# Usage: relay_iso_to_epoch <iso>
relay_iso_to_epoch() {
  local ts="$1" norm
  [[ "$ts" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2} ]] || {
    printf '0'
    return 0
  }
  if date -d "$ts" +%s 2>/dev/null; then
    return 0
  fi
  if [[ "$ts" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
    TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%SZ" "$ts" +%s 2>/dev/null || printf '0'
    return 0
  fi
  if [[ "$ts" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}):([0-9]{2})$ ]]; then
    norm="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
    date -j -f "%Y-%m-%dT%H:%M:%S%z" "$norm" +%s 2>/dev/null || printf '0'
    return 0
  fi
  date -j -f "%Y-%m-%dT%H:%M:%S%z" "$ts" +%s 2>/dev/null || printf '0'
  return 0
}

# Neutralise untrusted-source tag sequences so interpolated values cannot
# close or open the wrapper early. Case-insensitive; replaces `<` with `&lt;`
# only in `<untrusted-source` and `</untrusted-source` sequences.
# Usage: relay_neutralize_untrusted_tags <text>
# Prints the sanitised text on stdout.
relay_neutralize_untrusted_tags() {
  local text="${1-}"
  # Portable sed (BSD/GNU): spell out case folds; closing pattern first.
  printf '%s' "$text" | sed -E \
    -e 's#</[uU][nN][tT][rR][uU][sS][tT][eE][dD]-[sS][oO][uU][rR][cC][eE]#\&lt;/untrusted-source#g' \
    -e 's#<[uU][nN][tT][rR][uU][sS][tT][eE][dD]-[sS][oO][uU][rR][cC][eE]#\&lt;untrusted-source#g'
  return 0
}

# True (return 0) when sha looks like a hex object id safe for git args.
# Usage: relay_sha_ok <sha> → exit status only; no stdout.
relay_sha_ok() {
  local sha="${1-}"
  [[ "$sha" =~ ^[0-9a-fA-F]{4,40}$ ]]
}

# Branch slug for docs/relay/<slug>.md (legacy: docs/handoffs/<slug>.md).
# Optional arg: repo path (default: cwd). Detached HEAD → detached-<short-sha>.
# Usage: relay_branch_slug [repo]
relay_branch_slug() {
  local repo="${1:-.}"
  local branch short_sha slug

  if ! command -v git >/dev/null 2>&1; then
    printf ''
    return 0
  fi
  if ! git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
    printf ''
    return 0
  fi

  branch="$(git -C "$repo" branch --show-current 2>/dev/null || true)"
  if [[ -z "$branch" ]]; then
    short_sha="$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || true)"
    if [[ -z "$short_sha" ]]; then
      printf ''
      return 0
    fi
    printf 'detached-%s' "$short_sha"
    return 0
  fi

  # `/` → `--`, then any char outside [A-Za-z0-9._-] → `-`.
  slug="$(printf '%s' "$branch" | sed -e 's|/|--|g' -e 's/[^A-Za-z0-9._-]/-/g')"
  printf '%s' "$slug"
  return 0
}

# Resolve remote storage from the environment. No network.
# Prints backend<TAB>root<TAB>status.
# RELAY_ROOT wins; empty RELAY_BACKEND defaults to dropbox. dropbox and gdrive
# are on (for gdrive the root is a Drive folder id).
# Else RELAY_DROPBOX_ROOT → dropbox + deprecated-alias. Else off (repo-only).
# onedrive → not-implemented; any other name → unknown-backend. Both are
# repo-only: root is still printed, and the backend field names it.
# A tab or newline in root → invalid-root (repo-only): root prints empty so
# the line still splits into three fields.
# Usage: relay_resolve_remote
relay_resolve_remote() {
  local backend="" root="" status=""

  if [[ -n "${RELAY_ROOT:-}" ]]; then
    root="$RELAY_ROOT"
    backend="${RELAY_BACKEND:-}"
    if [[ -z "$backend" ]]; then
      backend="dropbox"
    fi
    if [[ "$backend" == "dropbox" || "$backend" == "gdrive" ]]; then
      status="on"
    elif [[ "$backend" == "onedrive" ]]; then
      status="not-implemented"
    else
      status="unknown-backend"
    fi
  elif [[ -n "${RELAY_DROPBOX_ROOT:-}" ]]; then
    backend="dropbox"
    root="$RELAY_DROPBOX_ROOT"
    status="deprecated-alias"
  else
    status="off"
  fi

  # A tab or newline in the root would break the TSV fields.
  if [[ "$root" == *[$'\t\n']* ]]; then
    root=""
    status="invalid-root"
  fi

  printf '%s\t%s\t%s\n' "$backend" "$root" "$status"
  return 0
}

# Load relay settings from an env-style file. Default path is
# ${XDG_CONFIG_HOME:-$HOME/.config}/relay/env. Missing or unreadable file is a
# silent no-op. Only RELAY_BACKEND, RELAY_ROOT and RELAY_DROPBOX_ROOT lines
# are honoured; the value is everything after the first `=` taken literally
# (no quote stripping, no expansion, never eval). Values containing a tab or CR
# are rejected. Each key is exported only when currently unset, so the process
# environment always wins. Every other line (comments, blanks, unknown keys,
# export-prefixed or quoted lines) is ignored.
# The per-key case arms mirror the inline snippet embedded in the skills'
# SKILL.md files — keep the two in sync (one rule, two spellings).
# Usage: relay_load_env_file [path]
relay_load_env_file() {
  local file="${1:-${XDG_CONFIG_HOME:-$HOME/.config}/relay/env}"
  [[ -f "$file" && -r "$file" ]] || return 0

  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      *"$(printf '\t')"*|*"$(printf '\r')"*) continue ;;
      RELAY_BACKEND=*) [ -n "${RELAY_BACKEND+x}" ] || export RELAY_BACKEND="${line#*=}" ;;
      RELAY_ROOT=*) [ -n "${RELAY_ROOT+x}" ] || export RELAY_ROOT="${line#*=}" ;;
      RELAY_DROPBOX_ROOT=*) [ -n "${RELAY_DROPBOX_ROOT+x}" ] || export RELAY_DROPBOX_ROOT="${line#*=}" ;;
    esac
  done < "$file"
  return 0
}

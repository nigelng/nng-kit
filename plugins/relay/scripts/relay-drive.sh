#!/usr/bin/env bash
# relay-drive.sh — Google Drive backend for relay, through the `gws` CLI.
# Run it (never source it). $RELAY_ROOT is the Drive *folder id* of the root.
#
#   relay-drive.sh check
#   relay-drive.sh ensure-folders
#   relay-drive.sh list pending|archive|locks
#   relay-drive.sh read pending|archive <name>
#   relay-drive.sh read-readme
#   relay-drive.sh create-pending <id>__<slug>.r<rev>.md <body-file>
#   relay-drive.sh create-lock <id>.lock|<id>.r<rev>.lock <one-line body>
#   relay-drive.sh move <pending-name> <archive-name>
#   relay-drive.sh delete archive|locks <name>
#   relay-drive.sh probe
#
# Exit: 0 done · 2 refused/usage · 3 CONFLICT (already claimed or present) ·
#       4 UNKNOWN (API or network error: do not guess) · 5 gws/jq/login missing.
#
# Why claims are atomic. Drive allows two files with the same name in a folder,
# so "create if the name is absent" cannot be a lock. A file *id* is unique, and
# creating with an id that is already used returns HTTP 409. create-pending
# therefore asks Drive for two unused ids and stores them on the pending file:
#   relayLock      id of the terminal lock (the same for every rev)
#   relayNextLock  id of this rev's edit lock
# Everyone who claims a handoff creates a file with the same id: one succeeds,
# the rest get 409. Names are for people and listings, never for the claim.
# Bash 3.2.
set -euo pipefail

FOLDER_MIME="application/vnd.google-apps.folder"
ID='[0-9]{8}T[0-9]{4}Z-[0-9a-z]{4}'
SLUG='[A-Za-z0-9._-]+'
PENDING_RE="^(${ID})__(${SLUG})\\.r([0-9]+)\\.md$"
ARCHIVE_RE="^(consumed|discarded|expired|superseded)-${ID}__${SLUG}\\.r[0-9]+\\.md$"
TERM_LOCK_RE="^(${ID})\\.lock$"
REV_LOCK_RE="^(${ID})\\.r([0-9]+)\\.lock$"

tmp=""
cleanup() { [[ -z "$tmp" ]] || rm -rf "$tmp"; }
trap cleanup EXIT

refuse() { echo "REFUSE: $*" >&2; exit 2; }
conflict() { echo "CONFLICT: $*" >&2; exit 3; }
unknown() { echo "UNKNOWN: $*" >&2; exit 4; }
unavailable() { echo "UNAVAILABLE: $*" >&2; exit 5; }
usage() { sed -n '5,14p' "$0" | sed 's/^# *//' >&2; exit 2; }

# gws <args…>: response body in $tmp/out. Returns 0, 3 for HTTP 409, else 4.
call() {
  local rc=0 code
  gws "$@" >"$tmp/out" 2>"$tmp/err" </dev/null || rc=$?
  [[ "$rc" -ne 0 ]] || return 0
  [[ "$rc" -ne 2 ]] || unavailable "gws is not logged in; run: gws auth login"
  code=$(jq -r '.error.code // empty' "$tmp/out" 2>/dev/null || true)
  [[ "$code" != 401 ]] || unavailable "gws login was rejected; run: gws auth login"
  [[ "$code" != 409 ]] || return 3
  return 4
}

api_error() {
  jq -r '.error.message // empty' "$tmp/out" 2>/dev/null | head -n 1 | cut -c1-200
}

must() { # <what> <gws args…>
  local what=$1
  shift
  call "$@" || unknown "$what failed: $(api_error)"
}

# Children of a folder as one JSON array of {id,name,mimeType,properties}.
children() { # <folder-id> <out-file>
  local folder=$1 dest=$2 token="" pages=0 params
  : >"$tmp/pages"
  while :; do
    params=$(jq -cn --arg q "'$folder' in parents and trashed = false" --arg t "$token" \
      '{q: $q, pageSize: 1000, spaces: "drive",
        fields: "nextPageToken,incompleteSearch,files(id,name,mimeType,properties)"}
       + (if $t == "" then {} else {pageToken: $t} end)')
    must "listing" drive files list --params "$params"
    jq -e '(.files | type) == "array" and ((.incompleteSearch // false) | not)' "$tmp/out" >/dev/null 2>&1 \
      || unknown "listing was incomplete"
    jq -c '.files' "$tmp/out" >>"$tmp/pages"
    token=$(jq -r '.nextPageToken // empty' "$tmp/out")
    [[ -n "$token" ]] || break
    pages=$((pages + 1))
    [[ "$pages" -lt 100 ]] || unknown "listing did not finish"
  done
  jq -s 'add // [] | unique_by(.id)' "$tmp/pages" >"$dest"
}

# Folder id of pending|archive|locks. Empty when absent; refuses duplicates.
find_role() { # <role>  (needs $tmp/root.json)
  local n
  n=$(jq --arg r "$1" --arg m "$FOLDER_MIME" '[.[] | select(.name == $r and .mimeType == $m)] | length' "$tmp/root.json")
  [[ "$n" -le 1 ]] || refuse "the root has $n folders named '$1'; merge them in Drive first"
  jq -r --arg r "$1" --arg m "$FOLDER_MIME" '.[] | select(.name == $r and .mimeType == $m) | .id' "$tmp/root.json"
}

role_id=""
need_role() {
  [[ -f "$tmp/root.json" ]] || children "$RELAY_ROOT" "$tmp/root.json"
  role_id=$(find_role "$1")
  [[ -n "$role_id" ]] || refuse "no '$1' folder under the root; run ensure-folders"
}

file_id=""
one_file() { # <list-json> <name>
  local n
  n=$(jq --arg n "$2" '[.[] | select(.name == $n)] | length' "$1")
  [[ "$n" -ne 0 ]] || refuse "not found: $2"
  [[ "$n" -eq 1 ]] || refuse "$n files are named $2; resolve this in Drive"
  file_id=$(jq -r --arg n "$2" '.[] | select(.name == $n) | .id' "$1")
}

print_media() { # <file-id>
  must "reading" drive files get --params "$(jq -cn --arg f "$1" '{fileId: $f, alt: "media"}')" --output "$tmp/media"
  if [[ -f "$tmp/media" ]]; then cat "$tmp/media"; else cat "$tmp/out"; fi
}

# create <metadata-json> <body-file under $tmp>. Returns call's status.
create() {
  call drive files create --params '{"fields":"id,name"}' --json "$1" \
    --upload "$2" --upload-content-type text/plain
}

cmd_check() {
  must "reading the root" drive files get \
    --params "$(jq -cn --arg f "$RELAY_ROOT" '{fileId: $f, fields: "id,mimeType,trashed"}')"
  jq -e --arg m "$FOLDER_MIME" '.mimeType == $m and ((.trashed // false) | not)' "$tmp/out" >/dev/null \
    || refuse "RELAY_ROOT is not a live Drive folder"
  echo "ok"
}

cmd_ensure_folders() {
  local role found
  cmd_check >/dev/null
  children "$RELAY_ROOT" "$tmp/root.json"
  for role in pending archive locks; do
    found=$(find_role "$role")
    if [[ -n "$found" ]]; then
      echo "exists $role"
    else
      must "creating $role" drive files create --params '{"fields":"id"}' \
        --json "$(jq -cn --arg n "$role" --arg p "$RELAY_ROOT" --arg m "$FOLDER_MIME" '{name: $n, parents: [$p], mimeType: $m}')"
      echo "created $role"
    fi
  done
}

cmd_list() {
  need_role "$1"
  children "$role_id" "$tmp/list.json"
  # Names are untrusted; JSON-quote any that could break the line format.
  jq -r '.[].name | if test("[[:cntrl:]]") then @json else . end' "$tmp/list.json" | LC_ALL=C sort
}

cmd_read() {
  local role=$1 name=$2
  if [[ "$role" == pending ]]; then
    [[ "$name" =~ $PENDING_RE ]] || refuse "bad pending name"
  else
    [[ "$name" =~ $ARCHIVE_RE ]] || refuse "bad archive name"
  fi
  need_role "$role"
  children "$role_id" "$tmp/list.json"
  one_file "$tmp/list.json" "$name"
  print_media "$file_id"
}

cmd_read_readme() {
  children "$RELAY_ROOT" "$tmp/root.json"
  one_file "$tmp/root.json" "README.md"
  print_media "$file_id"
}

# The one terminal lock id shared by an id's pending files; empty when none.
terminal_lock_id() { # <id>
  local ids
  ids=$(jq -r --arg p "$1__" '[.[] | select(.name | startswith($p)) | .properties.relayLock // "missing"] | unique | .[]' "$tmp/list.json")
  case "$ids" in
    "") return 0 ;;
    missing | *$'\n'*) refuse "pending files for $1 do not share one lock id; claim refused" ;;
  esac
  printf '%s' "$ids"
}

cmd_create_pending() {
  local name=$1 body=$2 id rev lock="" next ids
  [[ "$name" =~ $PENDING_RE ]] || refuse "bad pending name"
  id=${BASH_REMATCH[1]} rev=${BASH_REMATCH[3]}
  [[ -f "$body" ]] || refuse "body file not found"
  # gws refuses uploads from outside the working directory, and main cd's to $tmp.
  cp "$body" "$tmp/body"
  need_role pending
  children "$role_id" "$tmp/list.json"
  if jq -e --arg n "$name" 'any(.[]; .name == $n)' "$tmp/list.json" >/dev/null; then
    conflict "$name already exists"
  fi
  lock=$(terminal_lock_id "$id")
  if [[ -n "$lock" && "$rev" -le 1 ]]; then conflict "$id is already pending"; fi
  if [[ -z "$lock" && "$rev" -gt 1 ]]; then refuse "no earlier rev of $id is pending"; fi
  must "requesting ids" drive files generateIds --params '{"count":2,"space":"drive","type":"files"}'
  ids=$(jq -r '.ids // [] | if length == 2 then .[] else empty end' "$tmp/out")
  [[ -n "$ids" ]] || unknown "Drive returned no ids"
  next=${ids#*$'\n'}
  [[ -n "$lock" ]] || lock=${ids%%$'\n'*}
  create "$(jq -cn --arg n "$name" --arg p "$role_id" --arg l "$lock" --arg x "$next" \
    '{name: $n, parents: [$p], mimeType: "text/plain", properties: {relayLock: $l, relayNextLock: $x}}')" body \
    || unknown "creating $name failed: $(api_error)"
  echo "created $name"
}

cmd_create_lock() {
  local name=$1 body=$2 id rev="" lock pending_id rc=0
  if [[ "$name" =~ $TERM_LOCK_RE ]]; then
    id=${BASH_REMATCH[1]}
  elif [[ "$name" =~ $REV_LOCK_RE ]]; then
    id=${BASH_REMATCH[1]} rev=${BASH_REMATCH[2]}
  else
    refuse "bad lock name"
  fi
  [[ -n "$body" && "$body" != *$'\n'* ]] || refuse "lock body must be one line"
  need_role pending
  pending_id=$role_id
  need_role locks
  children "$pending_id" "$tmp/list.json"
  if [[ -z "$rev" ]]; then
    lock=$(terminal_lock_id "$id")
  else
    lock=$(jq -r --arg p "$id" --arg r "$rev" \
      '[.[] | select(.name | startswith($p + "__") and endswith(".r" + $r + ".md")) | .properties.relayNextLock // empty] | unique
       | if length == 1 then .[0] else empty end' "$tmp/list.json")
  fi
  if [[ -z "$lock" ]]; then
    # Nothing pending to claim: already handled if the lock is there.
    children "$role_id" "$tmp/list.json"
    if jq -e --arg n "$name" 'any(.[]; .name == $n)' "$tmp/list.json" >/dev/null; then
      conflict "$name already exists"
    fi
    unknown "no pending file for $name, and no lock; it may be moving"
  fi
  printf '%s\n' "$body" >"$tmp/lock"
  create "$(jq -cn --arg i "$lock" --arg n "$name" --arg p "$role_id" \
    '{id: $i, name: $n, parents: [$p], mimeType: "text/plain"}')" lock || rc=$?
  case "$rc" in
    0) ;;
    3) conflict "$name is already claimed" ;;
    *) unknown "creating $name failed: $(api_error)" ;;
  esac
  [[ "$(jq -r '.id // empty' "$tmp/out")" == "$lock" ]] || unknown "Drive did not confirm the lock id"
  echo "claimed $name"
}

cmd_move() {
  local from=$1 to=$2 src
  [[ "$from" =~ $PENDING_RE ]] || refuse "bad pending name"
  [[ "$to" =~ $ARCHIVE_RE && "${to#*-}" == "$from" ]] || refuse "archive name must be <state>-$from"
  need_role pending
  src=$role_id
  need_role archive
  children "$src" "$tmp/list.json"
  one_file "$tmp/list.json" "$from"
  must "moving" drive files update \
    --params "$(jq -cn --arg f "$file_id" --arg a "$role_id" --arg r "$src" '{fileId: $f, addParents: $a, removeParents: $r, fields: "id"}')" \
    --json "$(jq -cn --arg n "$to" '{name: $n}')"
  echo "moved $to"
}

cmd_delete() {
  local role=$1 name=$2
  if [[ "$role" == archive ]]; then
    [[ "$name" =~ $ARCHIVE_RE ]] || refuse "bad archive name"
  else
    [[ "$name" =~ $TERM_LOCK_RE || "$name" =~ $REV_LOCK_RE ]] || refuse "bad lock name"
  fi
  need_role "$role"
  children "$role_id" "$tmp/list.json"
  one_file "$tmp/list.json" "$name"
  trash "$file_id"
  echo "trashed $name"
}

trash() {
  must "trashing" drive files update --params "$(jq -cn --arg f "$1" '{fileId: $f, fields: "id"}')" --json '{"trashed":true}'
}

# One contender, in a background subshell with its own scratch directory.
probe_one() { # <dir> <metadata-json>
  local rc=0
  trap - EXIT
  mkdir "$1"
  cp "$tmp/lock" "$1/lock"
  cd "$1"
  tmp=$1
  create "$2" lock || rc=$?
  echo "$rc" >"$1/rc"
}

# Live proof of the claim: 8 parallel creates with one id, exactly one may win.
cmd_probe() {
  local id i won=0 lost=0 rc meta
  need_role locks
  must "requesting an id" drive files generateIds --params '{"count":1,"space":"drive","type":"files"}'
  id=$(jq -r '.ids[0] // empty' "$tmp/out")
  [[ -n "$id" ]] || unknown "Drive returned no id"
  echo probe >"$tmp/lock"
  meta=$(jq -cn --arg i "$id" --arg p "$role_id" '{id: $i, name: "relay-probe", parents: [$p], mimeType: "text/plain"}')
  for i in 1 2 3 4 5 6 7 8; do
    probe_one "$tmp/p$i" "$meta" &
  done
  wait
  for i in 1 2 3 4 5 6 7 8; do
    rc=$(cat "$tmp/p$i/rc" 2>/dev/null || echo 4)
    case "$rc" in
      0) won=$((won + 1)) ;;
      3) lost=$((lost + 1)) ;;
    esac
  done
  [[ "$won" -eq 0 ]] || trash "$id"
  echo "won=$won conflict=$lost other=$((8 - won - lost))"
  [[ "$won" -eq 1 && "$lost" -eq 7 ]] || unknown "probe was not conclusive; do not rely on claims"
  echo "ok: claims are atomic"
}

main() {
  local op=${1:-} body
  [[ $# -gt 0 ]] || usage
  shift
  case "$op:$#" in
    check:0 | ensure-folders:0 | read-readme:0 | probe:0 | list:1 | read:2 | create-pending:2 | create-lock:2 | move:2 | delete:2) ;;
    *) usage ;;
  esac
  case "$op:${1:-}" in
    list:pending | list:archive | list:locks | read:pending | read:archive | delete:archive | delete:locks) ;;
    list:* | read:* | delete:*) usage ;;
  esac
  command -v gws >/dev/null 2>&1 || unavailable "gws is not installed"
  command -v jq >/dev/null 2>&1 || unavailable "jq is not installed"
  [[ "${RELAY_ROOT:-}" =~ ^[A-Za-z0-9_-]{10,}$ ]] || refuse "RELAY_ROOT must be a Drive folder id, not a path or URL"
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/relay-drive.XXXXXX")
  tmp=$(cd "$tmp" && pwd -P)
  if [[ "$op" == create-pending ]]; then
    body=$2
    [[ "$body" == /* ]] || body="$PWD/$body"
    set -- "$1" "$body"
  fi
  cd "$tmp"
  case "$op" in
    check) cmd_check ;;
    ensure-folders) cmd_ensure_folders ;;
    list) cmd_list "$1" ;;
    read) cmd_read "$1" "$2" ;;
    read-readme) cmd_read_readme ;;
    create-pending) cmd_create_pending "$1" "$2" ;;
    create-lock) cmd_create_lock "$1" "$2" ;;
    move) cmd_move "$1" "$2" ;;
    delete) cmd_delete "$1" "$2" ;;
    probe) cmd_probe ;;
  esac
}

main "$@"

#!/usr/bin/env bash
# drive-backend.sh — relay-drive.sh against a fake `gws` that behaves like
# Drive: duplicate names allowed, a reused file id answers 409. No network.
set -uo pipefail

SUT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/relay-drive.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/drive-backend.XXXXXX")
trap 'rm -rf "$work"' EXIT
export DB="$work/db"
export RELAY_ROOT="rootfolder0001"
mkdir -p "$work/bin" "$work/cwd"
n=0
fails=0
rc=0

# One file per Drive object: $DB/<id>.json, body in $DB/<id>.body.
cat >"$work/bin/gws" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
err() { jq -n --argjson c "$1" --arg m "$2" '{error: {code: $c, message: $m}}'; exit "${3:-1}"; }
[[ ! -f "$DB/.offline" ]] || err 503 "backend error"
[[ ! -f "$DB/.noauth" ]] || err 401 "no credentials" 2
[[ "$1 $2" == "drive files" ]] || exit 3
m=$3; shift 3
params='{}' json='{}' upload="" output=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --params) params=$2 ;; --json) json=$2 ;; --upload) upload=$2 ;; --output) output=$2 ;;
    --upload-content-type) ;; *) exit 3 ;;
  esac
  shift 2
done
new_id() { echo "gen$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"; }
p() { jq -r --arg k "$1" '.[$k] // empty' <<<"$params"; }
case "$m" in
  generateIds)
    c=$(p count); for ((i = 0; i < c; i++)); do new_id; done | jq -R . | jq -s '{ids: .}' ;;
  create)
    id=$(jq -r '.id // empty' <<<"$json"); [[ -n "$id" ]] || id=$(new_id)
    [[ -z "$upload" || -f "$upload" ]] || exit 3
    [[ "$upload" != /* ]] || exit 3
    mkdir "$DB/$id.taken" 2>/dev/null || err 409 "A file already exists with the provided ID."
    [[ -z "$upload" ]] || cp "$upload" "$DB/$id.body"
    jq -c --arg i "$id" '. + {id: $i, trashed: false}' <<<"$json" >"$DB/$id.tmp"
    mv "$DB/$id.tmp" "$DB/$id.json"
    jq -n --arg i "$id" '{id: $i}' ;;
  list)
    f=$(p q | sed "s/^'\([^']*\)'.*/\1/")
    all=$(cat "$DB"/*.json | jq -cs --arg f "$f" '[.[] | select(.trashed | not) | select((.parents // []) | index($f))] | sort_by(.id)')
    # Page size 2, so every listing with more files must follow the token.
    o=$(p pageToken); o=${o:-0}
    jq -c --argjson o "$o" '{files: .[$o:$o + 2]} + (if length > $o + 2 then {nextPageToken: ($o + 2 | tostring)} else {} end)' <<<"$all" ;;
  get)
    id=$(p fileId); [[ -f "$DB/$id.json" ]] || err 404 "File not found"
    if [[ "$(p alt)" == media ]]; then cp "$DB/$id.body" "$output"; else cat "$DB/$id.json"; fi ;;
  update)
    id=$(p fileId); [[ -f "$DB/$id.json" ]] || err 404 "File not found"
    jq -c --argjson j "$json" --arg a "$(p addParents)" '. + $j | if $a != "" then .parents = [$a] else . end' "$DB/$id.json" >"$DB/$id.tmp"
    mv "$DB/$id.tmp" "$DB/$id.json"; jq -n --arg i "$id" '{id: $i}' ;;
  *) exit 3 ;;
esac
EOF
chmod +x "$work/bin/gws"

reset() {
  rm -rf "$DB"
  mkdir -p "$DB"
  echo '{"id":"rootfolder0001","name":"Relay","mimeType":"application/vnd.google-apps.folder","trashed":false}' >"$DB/rootfolder0001.json"
  drive ensure-folders
}
drive() {
  rc=0
  (cd "$work/cwd" && PATH="$work/bin:$PATH" bash "$SUT" "$@") >"$work/out" 2>"$work/err" || rc=$?
}
t() { # <desc> <expected rc> [text expected in stdout+stderr]
  n=$((n + 1))
  if [[ "$rc" -eq "$2" ]] && cat "$work/out" "$work/err" | grep -qF -- "${3:-}"; then
    echo "ok $n - $1"
  else
    echo "not ok $n - $1 (rc=$rc)"
    cat "$work/err" "$work/out" | sed 's/^/  # /' | head -n 6
    fails=$((fails + 1))
  fi
}
same() { # <desc> <expected> <got>
  n=$((n + 1))
  if [[ "$2" == "$3" ]]; then
    echo "ok $n - $1"
  else
    echo "not ok $n - $1 (expected '$2' got '$3')"
    fails=$((fails + 1))
  fi
}

A=20261101T1200Z-a1b2
B=20261102T1200Z-c3d4
C=20261103T1200Z-e5f6
# shellcheck disable=SC2016 # literal $HOME: the body must survive unexpanded
printf -- '---\nid: %s\n---\nbody "q" $HOME\n' "$A" >"$work/cwd/body.md"

reset
t "ensure-folders creates the three folders" 0 "created locks"
drive ensure-folders
t "ensure-folders is idempotent" 0 "exists pending"
drive check
t "check passes on a live folder" 0 ok

drive create-pending "${A}__impl-x.r1.md" body.md
t "create-pending accepts a relative body path" 0 created
drive create-pending "${A}__impl-x.r1.md" body.md
t "the same pending name conflicts" 3 CONFLICT
drive read pending "${A}__impl-x.r1.md"
same "read returns the exact body" "$(cat "$work/cwd/body.md")" "$(cat "$work/out")"
drive create-pending "${B}__two.r1.md" body.md
drive create-pending "${C}__three.r1.md" body.md
drive list pending
same "list follows every page" 3 "$(grep -c . "$work/out")"

# Concurrent claims: exactly one of 6 wins.
for i in 1 2 3 4 5 6; do
  (
    r=0
    PATH="$work/bin:$PATH" bash "$SUT" create-lock "$A.lock" "consumed code now" >/dev/null 2>&1 || r=$?
    echo "$r" >"$work/claim.$i"
  ) &
done
wait
same "one claim wins, five conflict" "1 0,5 3" "$(cat "$work"/claim.* | sort | uniq -c | awk '{print $1, $2}' | paste -sd, -)"

drive move "${A}__impl-x.r1.md" "consumed-${A}__impl-x.r1.md"
t "move archives the pending file" 0 moved
drive create-lock "$A.lock" "discarded code now"
t "a late claim after the move still conflicts" 3 CONFLICT
drive list archive
t "the archive lists the moved file" 0 "consumed-${A}__impl-x.r1.md"

# Edit: rev lock, next rev, and a terminal claim racing through either rev.
drive create-lock "$B.r1.lock" "edit code now"
t "rev lock is taken" 0 claimed
drive create-lock "$B.r1.lock" "edit code now"
t "a second editor conflicts" 3 CONFLICT
drive create-pending "${B}__two.r2.md" body.md
t "the next rev is created" 0 created
same "both revs share one terminal lock id" 1 "$(cat "$DB"/*.json | jq -r --arg b "$B" 'select(.name | startswith($b + "__")) | .properties.relayLock' | sort -u | grep -c .)"
drive create-lock "$B.r2.lock" "edit code now"
t "rev 2 has its own edit lock" 0 claimed
drive create-lock "$B.lock" "consumed code now"
t "the terminal lock is still free after an edit" 0 claimed
drive create-lock "$B.lock" "consumed chat now"
t "and can be taken only once" 3 CONFLICT

drive delete locks "$B.lock"
t "delete trashes a lock" 0 trashed
drive list locks
same "a trashed lock is not listed" 0 "$(grep -c "^$B.lock$" "$work/out")"
drive create-lock "$B.lock" "consumed code now"
t "a trashed lock still blocks a claim" 3 CONFLICT

drive create-lock "20260101T0000Z-zzzz.lock" "consumed code now"
t "nothing pending and no lock is unknown, not a win" 4 UNKNOWN
drive create-pending "20260101T0000Z-zzzz__x.r2.md" body.md
t "a later rev without an earlier one is refused" 2 REFUSE

# A pending file added by hand has no lock id.
jq -cn --arg n "20260201T0000Z-yyyy__x.r1.md" --arg p "$(cat "$DB"/*.json | jq -r 'select(.name == "pending") | .id')" \
  '{id: "handmade01", name: $n, parents: [$p], trashed: false}' >"$DB/handmade01.json"
drive create-lock "20260201T0000Z-yyyy.lock" "consumed code now"
t "a pending file without a lock id cannot be claimed" 2 REFUSE

drive probe
t "probe sees one winner" 0 "won=1 conflict=7 other=0"

touch "$DB/.offline"
drive create-lock "$C.lock" "consumed code now"
t "an API error is unknown, never a claim" 4 UNKNOWN
drive list pending
t "an unfinished listing is unknown" 4 UNKNOWN
rm "$DB/.offline"
touch "$DB/.noauth"
drive list pending
t "no login is unavailable" 5 "gws auth login"
rm "$DB/.noauth"

for bad in "../x" "$A.lock/../y" "$A.r1.lock;rm"; do
  drive create-lock "$bad" "consumed code now"
  t "bad lock name refused: $bad" 2 REFUSE
done
drive move "${C}__three.r1.md" "consumed-${A}__other.r1.md"
t "move must keep the name" 2 REFUSE
drive create-lock "$C.lock" $'two\nlines'
t "multi-line lock body refused" 2 REFUSE
drive frob
t "unknown operation" 2 "relay-drive.sh"
RELAY_ROOT="/some/path" drive list pending
t "a path as root is refused" 2 "folder id"

echo '{"id":"dup0000001","name":"locks","parents":["rootfolder0001"],"mimeType":"application/vnd.google-apps.folder","trashed":false}' >"$DB/dup0000001.json"
drive create-lock "$C.lock" "consumed code now"
t "two folders named locks are refused" 2 "folders named"
drive ensure-folders
t "ensure-folders refuses duplicates instead of adding one" 2 "folders named"

rc=0
PATH="/usr/bin:/bin" bash "$SUT" check >"$work/out" 2>"$work/err" || rc=$?
t "missing gws is unavailable" 5 "not installed"

echo "1..$n"
[[ "$fails" -eq 0 ]] || { echo "FAILED $fails"; exit 1; }

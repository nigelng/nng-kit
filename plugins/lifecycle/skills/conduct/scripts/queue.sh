#!/usr/bin/env bash
# queue.sh — run approved unattended /conduct plans one after another.
# Bash 3.2: no associative arrays, no mapfile, no ${var,,}.
# A queued plan runs only as added: add stores a SHA-256 of the plan and its
# notes, and the copies in the new worktree must match before the launch.
#
# usage:
#   queue.sh add <plan> [--finish pr|push|commit] [--plan keep|drop] [--start]
#   queue.sh run
#   queue.sh list [--all]
#   queue.sh cancel <id> | --all
#
# State: ${XDG_STATE_HOME:-$HOME/.local/state}/nng-kit/queue/ holds one JSON file
# per item (items/<id>.json), create-<id>.out, paused, runner.pid, runner.log
# and last-run.json.
# Locks are kernel flocks taken through perl on inherited descriptors (8 items,
# 9 runner, 6 step), so a dead process leaves none behind. Every child closes 8
# and 9. The create and launch children keep 6, so recovery and cancel can wait
# for one that outlived a killed runner; launch.sh closes it for its watcher and
# worktree.sh for its git commands. Waiting for 6 has a deadline: the runner then
# pauses with the item recoverable, and cancel refuses.
#
# exit: 0 ok; 2 usage; 3 REFUSE (stderr prefix "REFUSE: ")
#
# Test seams (not for normal use):
#   NNG_KIT_QUEUE_POLL_SECONDS         worker poll interval (default 10)
#   NNG_KIT_QUEUE_FETCH_RETRY_SECONDS  delay between fetch retries (default 30)
#   NNG_KIT_QUEUE_STEP_TIMEOUT_SECONDS wait for the step lock (default 600)
#   NNG_KIT_QUEUE_PROBE_DELAY_SECONDS  hold the runner lock this long in a probe
#   NNG_KIT_QUEUE_OSASCRIPT            osascript path; empty means absent
#   NNG_KIT_QUEUE_CAFFEINATE           caffeinate path; empty means absent
set -euo pipefail
export LC_ALL=C
# Queue state stays private; in_repo gives children the caller's umask back.
CALLER_UMASK=$(umask)
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# Logical path, so a detached runner and printed commands keep a stable path.
LOGICAL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$LOGICAL_DIR/queue.sh"
WORKTREE_SH="$SCRIPT_DIR/worktree.sh"
LAUNCH_SH="$SCRIPT_DIR/launch.sh"
STATUS_SH="$SCRIPT_DIR/status.sh"
PLAN_STATUS_SH="$SCRIPT_DIR/../../execute-plan/scripts/plan-status.sh"
# shellcheck source=/dev/null
. "$SCRIPT_DIR/lib-conduct.sh"
TIERS_SH="$SCRIPT_DIR/../../execute-plan/scripts/tiers.sh"

ID_RE='^[0-9]{8}T[0-9]{6}Z-[a-z0-9-]+$'
FETCH_RETRIES=5
SHOW_FINISHED=10

QDIR=""
ITEMS=""
ERR=""
POLL=10
FETCH_DELAY=30
STEP_TIMEOUT=600
STEP_BUSY="step lock still held by a create or launch from an earlier runner"
PROBE_DELAY=""

# Fields of the item read by load_item.
I_ID="" I_REPO="" I_PLAN="" I_FINISH="" I_PMODE="" I_STATE=""
I_RUN="" I_CANCEL="" I_BATCH="" I_PR="" I_REASON="" I_CREATE_AT="" I_DISCARD=""
I_PSHA="" I_NSHA=""
# Set by hash_plan.
H_PLAN="" H_NOTES=""
# Set by item_run: the run of a running item, and whether this queue made it.
ITEM_RUN="" OURS=1
# Set by find_run.
WT_STATE="" WT_PR="" WT_PATH=""
# Runner state.
BATCH=""
PAUSE=""
FAILS=0
RUNNER_DONE=0
NOTICE_REPO=""
CAFFEINATE_PID=""
NOTE=""
# Handed between runner steps; empty means the item is settled or the run ended.
NEXT_ID="" RUN_ID="" RUN_WT="" LAUNCHED="" CLAIMED=""
# Set by add.
ROOT="" PLAN_REL="" NEW_ID=""

usage() {
  echo "usage: queue.sh add <plan> [--finish pr|push|commit] [--plan keep|drop] [--start]" >&2
  echo "       queue.sh run" >&2
  echo "       queue.sh list [--all]" >&2
  echo "       queue.sh cancel <id> | --all" >&2
  exit 2
}

refuse() {
  [[ -z "$ERR" ]] || rm -f "$ERR"
  echo "REFUSE: $1" >&2
  exit 3
}

log() {
  printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1"
}

# Strip control characters; plan, repo and reason text is untrusted.
clean() {
  printf '%s' "$1" | tr -d '[:cntrl:]'
}

seconds_or_refuse() {
  [[ "$2" =~ ^[0-9]+(\.[0-9]+)?$ && "$2" =~ [1-9] ]] || refuse "invalid $1='$2'"
  printf '%s' "$2"
}

init_state() {
  command -v jq >/dev/null 2>&1 || refuse "jq not found on PATH"
  command -v perl >/dev/null 2>&1 || refuse "perl not found on PATH"
  local state_home="${XDG_STATE_HOME:-${HOME:-}/.local/state}"
  [[ "$state_home" == /* ]] || refuse "state directory is not absolute: $state_home"
  QDIR="$state_home/nng-kit/queue"
  ITEMS="$QDIR/items"
  ERR="$QDIR/err.$$"
  { mkdir -p "$ITEMS" && : >>"$QDIR/item.lock" && : >>"$QDIR/runner.lock" &&
    : >>"$QDIR/step.lock"; } ||
    refuse "cannot create queue state: $QDIR"
  POLL=$(seconds_or_refuse NNG_KIT_QUEUE_POLL_SECONDS "${NNG_KIT_QUEUE_POLL_SECONDS:-10}")
  FETCH_DELAY=$(seconds_or_refuse NNG_KIT_QUEUE_FETCH_RETRY_SECONDS "${NNG_KIT_QUEUE_FETCH_RETRY_SECONDS:-30}")
  STEP_TIMEOUT=$(seconds_or_refuse NNG_KIT_QUEUE_STEP_TIMEOUT_SECONDS "${NNG_KIT_QUEUE_STEP_TIMEOUT_SECONDS:-600}")
  if [[ -n "${NNG_KIT_QUEUE_PROBE_DELAY_SECONDS:-}" ]]; then
    PROBE_DELAY=$(seconds_or_refuse NNG_KIT_QUEUE_PROBE_DELAY_SECONDS "$NNG_KIT_QUEUE_PROBE_DELAY_SECONDS")
  fi
}

# Path of an optional macOS tool; an override that is set but empty means absent.
find_tool() {
  local name=$1 var=$2 path
  if [[ -n "${!var+set}" ]]; then
    path=${!var}
    [[ -z "$path" || ("$path" == /* && -x "$path") ]] || {
      echo "WARN: $var is not an absolute executable path: $path" >&2
      return 0
    }
  else
    path=$(command -v "$name" 2>/dev/null || true)
  fi
  printf '%s' "$path"
}

# --- locks -------------------------------------------------------------------

lock_items() {
  exec 8>>"$QDIR/item.lock"
  perl -MFcntl=:flock -e 'open(my $h, ">&=", $ARGV[0]) or exit 2; flock($h, LOCK_EX) or exit 1' 8 9>&- ||
    refuse "cannot lock the queue"
}

unlock_items() {
  exec 8>&-
}

# Never blocks. Call only while holding the item lock.
try_runner_lock() {
  exec 9>>"$QDIR/runner.lock"
  if perl -MFcntl=:flock -e 'open(my $h, ">&=", $ARGV[0]) or exit 2; flock($h, LOCK_EX|LOCK_NB) or exit 1' 9 8>&-; then
    return 0
  fi
  exec 9>&-
  return 1
}

release_runner_lock() {
  exec 9>&-
}

# Held on fd 6 around the create and launch children only. Never take it while
# holding the item lock: it can block for as long as a fetch. Returns 1 when the
# lock is still held at the deadline.
lock_step() {
  exec 6>>"$QDIR/step.lock"
  if perl -MFcntl=:flock -MTime::HiRes=time,sleep -e 'open(my $h, ">&=", $ARGV[0]) or exit 2;
    my $end = time + $ARGV[1];
    until (flock($h, LOCK_EX|LOCK_NB)) { exit 1 if time >= $end; sleep 0.1 }' 6 "$STEP_TIMEOUT" 8>&- 9>&-; then
    return 0
  fi
  unlock_step
  return 1
}

unlock_step() {
  exec 6>&-
}

# Wait for a create or launch left behind by a killed runner.
wait_for_step() {
  lock_step || return 1
  unlock_step
}

# Call only while holding the item lock.
runner_alive() {
  try_runner_lock || return 0
  [[ -z "$PROBE_DELAY" ]] || sleep "$PROBE_DELAY" 8>&- 9>&-
  release_runner_lock
  return 1
}

# --- items -------------------------------------------------------------------

plan_rel_ok() {
  case "$1" in
    *[[:cntrl:][:space:]]*) return 1 ;;
    */ | *//*) return 1 ;;
    docs/plans/?*) ;;
    *) return 1 ;;
  esac
  case "/$1/" in
    */../* | */./*) return 1 ;;
  esac
}

item_fields_ok() {
  [[ "$I_ID" == "$1" && "$I_ID" =~ $ID_RE && "$I_REPO" == /* ]] || return 1
  [[ -z "$I_RUN" || "$I_RUN" =~ $ID_RE ]] || return 1
  [[ -z "$I_CREATE_AT" || "$I_CREATE_AT" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || return 1
  plan_rel_ok "$I_PLAN" || return 1
  case "$I_FINISH" in pr | push | commit) ;; *) return 1 ;; esac
  case "$I_PMODE" in keep | drop) ;; *) return 1 ;; esac
  case "$I_STATE" in queued | running | done | failed | cancelled) ;; *) return 1 ;; esac
}

item_hashes_ok() {
  [[ "$I_PSHA" =~ ^[0-9a-f]{64}$ && "$I_NSHA" =~ ^([0-9a-f]{64}|none)$ ]]
}

# Item files are read back as untrusted data. Returns 1 for a malformed one.
load_item() {
  local file="$ITEMS/$1.json" out end=""
  [[ -f "$file" && ! -L "$file" ]] || return 1
  out=$(jq -r '
    def strict: if type != "string" or test("[[:cntrl:]]") then error("bad") else . end;
    def shown: if type == "string" then gsub("[[:cntrl:]]"; "") else "" end;
    (.id | strict), (.repo | strict), (.plan | strict), (.finish | strict),
    (.plan_mode | strict), (.state | strict), (.run_id // "" | strict),
    (.cancel_requested | if type == "boolean" then tostring else error("bad") end),
    (.batch // "" | strict), (.pr_url | shown), (.reason | shown),
    (.create_at // "" | strict), (.discard == true | tostring),
    (.plan_sha256 | strict), (.notes_sha256 | strict), "end"
  ' "$file" 2>/dev/null) || return 1
  {
    IFS= read -r I_ID && IFS= read -r I_REPO && IFS= read -r I_PLAN &&
      IFS= read -r I_FINISH && IFS= read -r I_PMODE && IFS= read -r I_STATE &&
      IFS= read -r I_RUN && IFS= read -r I_CANCEL && IFS= read -r I_BATCH &&
      IFS= read -r I_PR && IFS= read -r I_REASON && IFS= read -r I_CREATE_AT &&
      IFS= read -r I_DISCARD && IFS= read -r I_PSHA && IFS= read -r I_NSHA &&
      IFS= read -r end
  } <<<"$out" || return 1
  [[ "$end" == "end" ]] || return 1
  item_fields_ok "$1" && item_hashes_ok
}

# Ids in first-in, first-out order (they start with a UTC timestamp).
item_ids() {
  local f
  for f in "$ITEMS"/*.json; do
    [[ -e "$f" ]] || continue
    f=${f##*/}
    printf '%s\n' "${f%.json}"
  done
}

ids_in_state() {
  local want=$1 id
  while IFS= read -r id; do
    load_item "$id" || continue
    [[ "$I_STATE" != "$want" ]] || printf '%s\n' "$id"
  done < <(item_ids)
}

write_atomic() {
  local file=$1 tmp="$1.tmp.$$"
  cat >"$tmp" && [[ -s "$tmp" ]] && mv -f "$tmp" "$file"
}

# update_item <id> <jq args and filter...>. Call only while holding the item lock.
update_item() {
  local file="$ITEMS/$1.json" out
  shift
  out=$(jq "$@" "$file") || return 1
  printf '%s\n' "$out" | write_atomic "$file"
}

cancel_flag() {
  load_item "$1" && [[ "$I_CANCEL" == "true" ]]
}

# finish_item <id> <done|failed|cancelled> [reason] [pr_url] [note]
# A requested cancel always wins. Only a running item is settled.
finish_item() {
  local id=$1 final
  lock_items
  # shellcheck disable=SC2016 # jq program
  update_item "$id" \
    --arg s "$2" --arg r "$(clean "${3:-}")" --arg p "$(clean "${4:-}")" \
    --arg n "${5:-}" --arg b "$BATCH" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    if .state != "running" then . else
      (if .cancel_requested then "cancelled" else $s end) as $final
      | .state = $final
      | .reason = ([if $final == "cancelled" then "cancelled" else $r end, $n]
                   | map(select(. != "")) | join("; "))
      | .pr_url = $p | .finished_at = $at
      | if $b == "" then . else .batch = $b end
    end'
  final=$(jq -r '.state' "$ITEMS/$id.json")
  rm -f "$QDIR/create-$id.out"
  unlock_items
  log "item $id: $final"
  case "$final" in
    done) FAILS=0 ;;
    failed) FAILS=$((FAILS + 1)) ;;
  esac
}

# Return an item that never ran to the queue, unless it was cancelled.
requeue_item() {
  lock_items
  # shellcheck disable=SC2016 # jq program
  update_item "$1" --arg r "$(clean "${2:-}")" '
    if .state != "running" then . else
      (if .cancel_requested then .state = "cancelled" | .reason = "cancelled"
       else .state = "queued" | .reason = $r end)
      | .run_id = "" | .create_at = "" | del(.discard)
    end'
  rm -f "$QDIR/create-$1.out"
  unlock_items
  log "item $1: returned to the queue"
}

# Stamp the item just before create: an older run id cannot be its run.
stamp_create() {
  lock_items
  # shellcheck disable=SC2016 # jq program
  update_item "$1" --arg t "$(date -u +%Y%m%dT%H%M%SZ)" '.create_at = $t'
  unlock_items
}

save_run() {
  lock_items
  # shellcheck disable=SC2016 # jq program
  update_item "$1" --arg r "$2" '.run_id = $r'
  unlock_items
}

# Record, before removing an unlaunched worktree, that the item goes back to the
# queue: a runner killed in between must not read the missing worktree as failed.
mark_discard() {
  lock_items
  update_item "$1" '.discard = true'
  unlock_items
}

# --- repo, plan and worktree -------------------------------------------------

# Run a command from a repo root without the item and runner locks, with the
# caller's umask: it, or a worker it starts, writes in the repo. It replaces
# nothing in the caller only when used inside $( ) or ( ).
in_repo() {
  exec 8>&- 9>&-
  umask "$CALLER_UMASK"
  cd -- "$1" || exit 70
  shift
  "$@"
}

repo_ok() {
  local top
  [[ -d "$1" ]] || return 1
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 1
  top=$(cd -P -- "$top" 2>/dev/null && pwd -P) || return 1
  [[ "$top" == "$1" ]]
}

# Sets WT_*; returns 1 when the worktree is gone, 2 when it cannot be listed.
find_run() {
  local repo=$1 run=$2 out line
  out=$(in_repo "$repo" bash "$WORKTREE_SH" list 2>/dev/null) || return 2
  while IFS= read -r line; do
    [[ "$line" == "run_id=$run state="* ]] || continue
    WT_STATE=${line#* state=}
    WT_STATE=${WT_STATE%% *}
    WT_PR=${line#* pr_url=}
    WT_PR=${WT_PR%% worktree=*}
    [[ "$WT_PR" != "none" ]] || WT_PR=""
    WT_PATH=${line##* worktree=}
    [[ "$WT_PATH" == *"-conduct-$run" ]] || return 1
    return 0
  done <<<"$out"
  return 1
}

never_launched() {
  [[ "$WT_STATE" == "created" && ! -e "$WT_PATH/.claude/tmp/conduct-$1.log" ]]
}

# Sets H_PLAN and H_NOTES from the plan and notes under <root>.
hash_plan() {
  H_PLAN=$(conduct_file_sha "$1/$2") && H_NOTES=$(conduct_file_sha "$1/$(conduct_notes_of "$2")") &&
    [[ "$H_PLAN" != "none" ]]
}

# True when the worktree copies, which are what runs, are the files queued.
same_as_queued() {
  hash_plan "$1" "$I_PLAN" && [[ "$H_PLAN" == "$I_PSHA" && "$H_NOTES" == "$I_NSHA" ]]
}

# Remove an unlaunched worktree. NOTE gives the manual command when it is left.
discard_worktree() {
  local repo=$1 run=$2 rc=0
  shift 2
  NOTE=""
  (in_repo "$repo" bash "$WORKTREE_SH" remove "$run" "$@") >/dev/null 2>&1 && return 0
  set -- "$repo" "$run"
  # Another process may have removed it first.
  find_run "$1" "$2" || rc=$?
  if [[ "$rc" -eq 1 ]]; then
    release_gone "$2"
    return 0
  fi
  NOTE="worktree left; run: $(printf 'cd %q && bash %q remove %q' "$1" "$LOGICAL_DIR/worktree.sh" "$2")"
}

# TERM the watcher only when both PID and start time match its pid file.
stop_worker() {
  local pid
  pid=$(conduct_live_pid "$1/.claude/tmp/conduct-$2.pid") || return 0
  kill -TERM "$pid" 2>/dev/null || true
}

err_line() {
  local line=""
  [[ ! -f "$ERR" ]] || line=$(tail -n 1 "$ERR" | tr -d '[:cntrl:]')
  printf '%s' "${line:0:300}"
}

worker_command() {
  printf '/conduct %s finish=%s delegate=print plan=%s confirm=no unattended=yes' "$1" "$2" "$3"
}

# --- runner ------------------------------------------------------------------

# The runner steps report through variables, not exit codes: a function called
# in a condition runs with set -e off.

# The output goes to a file, so it survives a runner killed during create and
# proves which run is ours. Returns 75 when the step lock stays held.
run_create() {
  local rc=0
  stamp_create "$1"
  lock_step || return 75
  (in_repo "$I_REPO" bash "$WORKTREE_SH" create --from-default "$I_PLAN" \
    >"$QDIR/create-$1.out" 2>"$ERR") || rc=$?
  unlock_step
  return "$rc"
}

# The run id and worktree from the output of this item's create, if any.
created_line() {
  local file="$QDIR/create-$1.out" line=""
  [[ -f "$file" && ! -L "$file" ]] || return 0
  IFS= read -r line <"$file" || true
  [[ "$line" != "run_id="* ]] || printf '%s' "$line"
}

# Wait before a fetch retry; a requested cancel ends the wait within a poll.
retry_wait() {
  local step
  while IFS= read -r step <&5; do
    ! cancel_flag "$1" || return 0
    sleep "$step" 5<&- 8>&- 9>&-
  done 5< <(awk -v d="$FETCH_DELAY" -v p="$POLL" \
    'BEGIN { while (d > 0.001) { s = d < p ? d : p; printf "%.3f\n", s; d -= s } }')
}

# Sets RUN_ID and RUN_WT; leaves RUN_ID empty when the item is already settled.
create_worktree() {
  local id=$1 out rc tries=0
  RUN_ID=""
  while :; do
    if cancel_flag "$id"; then
      finish_item "$id" cancelled
      return 0
    fi
    rc=0
    run_create "$id" || rc=$?
    case "$rc" in
      0) break ;;
      75)
        PAUSE=$STEP_BUSY
        requeue_item "$id" "$PAUSE"
        return 0
        ;;
      4)
        tries=$((tries + 1))
        if [[ "$tries" -gt "$FETCH_RETRIES" ]]; then
          PAUSE="fetch failed: $(err_line)"
          requeue_item "$id" "$PAUSE"
          return 0
        fi
        log "item $id: fetch failed, retry $tries"
        retry_wait "$id"
        ;;
      *)
        finish_item "$id" failed "$(err_line)"
        return 0
        ;;
    esac
  done
  out=$(created_line "$id")
  RUN_ID=${out#run_id=}
  RUN_ID=${RUN_ID%% *}
  RUN_WT=${out#*  worktree=}
  RUN_WT=${RUN_WT%  plan=*}
  save_run "$id" "$RUN_ID"
}

# Sets LAUNCHED once a worker is running; otherwise the item is settled.
launch_worker() {
  local id=$1 model=$2 rc=0 reason
  LAUNCHED=""
  if cancel_flag "$id"; then
    discard_worktree "$I_REPO" "$RUN_ID"
    finish_item "$id" cancelled "" "" "$NOTE"
    return 0
  fi
  if ! same_as_queued "$RUN_WT"; then
    # A changed copy may no longer look unstarted; it holds no work of its own.
    discard_worktree "$I_REPO" "$RUN_ID" --discard-plan
    finish_item "$id" failed "plan changed since it was queued; add it again" "" "$NOTE"
    return 0
  fi
  # On expiry the item stays running: the next run settles the unused worktree.
  if ! lock_step; then
    PAUSE=$STEP_BUSY
    return 0
  fi
  (in_repo "$I_REPO" bash "$LAUNCH_SH" headless --worktree "$RUN_WT" --model "$model" \
    --cmd "$(worker_command "$I_PLAN" "$I_FINISH" "$I_PMODE")" --run-id "$RUN_ID") \
    >/dev/null 2>"$ERR" || rc=$?
  unlock_step
  if [[ "$rc" -eq 0 ]]; then
    LAUNCHED=1
    return 0
  fi
  reason=$(err_line)
  [[ "$rc" -ne 3 ]] || mark_discard "$id"
  discard_worktree "$I_REPO" "$RUN_ID"
  [[ "$rc" -ne 3 ]] || PAUSE="launcher unavailable: $reason"
  if [[ "$rc" -eq 3 && -z "$NOTE" ]]; then
    requeue_item "$id" "$PAUSE"
  else
    finish_item "$id" failed "$reason" "" "$NOTE"
  fi
}

worker_reason() {
  local file="$WT_PATH/.claude/tmp/conduct-$1.json" reason=""
  [[ ! -f "$file" ]] || reason=$(jq -r '.reason // empty' "$file" 2>/dev/null || true)
  reason=$(clean "$reason")
  printf '%s' "${reason:-worker ended in state $WT_STATE}"
}

record_worker() {
  local id=$1 run=$2
  case "$WT_STATE" in
    pr-opened | pushed | committed) finish_item "$id" "done" "" "$WT_PR" ;;
    *) finish_item "$id" failed "$(worker_reason "$run")" "$WT_PR" ;;
  esac
}

watch_worker() {
  local id=$1 repo=$2 run=$3 rc errors=0
  while :; do
    rc=0
    find_run "$repo" "$run" || rc=$?
    if [[ "$rc" -eq 1 ]]; then
      NOTE=""
      [[ -z "$OURS" ]] || release_gone "$run"
      finish_item "$id" failed "worktree is missing" "" "$NOTE"
      return 0
    fi
    if [[ "$rc" -ne 0 ]]; then
      errors=$((errors + 1))
      # The worker may be alive: leave the item running for the next run.
      if [[ "$errors" -ge 3 ]]; then
        PAUSE="cannot list worktrees for $id"
        return 0
      fi
    elif [[ "$WT_STATE" != "running" ]]; then
      record_worker "$id" "$run"
      return 0
    else
      errors=0
      if cancel_flag "$id"; then
        if [[ -z "$OURS" ]]; then
          finish_item "$id" cancelled "" "" "run $run not stopped: this queue did not create it"
          return 0
        fi
        stop_worker "$WT_PATH" "$run"
      fi
    fi
    sleep "$POLL" 8>&- 9>&-
  done
}

# Load an item this runner now owns. Sets CLAIMED when its repo is usable.
claim_item() {
  CLAIMED=""
  load_item "$1" || return 0
  NOTICE_REPO=$I_REPO
  if repo_ok "$I_REPO"; then
    CLAIMED=1
  else
    finish_item "$1" failed "repo is not a git worktree root: $I_REPO"
  fi
}

run_item() {
  local id=$1 model="" status
  claim_item "$id"
  [[ -n "$CLAIMED" ]] || return 0
  log "item $id: starting $I_PLAN in $I_REPO"
  model=$(in_repo "$I_REPO" bash "$TIERS_SH" resolve claude-code mid 2>"$ERR") || model=""
  if [[ -z "$model" ]]; then
    PAUSE="model not resolved: $(err_line)"
    requeue_item "$id" "$PAUSE"
    return 0
  fi
  status=$(frontmatter_value "$I_REPO/$I_PLAN" execution.status)
  if [[ "$status" != "not-started" ]]; then
    finish_item "$id" failed "plan is not not-started (status: ${status:-missing})"
    return 0
  fi
  OURS=1
  create_worktree "$id"
  [[ -n "$RUN_ID" ]] || return 0
  launch_worker "$id" "$model"
  [[ -n "$LAUNCHED" ]] || return 0
  watch_worker "$id" "$I_REPO" "$RUN_ID"
}

# A run is ours when saved or printed by our create. handoff_run alone may be
# from a manual run, so such a run is watched but never stopped or removed.
item_run() {
  local line
  OURS=1
  ITEM_RUN=$I_RUN
  if [[ -z "$ITEM_RUN" ]]; then
    line=$(created_line "$I_ID")
    ITEM_RUN=${line#run_id=}
    ITEM_RUN=${ITEM_RUN%% *}
  fi
  if [[ -z "$ITEM_RUN" ]]; then
    OURS=""
    ITEM_RUN=$(frontmatter_value "$I_REPO/$I_PLAN" handoff_run)
  fi
  [[ "$ITEM_RUN" =~ $ID_RE ]] || ITEM_RUN=""
}

# A run id stamped before the item's create cannot be from it.
since_create() {
  [[ -n "$I_CREATE_AT" && ! "${1:0:16}" < "$I_CREATE_AT" ]]
}

# Settle a run this queue cannot prove it made: record it, never remove it.
settle_unproven() {
  local id=$1 run=$2 rc=0 why="run $2 was not created by this queue; left alone"
  if since_create "$run"; then
    find_run "$I_REPO" "$run" || rc=$?
    if [[ "$rc" -eq 2 ]]; then
      PAUSE="cannot list worktrees for $id"
      return 0
    fi
    if [[ "$rc" -eq 0 ]] && ! never_launched "$run"; then
      watch_worker "$id" "$I_REPO" "$run"
      return 0
    fi
    [[ "$rc" -ne 0 ]] ||
      why="run $run may not be from this queue; check, then: $(printf 'cd %q && bash %q remove %q' "$I_REPO" "$LOGICAL_DIR/worktree.sh" "$run")"
  fi
  finish_item "$id" failed "$why"
}

# A worktree that is gone may have left handoff_run behind: a remove
# killed between the delete and the clear. Another run's handoff is kept.
release_handoff() {
  (in_repo "$I_REPO" bash "$PLAN_STATUS_SH" handoff --clear "$I_PLAN" "$1") >/dev/null 2>"$ERR"
}

# For a gone worktree of this queue's run. NOTE says why the handoff stayed.
release_gone() {
  NOTE=""
  release_handoff "$1" || NOTE=$(err_line)
}

requeue_discarded() {
  if release_handoff "$2"; then
    requeue_item "$1"
  else
    finish_item "$1" failed "$(err_line)"
  fi
}

# Settle an item left running by a dead runner.
settle_item() {
  local id=$1 run rc
  lock_items
  # shellcheck disable=SC2016 # jq program
  update_item "$id" --arg b "$BATCH" '.batch = $b'
  unlock_items
  claim_item "$id"
  [[ -n "$CLAIMED" ]] || return 0
  if ! wait_for_step; then
    PAUSE=$STEP_BUSY
    return 0
  fi
  item_run
  run=$ITEM_RUN
  if [[ -z "$run" ]]; then
    requeue_item "$id"
    return 0
  fi
  log "item $id: recovering run $run"
  if [[ -z "$OURS" ]]; then
    settle_unproven "$id" "$run"
    return 0
  fi
  save_run "$id" "$run"
  rc=0
  find_run "$I_REPO" "$run" || rc=$?
  if [[ "$rc" -eq 2 ]]; then
    PAUSE="cannot list worktrees for $id"
    return 0
  fi
  if [[ "$rc" -eq 1 && "$I_DISCARD" == "true" ]]; then
    requeue_discarded "$id" "$run"
    return 0
  fi
  if [[ "$rc" -eq 0 ]] && never_launched "$run"; then
    mark_discard "$id"
    discard_worktree "$I_REPO" "$run"
    if [[ -z "$NOTE" ]]; then
      requeue_item "$id"
    else
      finish_item "$id" failed "never launched" "" "$NOTE"
    fi
    return 0
  fi
  watch_worker "$id" "$I_REPO" "$run"
}

# --- end notice --------------------------------------------------------------

batch_items_json() {
  local id
  while IFS= read -r id; do
    load_item "$id" || continue
    [[ "$I_BATCH" == "$BATCH" ]] || continue
    jq -c '{id, state, plan, repo, run_id, pr_url, reason}' "$ITEMS/$id.json"
  done < <(item_ids)
}

write_last_run() {
  local status=$1 reason=$2 queued
  queued=$(ids_in_state queued | wc -l | tr -d ' ')
  batch_items_json | jq -s \
    --arg status "$status" --arg reason "$reason" --argjson queued "$queued" \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    . as $items
    | def count($s): [$items[] | select(.state == $s)] | length;
    {status: $status, at: $at, reason: $reason,
     counts: {done: count("done"), failed: count("failed"),
              cancelled: count("cancelled"), queued: $queued},
     items: $items}' | write_atomic "$QDIR/last-run.json"
}

# The user's notify command when configured, else a macOS notification.
send_notice() {
  local file="$QDIR/last-run.json" repo=$NOTICE_REPO started text osa
  write_last_run "$1" "$2"
  repo_ok "$repo" || repo=$QDIR
  # Only `started` means a hook took the notice; it may ignore or skip one.
  started=$(in_repo "$repo" bash "$STATUS_SH" notify "$file") || log "notify failed"
  [[ "$started" != "started" ]] || return 0
  text=$(jq -r '"\(.status): \(.counts.done) done, \(.counts.failed) failed, \(.counts.cancelled) cancelled, \(.counts.queued) queued"' "$file")
  osa=$(find_tool osascript NNG_KIT_QUEUE_OSASCRIPT)
  if [[ -z "$osa" ]]; then
    log "$text"
    return 0
  fi
  "$osa" -e 'on run argv' \
    -e 'display notification (item 1 of argv) with title (item 2 of argv)' \
    -e 'end run' "$text" "conduct queue" </dev/null >/dev/null 2>&1 8>&- 9>&- ||
    log "osascript failed"
}

# Call only while holding the item lock; releases the runner lock with it.
pause_queue() {
  printf '%s\n' "$(clean "$1")" | write_atomic "$QDIR/paused"
  release_runner_lock
  unlock_items
  log "queue paused: $1"
}

# shellcheck disable=SC2329 # invoked by the EXIT trap
on_runner_exit() {
  local rc=$1
  trap - EXIT
  [[ -z "$CAFFEINATE_PID" ]] || kill "$CAFFEINATE_PID" 2>/dev/null || true
  rm -f "$ERR" "$QDIR/runner.pid.tmp.$$"
  [[ "$RUNNER_DONE" -eq 0 ]] || exit 0
  # Never die silently: pause, and leave the item for the next run to settle.
  set +e
  PAUSE="runner stopped unexpectedly (exit $rc); see $QDIR/runner.log"
  # The notify command is detached and must not inherit the step lock.
  unlock_step
  lock_items
  pause_queue "$PAUSE"
  send_notice queue-paused "$PAUSE"
  exit "$rc"
}

start_caffeinate() {
  local caf
  caf=$(find_tool caffeinate NNG_KIT_QUEUE_CAFFEINATE)
  [[ -n "$caf" ]] || return 0
  "$caf" -i -w "$$" </dev/null >/dev/null 2>&1 8>&- 9>&- &
  CAFFEINATE_PID=$!
}

finish_run() {
  RUNNER_DONE=1
  [[ -z "$NOTICE_REPO" ]] || send_notice "$1" "$2"
}

# Marks the next item running and sets NEXT_ID, or releases the runner lock and
# ends the run.
runner_step() {
  local id=""
  NEXT_ID=""
  lock_items
  if [[ -z "$PAUSE" && "$FAILS" -ge 2 && -n "$(ids_in_state queued)" ]]; then
    PAUSE="two plans failed in a row"
  fi
  if [[ -n "$PAUSE" ]]; then
    pause_queue "$PAUSE"
    finish_run queue-paused "$PAUSE"
    return 0
  fi
  id=$(ids_in_state queued | head -n 1) || true
  if [[ -z "$id" ]]; then
    release_runner_lock
    unlock_items
    finish_run queue-finished ""
    return 0
  fi
  # shellcheck disable=SC2016 # jq program
  update_item "$id" --arg b "$BATCH" '.state = "running" | .batch = $b | .reason = ""'
  unlock_items
  NEXT_ID=$id
}

cmd_runner() {
  local id
  lock_items
  if ! try_runner_lock; then
    unlock_items
    log "another runner is active"
    return 0
  fi
  unlock_items
  cd "$QDIR"
  BATCH="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  trap 'on_runner_exit $?' EXIT
  trap 'exit 143' TERM INT HUP
  printf '%s %s\n' "$$" "$(conduct_lstart "$$")" | write_atomic "$QDIR/runner.pid"
  start_caffeinate
  log "runner started (pid $$)"
  while IFS= read -r id <&7; do
    [[ -z "$PAUSE" ]] || break
    settle_item "$id" 7<&-
  done 7< <(ids_in_state running)
  while :; do
    runner_step
    [[ -n "$NEXT_ID" ]] || break
    run_item "$NEXT_ID"
  done
  log "runner finished"
}

# Call only while holding the item lock, with no runner alive.
start_runner() {
  : >>"$QDIR/runner.log"
  # The runner takes the caller's umask, to hand on to its workers.
  (
    umask "$CALLER_UMASK"
    nohup perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127' -- \
      "$BASH" "$SELF" __runner </dev/null >>"$QDIR/runner.log" 2>&1 8>&- 9>&- &
  )
}

# --- commands ----------------------------------------------------------------

# Sets ROOT and PLAN_REL for a plan under the current repo's docs/plans/.
resolve_plan() {
  local raw=$1 cand dir
  ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || refuse "not inside a git repository"
  ROOT=$(cd -P -- "$ROOT" && pwd -P)
  cand=$raw
  [[ "$raw" == /* || -e "$raw" ]] || cand="$ROOT/$raw"
  dir=$(cd -P -- "$(dirname -- "$cand")" 2>/dev/null && pwd -P) || refuse "plan file does not exist: $raw"
  cand="$dir/$(basename -- "$cand")"
  [[ "$cand" == "$ROOT/"* ]] || refuse "plan path is outside the repository: $raw"
  PLAN_REL=${cand#"$ROOT"/}
  plan_rel_ok "$PLAN_REL" || refuse "plan must be under docs/plans/ with no spaces: $PLAN_REL"
  [[ -f "$cand" && ! -L "$cand" ]] || refuse "plan file does not exist: $PLAN_REL"
}

check_addable() {
  local status before
  [[ ! -L "$ROOT/$(conduct_notes_of "$PLAN_REL")" ]] || refuse "notes file is a symlink: $(conduct_notes_of "$PLAN_REL")"
  hash_plan "$ROOT" "$PLAN_REL" || refuse "cannot hash the plan and notes: $PLAN_REL"
  before="$H_PLAN $H_NOTES"
  status=$(frontmatter_value "$ROOT/$PLAN_REL" execution.status)
  [[ "$status" == "not-started" ]] || refuse "plan is not not-started (status: ${status:-missing})"
  (in_repo "$ROOT" bash "$LAUNCH_SH" check --worktree "$ROOT" \
    --cmd "$(worker_command "$PLAN_REL" "$1" "$2")") >/dev/null 2>"$ERR" ||
    refuse "$(err_line)"
  hash_plan "$ROOT" "$PLAN_REL" && [[ "$H_PLAN $H_NOTES" == "$before" ]] ||
    refuse "plan changed while it was being checked; add it again"
}

# Call only while holding the item lock.
refuse_duplicate() {
  local id
  while IFS= read -r id; do
    load_item "$id" || continue
    [[ "$I_REPO" == "$ROOT" && "$I_PLAN" == "$PLAN_REL" ]] || continue
    case "$I_STATE" in
      queued | running) refuse "plan is already $I_STATE as $id" ;;
    esac
  done < <(item_ids)
}

plan_slug() {
  local slug
  slug=$(basename -- "$1" .md | tr '[:upper:]' '[:lower:]' |
    sed -e 's/^[0-9]\{4\}-[0-9][0-9]-[0-9][0-9]-//' -e 's/[^a-z0-9-]/-/g' \
      -e 's/--*/-/g' -e 's/^-//' -e 's/-$//')
  printf '%s' "${slug:-plan}"
}

# A UTC timestamp later than every existing id, so ids stay in add order.
next_stamp() {
  local last
  last=$(item_ids | tail -n 1)
  perl -MPOSIX -MTime::Local -e '
    my $t = time;
    if ($ARGV[0] =~ /^(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z-/) {
      my $last = timegm($6, $5, $4, $3, $2 - 1, $1);
      $t = $last + 1 if $last >= $t;
    }
    print strftime("%Y%m%dT%H%M%SZ", gmtime($t));
  ' "$last"
}

# Call only while holding the item lock.
new_item() {
  local id
  id="$(next_stamp)-$(plan_slug "$PLAN_REL")"
  jq -n --arg id "$id" --arg repo "$ROOT" --arg plan "$PLAN_REL" \
    --arg finish "$1" --arg pm "$2" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg ps "$H_PLAN" --arg ns "$H_NOTES" '
    {id: $id, repo: $repo, plan: $plan, finish: $finish, plan_mode: $pm,
     state: "queued", cancel_requested: false, run_id: "",
     batch: "", pr_url: "", reason: "", added_at: $at, finished_at: null,
     plan_sha256: $ps, notes_sha256: $ns}' |
    write_atomic "$ITEMS/$id.json"
  NEW_ID=$id
}

cmd_add() {
  local plan="" finish=pr pmode=keep start=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --finish) [[ $# -ge 2 ]] || usage; finish=$2; shift 2 ;;
      --plan) [[ $# -ge 2 ]] || usage; pmode=$2; shift 2 ;;
      --start) start=1; shift ;;
      -*) usage ;;
      *) [[ -z "$plan" ]] || usage; plan=$1; shift ;;
    esac
  done
  [[ -n "$plan" ]] || usage
  case "$finish" in pr | push | commit) ;; *) usage ;; esac
  case "$pmode" in keep | drop) ;; *) usage ;; esac
  init_state
  resolve_plan "$plan"
  check_addable "$finish" "$pmode"
  lock_items
  refuse_duplicate
  new_item "$finish" "$pmode"
  printf 'id=%s\n' "$NEW_ID"
  [[ "$start" -eq 0 ]] || start_unless_paused
  unlock_items
  rm -f "$ERR"
}

# Call only while holding the item lock.
start_unless_paused() {
  if [[ -f "$QDIR/paused" ]]; then
    printf 'queue is paused (%s); resume with: bash %q run\n' "$(clean "$(cat "$QDIR/paused")")" "$SELF"
  elif ! runner_alive; then
    start_runner
    echo "runner started"
  fi
}

cmd_run() {
  [[ $# -eq 0 ]] || usage
  init_state
  lock_items
  if runner_alive; then
    echo "already running"
  else
    rm -f "$QDIR/paused"
    start_runner
    echo "runner started"
  fi
  unlock_items
}

list_line() {
  printf 'id=%s state=%s plan=%s repo=%s run_id=%s pr_url=%s reason=%s\n' \
    "$I_ID" "$I_STATE" "$(clean "$I_PLAN")" "$(clean "$I_REPO")" \
    "${I_RUN:--}" "${I_PR:--}" "${I_REASON:--}"
}

cmd_list() {
  local all=0 queue=idle id finished=0 skip
  if [[ $# -gt 0 ]]; then
    [[ $# -eq 1 && "$1" == "--all" ]] || usage
    all=1
  fi
  init_state
  lock_items
  if runner_alive; then
    queue=running
  elif [[ -f "$QDIR/paused" ]]; then
    queue="paused reason=$(clean "$(cat "$QDIR/paused")")"
  fi
  unlock_items
  printf 'queue=%s\n' "$queue"
  while IFS= read -r id; do
    load_item "$id" || continue
    case "$I_STATE" in done | failed | cancelled) finished=$((finished + 1)) ;; esac
  done < <(item_ids)
  skip=$((all == 1 ? 0 : finished - SHOW_FINISHED))
  while IFS= read -r id; do
    if ! load_item "$id"; then
      printf 'id=%s state=malformed\n' "$(clean "$id")"
      continue
    fi
    case "$I_STATE" in
      done | failed | cancelled)
        if [[ "$skip" -gt 0 ]]; then
          skip=$((skip - 1))
          continue
        fi
        ;;
    esac
    list_line
  done < <(item_ids)
}

# Call only while holding the item lock. Returns 1 for a finished item.
request_cancel() {
  load_item "$1" || return 1
  case "$I_STATE" in
    queued)
      update_item "$1" '.state = "cancelled" | .cancel_requested = true | .reason = "cancelled"' ||
        refuse "cannot update $1"
      ;;
    running) update_item "$1" '.cancel_requested = true' || refuse "cannot update $1" ;;
    *) return 1 ;;
  esac
  printf 'cancel requested: %s\n' "$1"
}

# A failed listing (find_run 2) is not an exit: keep waiting.
wait_for_exit() {
  local repo=$1 run=$2 deadline=$((SECONDS + 30)) rc
  while :; do
    rc=0
    find_run "$repo" "$run" || rc=$?
    [[ "$rc" -ne 1 ]] || return 0
    [[ "$rc" -ne 0 || "$WT_STATE" == "running" ]] || return 0
    [[ "$SECONDS" -lt "$deadline" ]] || return 1
    sleep 0.2 8>&- 9>&-
  done
}

# Cancel a running item that no runner owns.
cancel_orphan() {
  local id=$1 run="" rc=1 alive=0
  wait_for_step || refuse "$STEP_BUSY for $id; cancel again later"
  # A runner started during the wait settles the item itself.
  lock_items
  ! runner_alive || alive=1
  unlock_items
  [[ "$alive" -eq 0 ]] || return 0
  load_item "$id" || return 0
  NOTE=""
  if repo_ok "$I_REPO"; then
    item_run
    run=$ITEM_RUN
  fi
  if [[ -n "$run" ]]; then
    rc=0
    find_run "$I_REPO" "$run" || rc=$?
    [[ "$rc" -ne 2 ]] || refuse "cannot list worktrees for $id; cancel again"
  fi
  if [[ "$rc" -eq 0 && -z "$OURS" ]]; then
    NOTE="run $run left alone: this queue did not create it"
  elif [[ "$rc" -eq 0 ]]; then
    save_run "$id" "$run"
    if [[ "$WT_STATE" == "running" ]]; then
      stop_worker "$WT_PATH" "$run"
      wait_for_exit "$I_REPO" "$run" || refuse "worker for $id did not stop; cancel again"
    elif never_launched "$run"; then
      discard_worktree "$I_REPO" "$run"
    fi
  elif [[ -n "$run" && -n "$OURS" ]]; then
    release_gone "$run"
  fi
  rm -f "$ERR"
  finish_item "$id" cancelled "" "" "$NOTE" >/dev/null
}

cmd_cancel() {
  [[ $# -eq 1 ]] || usage
  local target=$1 id orphans="" alive=0
  [[ "$target" == "--all" || "$target" =~ $ID_RE ]] || usage
  init_state
  lock_items
  ! runner_alive || alive=1
  if [[ "$target" == "--all" ]]; then
    while IFS= read -r id; do
      request_cancel "$id" || true
    done < <(item_ids)
  else
    request_cancel "$target" || refuse "no queued or running item: $target"
  fi
  if [[ "$alive" -eq 0 ]]; then
    orphans=$(ids_in_state running)
  fi
  unlock_items
  for id in $orphans; do
    ! cancel_flag "$id" || cancel_orphan "$id"
  done
}

main() {
  [[ $# -ge 1 ]] || usage
  local sub=$1
  shift
  # Inherited git variables would point every repo check somewhere else.
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  case "$sub" in
    add) cmd_add "$@" ;;
    run) cmd_run "$@" ;;
    list) cmd_list "$@" ;;
    cancel) cmd_cancel "$@" ;;
    __runner)
      init_state
      cmd_runner
      ;;
    *) usage ;;
  esac
}

main "$@"; exit

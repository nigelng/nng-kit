#!/usr/bin/env bash
# plan-status.sh — lock, rows, and status writes (start, batch, terminal, review).
# Bash 3.2: no associative arrays, no mapfile, no ${var,,}.
# Writers dual-write execution: and ## Execution log via one temp file + mv.
set -euo pipefail

usage() {
  echo "usage: plan-status.sh lock [--gate] <plan>" >&2
  echo "       plan-status.sh rows [--reexecute] <plan> <backend> [ID...]" >&2
  echo "       plan-status.sh rows --lint <plan>" >&2
  echo "       plan-status.sh rows --runners <plan>" >&2
  echo "       plan-status.sh start <plan> <last_skill> <rows-json> [--now TS] [--reexecute]" >&2
  echo "       plan-status.sh batch <plan> <last_skill> (--done ID... | --failed ID... | --skipped ID --note TEXT)... [--now TS]" >&2
  echo "       plan-status.sh terminal <plan> <last_skill> <rows-json> --outcome pass|fail|abort --backend B --model-requested S --model-resolved S --effort E --started TS --findings N --fix-loops N --fallback R|null [--usage <json>] [--done ID...] [--notes TEXT] [--now TS] [--deferred-review]" >&2
  echo "       plan-status.sh review <plan> [ID] --outcome pass|fail --runner <top@…> --findings N [--notes TEXT] [--now TS]" >&2
  echo "       plan-status.sh stamp <plan> [--now TS]" >&2
  echo "       plan-status.sh recent <dir>" >&2
  echo "       plan-status.sh approve <plan> [--now TS]" >&2
  echo "       plan-status.sh handoff <plan> <run_id>" >&2
  echo "       plan-status.sh handoff --clear <plan> [<run_id>]" >&2
}

# Helpers marked "sets REPLY" return their result in REPLY instead of printing
# it. They run for every cell and line of a plan, where a $(...) each would fork
# hundreds of times per call. Copy REPLY before calling another helper.

is_blank_dash() {
  case "$1" in
    "" | "-" | "—" | "–") return 0 ;;
    *) return 1 ;;
  esac
}

# Sets REPLY.
trim_ws() {
  local s=$1
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  REPLY=$s
}

is_h2() {
  case "$1" in
    '###'*) return 1 ;;
    '## '*) return 0 ;;
    '##	'*) return 0 ;;
    *) return 1 ;;
  esac
}

# Sets REPLY.
h2_title() {
  case "$1" in
    '###'*) REPLY="" ;;
    '## '* | '##	'*) trim_ws "${1#'##'}" ;;
    *) REPLY="" ;;
  esac
}

# Split a markdown table row on unescaped |. Sets global CELLS.
split_row() {
  local line=$1 buf="" part
  line=${line%$'\r'}
  trim_ws "$line"
  line=$REPLY
  if [[ "$line" == "|"* ]]; then line=${line#"|"}; fi
  if [[ "$line" == *"|" ]]; then line=${line%"|"}; fi
  CELLS=()
  while [[ "$line" == *"|"* ]]; do
    part=${line%%"|"*}
    line=${line#*"|"}
    if [[ "$part" == *\\ ]]; then
      buf+="${part%?}|"
      continue
    fi
    trim_ws "$buf$part"
    CELLS+=("$REPLY")
    buf=""
  done
  trim_ws "$buf$line"
  CELLS+=("$REPLY")
}

is_separator_line() {
  local s=$1 t
  case "$s" in
    *'|'* ) ;;
    *) return 1 ;;
  esac
  t=${s//|/}
  t=${t//-/}
  t=${t//:/}
  t=${t// /}
  t=${t//$'\t'/}
  [[ -z "$t" ]]
}

# Sets REPLY to a cell of the current row, or "" when the column is absent.
cell_at() {
  if [[ "$1" -lt 0 || "$1" -ge ${#CELLS[@]} ]]; then
    REPLY=""
  else
    REPLY=${CELLS[$1]}
  fi
}

# Sets REPLY. Bash 3.2 has no ${s,,}, and tr would cost two forks per call.
lower_ascii() {
  local s=$1
  if [[ "$s" == *[[:upper:]]* ]]; then
    s=${s//A/a} s=${s//B/b} s=${s//C/c} s=${s//D/d} s=${s//E/e} s=${s//F/f}
    s=${s//G/g} s=${s//H/h} s=${s//I/i} s=${s//J/j} s=${s//K/k} s=${s//L/l}
    s=${s//M/m} s=${s//N/n} s=${s//O/o} s=${s//P/p} s=${s//Q/q} s=${s//R/r}
    s=${s//S/s} s=${s//T/t} s=${s//U/u} s=${s//V/v} s=${s//W/w} s=${s//X/x}
    s=${s//Y/y} s=${s//Z/z}
  fi
  REPLY=$s
}

# Exact membership in a newline-separated list. Empty needle never matches.
in_list() {
  local needle=$1 list=$2 item
  [[ -n "$needle" ]] || return 1
  while IFS= read -r item || [[ -n "$item" ]]; do
    [[ "$item" == "$needle" ]] && return 0
  done <<<"$list"
  return 1
}

# Sets REPLY.
norm_tier() {
  lower_ascii "$1"
  case "$REPLY" in
    "-" | "—" | "–") REPLY=UNSCHED ;;
    top | execute | mid | low) ;;
    *) REPLY=INVALID ;;
  esac
}

# Sets REPLY.
norm_runner() {
  local raw=$1 tier=$2
  if is_blank_dash "$raw"; then
    if [[ "$tier" == top ]]; then
      REPLY=session
    else
      REPLY=subagent
    fi
    return
  fi
  lower_ascii "$raw"
  case "$REPLY" in
    session | subagent) ;;
    delegate:*) in_list "${REPLY#delegate:}" "$REG_DELEGATES_LC" || REPLY=INVALID ;;
    *) REPLY=INVALID ;;
  esac
}

# Sets REPLY.
norm_review() {
  if is_blank_dash "$1"; then
    REPLY=mid
    return
  fi
  lower_ascii "$1"
  case "$REPLY" in
    top@session | mid | none) ;;
    *) in_list "$REPLY" "$REG_RUNNERS_LC" || REPLY=INVALID ;;
  esac
}

# Sets REPLY.
clean_text() {
  trim_ws "${1//\`/}"
  if is_blank_dash "$REPLY"; then
    REPLY=""
  fi
}

has_nested_braces() {
  local s=$1
  local n=${#s} i c depth=0
  for ((i = 0; i < n; i++)); do
    c=${s:i:1}
    if [[ "$c" == '{' ]]; then
      if [[ $depth -ge 1 ]]; then
        return 0
      fi
      depth=1
    elif [[ "$c" == '}' ]]; then
      depth=0
    fi
  done
  return 1
}

# One non-nested brace level. Nested braces stay literal. Appends to REPLY.
expand_braces() {
  local s=$1
  if has_nested_braces "$s"; then
    REPLY+="$s"$'\n'
    return
  fi
  local n=${#s} i c open=-1 mid pre post alt oldifs
  local -a alts=()
  for ((i = 0; i < n; i++)); do
    c=${s:i:1}
    if [[ "$c" == '{' ]]; then
      open=$i
    elif [[ "$c" == '}' && $open -ge 0 ]]; then
      mid=${s:open+1:i-open-1}
      case "$mid" in
        *,*)
          pre=${s:0:open}
          post=${s:i+1}
          oldifs=$IFS
          alts=()
          IFS=, read -r -a alts <<< "$mid" || true
          IFS=$oldifs
          for alt in ${alts[@]+"${alts[@]}"}; do
            expand_braces "${pre}${alt}${post}"
          done
          return
          ;;
      esac
      open=-1
    fi
  done
  REPLY+="$s"$'\n'
}

# Backticked tokens, each brace-expanded, one path per line. Sets REPLY.
extract_files() {
  local cell=$1 rest tok tick
  REPLY=""
  if is_blank_dash "$cell"; then
    return
  fi
  tick='`'
  rest=$cell
  while [[ "$rest" == *"$tick"* ]]; do
    rest=${rest#*$tick}
    [[ "$rest" == *"$tick"* ]] || break
    tok=${rest%%$tick*}
    rest=${rest#*$tick}
    [[ -n "$tok" ]] || continue
    expand_braces "$tok"
  done
  REPLY=${REPLY%$'\n'}
}

# Comma-separated IDs, one per line. Sets REPLY.
parse_depends() {
  local cell=$1 p out=""
  local -a parts=()
  REPLY=""
  if is_blank_dash "$cell"; then
    return
  fi
  IFS=, read -r -a parts <<< "$cell" || true
  for p in ${parts[@]+"${parts[@]}"}; do
    trim_ws "$p"
    if ! is_blank_dash "$REPLY"; then
      out+="$REPLY"$'\n'
    fi
  done
  REPLY=${out%$'\n'}
}

refuse() {
  REFUSES+=("REFUSE: $1")
}

skip_row() {
  SKIPPED+=("$1" "$2")
}

block_row() {
  BLOCKED+=("$1" "$2")
  BLOCKED_SET+="$1"$'\n'
}

is_blocked() {
  case $'\n'"$BLOCKED_SET" in
    *$'\n'"$1"$'\n'*) return 0 ;;
  esac
  return 1
}

# Lowercase the current row into HEADER for header_index.
read_header() {
  local cell
  HEADER=()
  for cell in "${CELLS[@]}"; do
    lower_ascii "$cell"
    HEADER+=("$REPLY")
  done
}

# Sets REPLY to the column named $1, or -1.
header_index() {
  for ((REPLY = 0; REPLY < ${#HEADER[@]}; REPLY++)); do
    [[ "${HEADER[$REPLY]}" != "$1" ]] || return 0
  done
  REPLY=-1
}

parse_header() {
  NCOLS=${#CELLS[@]}
  read_header
  header_index "id"; COL_ID=$REPLY
  header_index "tier"; COL_TIER=$REPLY
  header_index "runner"; COL_RUNNER=$REPLY
  header_index "wave"; COL_WAVE=$REPLY
  header_index "depends on"; COL_DEP=$REPLY
  header_index "files"; COL_FILES=$REPLY
  header_index "acceptance"; COL_ACC=$REPLY
  header_index "model"; COL_MODEL=$REPLY
  header_index "review"; COL_REVIEW=$REPLY
}

add_parsed_row() {
  local id tier_raw tier files_cell
  cell_at "$COL_ID"
  id=$REPLY
  if [[ -z "$id" ]]; then
    id='?'
  fi
  cell_at "$COL_TIER"
  tier_raw=$REPLY
  norm_tier "$tier_raw"
  tier=$REPLY
  ROW_ID[$ROW_N]=$id
  ROW_TIER_RAW[$ROW_N]=$tier_raw
  ROW_BAD[$ROW_N]=0
  cell_at "$COL_FILES"
  files_cell=$REPLY
  ROW_FILES_RAW[$ROW_N]=$files_cell
  if [[ "$tier" == UNSCHED ]]; then
    ROW_UNSCHED[$ROW_N]=1
    ROW_TIER[$ROW_N]=""
    ROW_RUNNER[$ROW_N]=""
    ROW_WAVE[$ROW_N]=""
    ROW_DEP[$ROW_N]=""
    ROW_FILES[$ROW_N]=""
    ROW_ACC[$ROW_N]=""
    ROW_MODEL[$ROW_N]=""
    ROW_REVIEW[$ROW_N]=""
    ROW_N=$((ROW_N + 1))
    return
  fi
  ROW_UNSCHED[$ROW_N]=0
  ROW_TIER[$ROW_N]=$tier
  cell_at "$COL_RUNNER"
  norm_runner "$REPLY" "$tier"
  ROW_RUNNER[$ROW_N]=$REPLY
  cell_at "$COL_WAVE"
  if is_blank_dash "$REPLY"; then
    REPLY=""
  fi
  ROW_WAVE[$ROW_N]=$REPLY
  cell_at "$COL_DEP"
  parse_depends "$REPLY"
  ROW_DEP[$ROW_N]=$REPLY
  extract_files "$files_cell"
  ROW_FILES[$ROW_N]=$REPLY
  cell_at "$COL_ACC"
  clean_text "$REPLY"
  ROW_ACC[$ROW_N]=$REPLY
  cell_at "$COL_MODEL"
  clean_text "$REPLY"
  ROW_MODEL[$ROW_N]=$REPLY
  cell_at "$COL_REVIEW"
  norm_review "$REPLY"
  ROW_REVIEW[$ROW_N]=$REPLY
  ROW_N=$((ROW_N + 1))
}

parse_map() {
  local file=$1 line in=0 intable=0 saw=0 bad_id
  MAP_BAD=0
  in=0
  intable=0
  saw=0
  COL_ID=-1
  COL_TIER=-1
  COL_RUNNER=-1
  COL_WAVE=-1
  COL_DEP=-1
  COL_FILES=-1
  COL_ACC=-1
  COL_MODEL=-1
  COL_REVIEW=-1
  NCOLS=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    if [[ $in -eq 0 ]]; then
      if is_h2 "$line"; then
        h2_title "$line"
        if [[ "$REPLY" == "Execution map" ]]; then
          in=1
        fi
      fi
      continue
    fi
    if is_h2 "$line"; then
      break
    fi
    if [[ $intable -eq 0 ]]; then
      case "$line" in
        '|'*) ;;
        *) continue ;;
      esac
      if is_separator_line "$line"; then
        continue
      fi
      split_row "$line"
      parse_header
      if [[ "$COL_ID" -lt 0 ]]; then
        refuse "?: malformed map (no ID column)"
        saw=1
        intable=1
        continue
      fi
      saw=1
      intable=1
      continue
    fi
    case "$line" in
      '|'*) ;;
      *) break ;;
    esac
    if is_separator_line "$line"; then
      continue
    fi
    split_row "$line"
    if [[ ${#CELLS[@]} -ne $NCOLS ]]; then
      if [[ $COL_ID -ge 0 && $COL_ID -lt ${#CELLS[@]} ]]; then
        bad_id=${CELLS[$COL_ID]}
      else
        bad_id='?'
      fi
      if [[ -z "$bad_id" ]]; then
        bad_id='?'
      fi
      refuse "$bad_id: malformed row (cell count)"
      continue
    fi
    add_parsed_row
  done < "$file"
  if [[ $saw -eq 0 ]]; then
    MAP_BAD=1
    refuse "no Execution map; add one with /make-plan update $file"
  elif [[ $COL_RUNNER -lt 0 ]]; then
    MAP_BAD=1
    refuse "legacy map; convert with /make-plan update $file"
  fi
}

# Parse the map; a map-less plan or one without a Runner column exits 3 before any caller writes.
load_map() {
  PLAN_PATH=$1
  parse_map "$1"
  if [[ $MAP_BAD -eq 1 ]]; then
    print_refuses
    exit 3
  fi
}

execution_status_of() {
  awk '
    NR == 1 && /^---[[:space:]]*$/ { fm = 1; next }
    fm == 1 && /^---[[:space:]]*$/ { exit }
    fm == 1 && /^execution:[[:space:]]*$/ { ex = 1; next }
    ex && /^[^[:space:]#]/ { exit }
    ex && /^[[:space:]]+status:[[:space:]]*/ {
      sub(/^[[:space:]]+status:[[:space:]]*/, "")
      gsub(/["'\'']/, "")
      sub(/[[:space:]].*$/, "")
      print
      exit
    }
  ' "$1"
}

frontmatter_plan_sha() {
  frontmatter_top_key "$1" plan_sha
}

frontmatter_top_key() {
  local file=$1 key=$2
  awk -v key="$key" '
    NR == 1 && /^---[[:space:]]*$/ { fm = 1; next }
    fm == 1 && /^---[[:space:]]*$/ { exit }
    fm == 1 && index($0, key ":") == 1 {
      sub("^" key ":[[:space:]]*", "")
      quoted = /^["'\'']/
      gsub(/^["'\'']|["'\'']$/, "")
      gsub(/[[:space:]]/, "")
      if (!quoted && ($0 == "null" || $0 == "Null" || $0 == "NULL" || $0 == "~")) {
        exit
      }
      print
      exit
    }
  ' "$file"
}

parse_done() {
  local file=$1 line in=0 intable=0
  local id_col=-1 st_col=-1 id st
  DONE_SET=$'\n'
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    if [[ $in -eq 0 ]]; then
      if is_h2 "$line"; then
        h2_title "$line"
        if [[ "$REPLY" == "Execution log" ]]; then
          in=1
        fi
      fi
      continue
    fi
    if is_h2 "$line"; then
      break
    fi
    if [[ $intable -eq 0 ]]; then
      case "$line" in
        '|'*) ;;
        *) continue ;;
      esac
      if is_separator_line "$line"; then
        continue
      fi
      split_row "$line"
      read_header
      header_index "id"; id_col=$REPLY
      header_index "status"; st_col=$REPLY
      intable=1
      continue
    fi
    case "$line" in
      '|'*) ;;
      *) break ;;
    esac
    if is_separator_line "$line"; then
      continue
    fi
    split_row "$line"
    if [[ $id_col -lt 0 || $st_col -lt 0 ]]; then
      continue
    fi
    if [[ $id_col -ge ${#CELLS[@]} || $st_col -ge ${#CELLS[@]} ]]; then
      continue
    fi
    id=${CELLS[$id_col]}
    st=${CELLS[$st_col]}
    if [[ "$st" == "done" && -n "$id" ]]; then
      DONE_SET+="${id}"$'\n'
    fi
  done < "$file"
}

is_done() {
  case "$DONE_SET" in
    *$'\n'"$1"$'\n'*) return 0 ;;
    *) return 1 ;;
  esac
}

row_exists() {
  local id=$1 i
  for ((i = 0; i < ROW_N; i++)); do
    if [[ "${ROW_ID[$i]}" == "$id" ]]; then
      return 0
    fi
  done
  return 1
}

id_requested() {
  local id=$1 r
  if [[ ${#REQ[@]} -eq 0 ]]; then
    return 1
  fi
  for r in "${REQ[@]}"; do
    if [[ "$r" == "$id" ]]; then
      return 0
    fi
  done
  return 1
}

load_lock_fns() {
  local dir ref snippet
  dir=$(cd "$(dirname "$0")" && pwd)
  if [[ -f "$dir/../references/execution-status.md" ]]; then
    ref="$dir/../references/execution-status.md"
  elif [[ -f "$dir/../execution-status.md" ]]; then
    ref="$dir/../execution-status.md"
  else
    echo "usage: plan-status.sh: missing execution-status.md (looked beside $dir)" >&2
    exit 2
  fi
  snippet=$(awk '
    $0 == "<!-- plan-sha:start -->" { grab = 1; next }
    $0 == "<!-- plan-sha:end -->" { exit }
    grab && $0 !~ /^```/ { print }
  ' "$ref")
  if [[ -z "$snippet" ]]; then
    echo "usage: plan-status.sh: empty plan-sha snippet" >&2
    exit 2
  fi
  # shellcheck disable=SC2086
  eval "$snippet"
}

check_not_handed_off() {
  local plan=$1 hid
  hid=$(frontmatter_top_key "$plan" handoff_run)
  if [[ -n "$hid" ]]; then
    printf 'REFUSE: plan handed off to unattended run %s; release with plan-status.sh handoff --clear %s\n' "$hid" "$plan" >&2
    exit 3
  fi
}

cmd_lock() {
  local gate=0
  if [[ "${1:-}" == "--gate" ]]; then
    gate=1
    shift
  fi
  local plan=${1:-}
  if [[ -z "$plan" || ! -f "$plan" || $# -gt 1 ]]; then
    usage
    exit 2
  fi
  check_not_handed_off "$plan"
  load_lock_fns
  local key have want gsha gat
  key=$(frontmatter_plan_sha "$plan")
  if [[ $gate -eq 1 ]]; then
    if [[ -z "$key" ]]; then
      exit 3
    fi
    have=$(plan_sha "$plan")
    lower_ascii "$have"
    have=$REPLY
    have=${have//[[:space:]]/}
    lower_ascii "$key"
    want=$REPLY
    gsha=$(frontmatter_top_key "$plan" gate_b_sha)
    gat=$(frontmatter_top_key "$plan" gate_b_at)
    lower_ascii "$gsha"
    gsha=$REPLY
    if [[ -n "$gsha" && "$gsha" == "$want" && "$gsha" == "$have" && -n "$gat" ]]; then
      printf '%s\n' "$gat"
      exit 0
    fi
    exit 3
  fi
  if [[ -z "$key" ]]; then
    printf '%s\n' "REFUSE: unstamped plan (no plan_sha); stamp it with /make-plan update $plan" >&2
    exit 3
  fi
  have=$(plan_sha "$plan")
  lower_ascii "$have"
  have=$REPLY
  have=${have//[[:space:]]/}
  lower_ascii "$key"
  want=$REPLY
  if [[ "$have" == "$want" ]]; then
    printf '%s\n' ok
    exit 0
  fi
  printf '%s\n' "plan body changed since approval; re-approve with /make-plan update $plan" >&2
  exit 3
}

check_unknown() {
  local id
  if [[ ${#REQ[@]} -eq 0 ]]; then
    return
  fi
  for id in "${REQ[@]}"; do
    if ! row_exists "$id"; then
      refuse "$id: unknown ID"
    fi
  done
}

check_review_batches() {
  local i j
  for ((i = 0; i < ROW_N; i++)); do
    [[ ${ROW_UNSCHED[$i]} -eq 1 || ${ROW_BAD[$i]} -eq 1 ]] && continue
    case ${ROW_REVIEW[$i]} in
      top@*) ;;
      *) continue ;;
    esac
    for ((j = i + 1; j < ROW_N; j++)); do
      [[ ${ROW_UNSCHED[$j]} -eq 1 || ${ROW_BAD[$j]} -eq 1 ]] && continue
      [[ ${ROW_WAVE[$i]} == "${ROW_WAVE[$j]}" ]] || continue
      [[ ${ROW_RUNNER[$i]} == "${ROW_RUNNER[$j]}" ]] || continue
      case ${ROW_REVIEW[$j]} in
        top@*) ;;
        *) continue ;;
      esac
      if [[ ${ROW_REVIEW[$i]} != "${ROW_REVIEW[$j]}" ]]; then
        refuse "${ROW_ID[$j]}: invalid Review"
        ROW_BAD[$j]=1
      fi
    done
  done
}

is_tier_alias() {
  lower_ascii "$1"
  case "$REPLY" in
    opus | auto | sonnet | haiku) return 0 ;;
    *) return 1 ;;
  esac
}

refuse_tier() {
  local id=$1 raw=$2
  if is_tier_alias "$raw"; then
    refuse "$id: tier '$raw' is a legacy alias; use top|execute|mid|low via /make-plan update $PLAN_PATH"
  else
    refuse "$id: invalid Tier"
  fi
}

validate_rows() {
  local i tier runner model review acc id
  for ((i = 0; i < ROW_N; i++)); do
    [[ ${ROW_UNSCHED[$i]} -eq 1 ]] && continue
    id=${ROW_ID[$i]}
    tier=${ROW_TIER[$i]}
    runner=${ROW_RUNNER[$i]}
    model=${ROW_MODEL[$i]}
    review=${ROW_REVIEW[$i]}
    acc=${ROW_ACC[$i]}
    if [[ "$tier" == INVALID ]]; then
      refuse_tier "$id" "${ROW_TIER_RAW[$i]}"
      ROW_BAD[$i]=1
      continue
    fi
    if [[ "$runner" == INVALID ]]; then
      refuse "$id: invalid Runner"
      ROW_BAD[$i]=1
      continue
    fi
    if [[ -n "$model" && "$model" != auto && "$model" != "auto(router)" ]]; then
      refuse "$id: invalid Model"
      ROW_BAD[$i]=1
      continue
    fi
    if [[ -n "$model" && ( "$tier" != low || "$runner" != "delegate:grok" ) ]]; then
      refuse "$id: invalid Model"
      ROW_BAD[$i]=1
      continue
    fi
    if [[ "$review" == INVALID ]]; then
      refuse "$id: invalid Review"
      ROW_BAD[$i]=1
      continue
    fi
    if [[ "$review" == none ]]; then
      if [[ "$tier" != low || -z "$acc" ]]; then
        refuse "$id: invalid Review"
        ROW_BAD[$i]=1
        continue
      fi
    fi
    if [[ "$tier" == top && "$runner" == delegate:* ]]; then
      refuse "$id: top rows never run on a delegate"
      ROW_BAD[$i]=1
      continue
    fi
  done
  check_review_batches
}

consider_row() {
  local i=$1 id tier runner requested=0 filtered=0
  if [[ ${ROW_BAD[$i]} -eq 1 ]]; then
    return
  fi
  id=${ROW_ID[$i]}
  if [[ ${#REQ[@]} -gt 0 ]]; then
    filtered=1
    if id_requested "$id"; then
      requested=1
    fi
  fi
  if [[ ${ROW_UNSCHED[$i]} -eq 1 ]]; then
    if [[ $requested -eq 1 ]]; then
      refuse "$id: not scheduled"
    else
      skip_row "$id" "not scheduled"
    fi
    return
  fi
  if is_done "$id" && [[ $KEEP_DONE -eq 0 ]]; then
    return
  fi
  tier=${ROW_TIER[$i]}
  runner=${ROW_RUNNER[$i]}
  if [[ $filtered -eq 1 && $requested -eq 0 ]]; then
    if [[ "$tier" == top && "$runner" != delegate:* ]]; then
      skip_row "$id" "out of step-scope (top row: run in session)"
    else
      skip_row "$id" "out of step-scope"
    fi
    return
  fi
  if [[ "${BACKEND:-}" == claude-code && "$runner" == delegate:* ]]; then
    skip_row "$id" "out of step-scope (dispatch via delegate)"
    return
  fi
  if [[ "${BACKEND:-}" == claude-code ]]; then
    case "$runner" in
      session | subagent) SEL+=("$i") ;;
    esac
    return
  fi
  if [[ "$tier" == top ]]; then
    if [[ "$runner" == delegate:* || $requested -eq 1 ]]; then
      refuse "$id: top rows never run on a delegate"
    else
      skip_row "$id" "out of step-scope (top row: run in session)"
    fi
    return
  fi
  if [[ "$runner" != "delegate:$BACKEND" ]]; then
    if [[ $requested -eq 1 ]]; then
      refuse "$id: routed to $runner"
    else
      skip_row "$id" "out of step-scope"
    fi
    return
  fi
  SEL+=("$i")
}

row_is_selected() {
  local id=$1 si
  if [[ ${#SEL[@]} -eq 0 ]]; then
    return 1
  fi
  for si in "${SEL[@]}"; do
    if [[ "${ROW_ID[$si]}" == "$id" ]]; then
      return 0
    fi
  done
  return 1
}

runner_of_id() {
  local id=$1 i
  for ((i = 0; i < ROW_N; i++)); do
    if [[ "${ROW_ID[$i]}" == "$id" ]]; then
      printf '%s' "${ROW_RUNNER[$i]}"
      return 0
    fi
  done
  return 1
}

check_deps() {
  local si id dep dep_runner changed=1
  if [[ ${#SEL[@]} -eq 0 ]]; then
    return
  fi
  for si in "${SEL[@]}"; do
    id=${ROW_ID[$si]}
    while IFS= read -r dep; do
      [[ -n "$dep" ]] || continue
      if row_is_selected "$dep"; then
        continue
      fi
      if is_done "$dep"; then
        continue
      fi
      if [[ "${BACKEND:-}" == claude-code ]]; then
        dep_runner=""
        if dep_runner=$(runner_of_id "$dep"); then
          case "$dep_runner" in
            delegate:*)
              block_row "$id" "$dep"
              continue
              ;;
          esac
        fi
      fi
      refuse "$id: depends on $dep (not done)"
    done <<< "${ROW_DEP[$si]}"
  done
  if [[ "${BACKEND:-}" != claude-code ]]; then
    return
  fi
  # A selected row that depends on a blocked row cannot run either (fixpoint).
  while [[ $changed -eq 1 ]]; do
    changed=0
    for si in "${SEL[@]}"; do
      id=${ROW_ID[$si]}
      if is_blocked "$id"; then
        continue
      fi
      while IFS= read -r dep; do
        [[ -n "$dep" ]] || continue
        if is_blocked "$dep"; then
          block_row "$id" "$dep"
          changed=1
          break
        fi
      done <<< "${ROW_DEP[$si]}"
    done
  done
}

# file_covers A B: Files entry A claims path B when they are equal, or when A
# ends in "/" (a directory cell) and B lies under it. A bare "/" covers nothing.
# Matches in_union in delegate-review-launch.sh.
file_covers() {
  local a=$1 b=$2
  [[ "$a" == "$b" ]] && return 0
  [[ "$a" == */ && "$a" != "/" && "$b" == "$a"?* ]]
}

files_share() {
  local a=$1 b=$2 fa fb
  while IFS= read -r fa; do
    [[ -n "$fa" ]] || continue
    while IFS= read -r fb; do
      [[ -n "$fb" ]] || continue
      if file_covers "$fa" "$fb" || file_covers "$fb" "$fa"; then
        return 0
      fi
    done <<< "$b"
  done <<< "$a"
  return 1
}

check_overlap() {
  local n i j si sj
  n=${#SEL[@]}
  if [[ $n -lt 2 ]]; then
    return
  fi
  for ((i = 0; i < n; i++)); do
    for ((j = i + 1; j < n; j++)); do
      si=${SEL[$i]}
      sj=${SEL[$j]}
      if [[ ${ROW_WAVE[$si]} != "${ROW_WAVE[$sj]}" ]]; then
        continue
      fi
      if files_share "${ROW_FILES[$si]}" "${ROW_FILES[$sj]}"; then
        refuse "${ROW_ID[$sj]}: files overlap with ${ROW_ID[$si]}"
      fi
    done
  done
}

check_acceptance_lint() {
  local i
  for ((i = 0; i < ROW_N; i++)); do
    [[ ${ROW_UNSCHED[$i]} -eq 1 || ${ROW_BAD[$i]} -eq 1 ]] && continue
    if [[ ${ROW_TIER[$i]} != top && -z ${ROW_ACC[$i]} ]]; then
      refuse "${ROW_ID[$i]}: missing Acceptance"
    fi
  done
}

check_overlap_all() {
  local i j
  for ((i = 0; i < ROW_N; i++)); do
    [[ ${ROW_UNSCHED[$i]} -eq 1 || ${ROW_BAD[$i]} -eq 1 ]] && continue
    for ((j = i + 1; j < ROW_N; j++)); do
      [[ ${ROW_UNSCHED[$j]} -eq 1 || ${ROW_BAD[$j]} -eq 1 ]] && continue
      [[ ${ROW_WAVE[$i]} == "${ROW_WAVE[$j]}" ]] || continue
      if files_share "${ROW_FILES[$i]}" "${ROW_FILES[$j]}"; then
        refuse "${ROW_ID[$j]}: files overlap with ${ROW_ID[$i]}"
      fi
    done
  done
}

emit_json() {
  local si tier model best=0 rank launch="" router=true
  local -a args=()
  if [[ ${#SEL[@]} -eq 0 ]]; then
    router=false
  fi
  for si in ${SEL[@]+"${SEL[@]}"}; do
    tier=${ROW_TIER[$si]}
    model=${ROW_MODEL[$si]}
    args+=("${ROW_ID[$si]}" "$tier" "${ROW_WAVE[$si]}" "${ROW_DEP[$si]}" "${ROW_FILES[$si]}"
      "${ROW_ACC[$si]}" "$model" "${ROW_REVIEW[$si]}")
    case "$tier" in
      low) rank=1 ;;
      execute) rank=2 ;;
      mid) rank=3 ;;
      *) rank=0 ;;
    esac
    if [[ "$rank" -gt $best ]]; then
      best=$rank
      launch=$tier
    fi
    if [[ "$BACKEND" != grok || "$tier" != low ]]; then
      router=false
    elif [[ "$model" != auto && "$model" != "auto(router)" ]]; then
      router=false
    fi
  done
  # Positional args: 8 per selected row, then 2 per skipped, then 2 per blocked.
  jq -n \
    --arg launch_tier "$launch" \
    --argjson router "$router" \
    --argjson sel_end "${#args[@]}" \
    --argjson skip_end "$((${#args[@]} + ${#SKIPPED[@]}))" \
    '
    def rows(n): [range(0; length; n) as $i | .[$i:$i + n]];
    def lines: split("\n") | map(select(length > 0));
    $ARGS.positional as $a
    | ($a[:$sel_end] | rows(8) | map({id: .[0], tier: .[1], wave: .[2], depends: (.[3] | lines),
        files: (.[4] | lines), acceptance: .[5], model: .[6], review: .[7]})) as $selected
    | {
        map: "v2",
        launch_tier: $launch_tier,
        router: $router,
        selected: $selected,
        skipped: ($a[$sel_end:$skip_end] | rows(2) | map({id: .[0], note: .[1]})),
        blocked: ($a[$skip_end:] | rows(2) | map({id: .[0], on: .[1]})),
        files_union: (reduce $selected[].files[] as $f ([]; if any(.[]; . == $f) then . else . + [$f] end))
      }' \
    --args -- ${args[@]+"${args[@]}"} ${SKIPPED[@]+"${SKIPPED[@]}"} ${BLOCKED[@]+"${BLOCKED[@]}"}
}

print_refuses() {
  local r
  for r in ${REFUSES[@]+"${REFUSES[@]}"}; do
    printf '%s\n' "$r" >&2
  done
}

reset_row_state() {
  REFUSES=()
  SEL=()
  ROW_N=0
  ROW_ID=()
  ROW_TIER=()
  ROW_TIER_RAW=()
  ROW_RUNNER=()
  ROW_WAVE=()
  ROW_DEP=()
  ROW_FILES=()
  ROW_FILES_RAW=()
  ROW_ACC=()
  ROW_MODEL=()
  ROW_REVIEW=()
  ROW_UNSCHED=()
  ROW_BAD=()
  SKIPPED=()
  BLOCKED=()
  BLOCKED_SET=$'\n'
  DONE_SET=$'\n'
}

check_selected_review_tools() {
  local si
  for si in ${SEL[@]+"${SEL[@]}"}; do
    if review_tool_disabled "${ROW_REVIEW[$si]}" >/dev/null; then
      refuse "${ROW_ID[$si]}: Review ${ROW_REVIEW[$si]} is disabled (${REVIEW_TOOL_LAST})"
    fi
  done
}

check_disabled_lint() {
  local i id runner
  for ((i = 0; i < ROW_N; i++)); do
    [[ ${ROW_UNSCHED[$i]} -eq 0 && ${ROW_BAD[$i]} -eq 0 ]] || continue
    id=${ROW_ID[$i]}
    if is_done "$id"; then
      continue
    fi
    runner=${ROW_RUNNER[$i]}
    case "$runner" in
      delegate:*)
        if ! tool_enabled "${runner#delegate:}"; then
          refuse "$id: Runner $runner is disabled"
        fi
        ;;
    esac
    if review_tool_disabled "${ROW_REVIEW[$i]}" >/dev/null; then
      refuse "$id: Review ${ROW_REVIEW[$i]} is disabled (${REVIEW_TOOL_LAST})"
    fi
  done
}

cmd_rows_lint() {
  local plan=$1
  if [[ ! -f "$plan" ]]; then
    usage
    exit 2
  fi
  reset_row_state
  load_map "$plan"
  parse_done "$plan"
  validate_rows
  check_acceptance_lint
  check_overlap_all
  check_disabled_lint
  if [[ ${#REFUSES[@]} -gt 0 ]]; then
    print_refuses
    exit 3
  fi
  printf '%s\n' ok
}

cmd_rows_runners() {
  local plan=$1 i
  if [[ ! -f "$plan" ]]; then
    usage
    exit 2
  fi
  reset_row_state
  load_map "$plan"
  for ((i = 0; i < ROW_N; i++)); do
    [[ ${ROW_UNSCHED[$i]} -eq 1 ]] && continue
    if [[ "${ROW_TIER[$i]}" == INVALID ]]; then
      refuse_tier "${ROW_ID[$i]}" "${ROW_TIER_RAW[$i]}"
      ROW_BAD[$i]=1
    elif [[ "${ROW_RUNNER[$i]}" == INVALID ]]; then
      refuse "${ROW_ID[$i]}: invalid Runner"
      ROW_BAD[$i]=1
    fi
  done
  if [[ ${#REFUSES[@]} -gt 0 ]]; then
    print_refuses
    exit 3
  fi
  for ((i = 0; i < ROW_N; i++)); do
    [[ ${ROW_UNSCHED[$i]} -eq 1 ]] && continue
    printf '%s\t%s\n' "${ROW_ID[$i]}" "${ROW_RUNNER[$i]}"
  done
}

cmd_rows() {
  local reexecute=0 lint=0 runners=0 plan backend status
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --reexecute) reexecute=1; shift ;;
      --lint) lint=1; shift ;;
      --runners) runners=1; shift ;;
      *) break ;;
    esac
  done
  if [[ $lint -eq 1 ]]; then
    if [[ $reexecute -eq 1 || $runners -eq 1 || $# -ne 1 ]]; then
      usage
      exit 2
    fi
    cmd_rows_lint "$1"
    return
  fi
  if [[ $runners -eq 1 ]]; then
    if [[ $reexecute -eq 1 || $# -ne 1 ]]; then
      usage
      exit 2
    fi
    cmd_rows_runners "$1"
    return
  fi
  if [[ $# -lt 2 ]]; then
    usage
    exit 2
  fi
  plan=$1
  backend=$2
  shift 2
  if ! valid_backend "$backend"; then
    usage
    exit 2
  fi
  if [[ ! -f "$plan" ]]; then
    usage
    exit 2
  fi
  if [[ "$backend" != "claude-code" ]] && ! tool_enabled "$backend"; then
    printf '%s\n' "REFUSE: delegate:${backend} is disabled" >&2
    exit 3
  fi
  BACKEND=$backend
  REQ=("$@")
  reset_row_state
  load_map "$plan"
  parse_done "$plan"
  status=$(execution_status_of "$plan")
  if [[ $reexecute -eq 1 || "$status" == completed ]]; then
    KEEP_DONE=1
  else
    KEEP_DONE=0
  fi
  check_unknown
  if [[ ${#REFUSES[@]} -eq 0 ]]; then
    validate_rows
  fi
  if [[ ${#REFUSES[@]} -eq 0 ]]; then
    local i
    for ((i = 0; i < ROW_N; i++)); do
      consider_row "$i"
    done
  fi
  if [[ ${#REFUSES[@]} -eq 0 ]]; then
    check_selected_review_tools
    check_deps
    check_overlap
  fi
  if [[ ${#REFUSES[@]} -gt 0 ]]; then
    print_refuses
    exit 3
  fi
  if [[ ${#SEL[@]} -eq 0 ]]; then
    if [[ "$BACKEND" == claude-code ]]; then
      emit_json
      return
    fi
    printf '%s\n' "REFUSE: no rows routed to delegate:${BACKEND}" >&2
    exit 3
  fi
  emit_json
}

# --- writers (start / batch / terminal) ---

MODEL_RE='^[A-Za-z0-9][A-Za-z0-9 ._:/()+-]{0,63}$'
OUT_TMP=""
SPEC_TMP=""

remove_out_tmp() {
  if [[ -n "${OUT_TMP:-}" ]]; then
    rm -f "$OUT_TMP"
    OUT_TMP=""
  fi
  if [[ -n "${SPEC_TMP:-}" ]]; then
    rm -f "$SPEC_TMP"
    SPEC_TMP=""
  fi
}
trap remove_out_tmp EXIT

die_usage() {
  usage
  exit 2
}

require_plan_file() {
  local plan=$1
  if [[ -z "$plan" || ! -f "$plan" ]]; then
    die_usage
  fi
}

require_skill() {
  local id
  case "$1" in
    execute-plan | review) ;;
    execute-via-*)
      id=${1#execute-via-}
      in_list "$id" "$REG_DELEGATES" || die_usage
      ;;
    *) die_usage ;;
  esac
}

is_iso_ts() {
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

require_iso_ts() {
  if ! is_iso_ts "$1"; then
    die_usage
  fi
}

now_ts() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

single_line() {
  local s=$1
  s=${s//$'\r'/}
  s=${s//$'\n'/ }
  printf '%s' "$s"
}

# Sets REPLY.
yaml_quote() {
  local s=$1
  s=${s//$'\r'/}
  s=${s//$'\n'/ }
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  REPLY="\"$s\""
}

# Sets REPLY.
escape_cell() {
  local s=$1
  s=${s//$'\r'/}
  s=${s//$'\n'/ }
  s=${s//|/\\|}
  REPLY=$s
}

normalize_resolved() {
  local model=$1
  if [[ "$model" =~ $MODEL_RE && "$model" != null && -n "$model" ]]; then
    printf '%s' "$model"
  else
    printf '%s' 'auto(unresolved)'
  fi
}

slug_ok() {
  local s=$1
  [[ -n "$s" && "$s" != null && "$s" =~ $MODEL_RE ]]
}

# A single slug or a comma-separated list of slugs. Empty pieces fail.
model_list_ok() {
  local raw=$1 rest part
  rest=$raw
  [[ -n "$rest" ]] || return 1
  while [[ "$rest" == *","* ]]; do
    part=${rest%%,*}
    rest=${rest#*,}
    trim_ws "$part"
    part=$REPLY
    slug_ok "$part" || return 1
  done
  trim_ws "$rest"
  part=$REPLY
  slug_ok "$part"
}

note_blocks_completed() {
  case "$1" in
    "out of step-scope"*) return 0 ;;
    *) return 1 ;;
  esac
}

load_rows_json() {
  local spec=$1
  if [[ -z "$spec" ]]; then
    die_usage
  fi
  if [[ -f "$spec" ]]; then
    ROWS_JSON=$(cat "$spec")
  else
    ROWS_JSON=$spec
  fi
  SEL_IDS=()
  SKIP_IDS=()
  SKIP_NOTES=()
  BLOCKED_IDS=""
  # One line per value, tagged by its first letter; "ok" comes first when the
  # shape is right. Notes become one table cell, so their newlines are spaces.
  local parsed line
  parsed=$(jq -r '
    def one_line: tostring | sub("\n+$"; "") | split("\r") | join("") | split("\n") | join(" ");
    if type == "object" and (.selected | type == "array") and (.skipped | type == "array") then
      "ok",
      (.selected[] | .id // empty | tostring | split("\n")[] | "s" + .),
      (.blocked[]? | .id // empty | tostring | split("\n")[] | "b" + .),
      (.skipped[] | (.id // empty | one_line | select(length > 0)) as $id | "k" + $id, "n" + (.note // "" | one_line))
    else empty end' <<<"$ROWS_JSON") || parsed=""
  if [[ "$parsed" != ok* ]]; then
    echo "usage: plan-status.sh: rows-json must be a file or a JSON object with selected and skipped" >&2
    exit 2
  fi
  while IFS= read -r line; do
    case "$line" in
      s?*) SEL_IDS+=("${line#s}") ;;
      b*) BLOCKED_IDS+="${line#b}"$'\n' ;;
      k*) SKIP_IDS+=("${line#k}") ;;
      n*) SKIP_NOTES+=("${line#n}") ;;
    esac
  done <<<"$parsed"
}

read_plan_lines() {
  local plan=$1 line
  LINES=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    LINES+=("$line")
  done <"$plan"
}

# Frontmatter started_at / runs, plus the existing log's ### Run history.
extract_plan_state() {
  local i j line val
  local n=${#LINES[@]}
  HAS_FM=0
  FM_CLOSE=-1
  EXEC_S=-1
  EXEC_E=-1
  HAS_STARTED=0
  OLD_STARTED=""
  HAS_COMPLETED=0
  OLD_COMPLETED=""
  RUNS_LINES=()
  LOG_S=-1
  LOG_E=$n
  HIST=()
  if [[ $n -gt 0 && ${LINES[0]} =~ ^---[[:space:]]*$ ]]; then
    HAS_FM=1
    for ((i = 1; i < n; i++)); do
      if [[ ${LINES[$i]} =~ ^---[[:space:]]*$ ]]; then
        FM_CLOSE=$i
        break
      fi
    done
    if [[ $FM_CLOSE -lt 0 ]]; then
      echo "usage: plan-status.sh: unclosed frontmatter" >&2
      exit 2
    fi
    for ((i = 1; i < FM_CLOSE; i++)); do
      if [[ ${LINES[$i]} =~ ^execution:[[:space:]]*(#.*)?$ ]]; then
        EXEC_S=$i
        EXEC_E=$FM_CLOSE
        for ((j = i + 1; j < FM_CLOSE; j++)); do
          if [[ ${LINES[$j]} =~ ^[^[:space:]#] ]]; then
            EXEC_E=$j
            break
          fi
        done
        break
      fi
    done
  fi
  if [[ $EXEC_S -ge 0 ]]; then
    local in_runs=0
    for ((i = EXEC_S + 1; i < EXEC_E; i++)); do
      line=${LINES[$i]}
      if [[ $in_runs -eq 0 && $line =~ ^[[:space:]]+runs: ]]; then
        in_runs=1
      fi
      if [[ $in_runs -eq 1 ]]; then
        RUNS_LINES+=("$line")
        continue
      fi
      if [[ $line =~ ^[[:space:]]+started_at:[[:space:]]*(.*)$ ]]; then
        unquote_scalar "${BASH_REMATCH[1]}"
        val=$REPLY
        case "$val" in
          "" | null | "~" | "''") ;;
          *)
            HAS_STARTED=1
            OLD_STARTED=$val
            ;;
        esac
      elif [[ $line =~ ^[[:space:]]+completed_at:[[:space:]]*(.*)$ ]]; then
        unquote_scalar "${BASH_REMATCH[1]}"
        val=$REPLY
        case "$val" in
          "" | null | "~" | "''") ;;
          *)
            HAS_COMPLETED=1
            OLD_COMPLETED=$val
            ;;
        esac
      fi
    done
  fi
  local body_start=0
  if [[ $HAS_FM -eq 1 ]]; then
    body_start=$((FM_CLOSE + 1))
  fi
  for ((i = body_start; i < n; i++)); do
    h2_title "${LINES[$i]}"
    if [[ "$REPLY" == "Execution log" ]]; then
      LOG_S=$i
      LOG_E=$n
      for ((j = i + 1; j < n; j++)); do
        if is_h2 "${LINES[$j]}"; then
          LOG_E=$j
          break
        fi
      done
      break
    fi
  done
  if [[ $LOG_S -ge 0 ]]; then
    local seen=0
    for ((i = LOG_S; i < LOG_E; i++)); do
      case ${LINES[$i]} in
        "### Run"*) seen=1 ;;
      esac
      if [[ $seen -eq 1 ]]; then
        HIST+=("${LINES[$i]}")
      fi
    done
    trim_hist
  fi
}

trim_hist() {
  local i last_non=-1
  local -a kept=()
  if [[ ${#HIST[@]} -eq 0 ]]; then
    return
  fi
  for ((i = 0; i < ${#HIST[@]}; i++)); do
    if [[ -n ${HIST[$i]} ]]; then
      last_non=$i
    fi
  done
  if [[ $last_non -lt 0 ]]; then
    HIST=()
    return
  fi
  for ((i = 0; i <= last_non; i++)); do
    kept+=("${HIST[$i]}")
  done
  HIST=("${kept[@]}")
}

load_map_ids() {
  local plan=$1 i
  REFUSES=()
  ROW_N=0
  ROW_ID=()
  ROW_TIER=()
  ROW_TIER_RAW=()
  ROW_RUNNER=()
  ROW_WAVE=()
  ROW_DEP=()
  ROW_FILES=()
  ROW_FILES_RAW=()
  ROW_ACC=()
  ROW_MODEL=()
  ROW_REVIEW=()
  ROW_UNSCHED=()
  ROW_BAD=()
  MAP_IDS=()
  load_map "$plan"
  for ((i = 0; i < ROW_N; i++)); do
    MAP_IDS+=("${ROW_ID[$i]}")
  done
}

parse_log_state() {
  local file=$1 line in=0 intable=0
  local id_col=-1 st_col=-1 note_col=-1 id st note
  OLD_N=0
  OLD_ID=()
  OLD_ST=()
  OLD_NOTE=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    if [[ $in -eq 0 ]]; then
      if is_h2 "$line"; then
        h2_title "$line"
        if [[ "$REPLY" == "Execution log" ]]; then
          in=1
        fi
      fi
      continue
    fi
    if is_h2 "$line"; then
      break
    fi
    if [[ $intable -eq 0 ]]; then
      case "$line" in
        '|'*) ;;
        *) continue ;;
      esac
      if is_separator_line "$line"; then
        continue
      fi
      split_row "$line"
      read_header
      header_index "id"; id_col=$REPLY
      header_index "status"; st_col=$REPLY
      header_index "notes"; note_col=$REPLY
      intable=1
      continue
    fi
    case "$line" in
      '|'*) ;;
      *) break ;;
    esac
    if is_separator_line "$line"; then
      continue
    fi
    split_row "$line"
    if [[ $id_col -lt 0 || $st_col -lt 0 ]]; then
      continue
    fi
    if [[ $id_col -ge ${#CELLS[@]} || $st_col -ge ${#CELLS[@]} ]]; then
      continue
    fi
    id=${CELLS[$id_col]}
    st=${CELLS[$st_col]}
    note=""
    if [[ $note_col -ge 0 && $note_col -lt ${#CELLS[@]} ]]; then
      note=${CELLS[$note_col]}
    fi
    if [[ -z "$id" ]]; then
      continue
    fi
    OLD_ID[$OLD_N]=$id
    OLD_ST[$OLD_N]=$st
    OLD_NOTE[$OLD_N]=$note
    OLD_N=$((OLD_N + 1))
  done <"$file"
}

map_has() {
  local id=$1 i
  for ((i = 0; i < ${#MAP_IDS[@]}; i++)); do
    if [[ ${MAP_IDS[$i]} == "$id" ]]; then
      return 0
    fi
  done
  return 1
}

require_known() {
  local id
  for id in "$@"; do
    if ! map_has "$id"; then
      echo "usage: plan-status.sh: unknown ID $id" >&2
      exit 2
    fi
  done
}

# Sets REPLY.
unquote_scalar() {
  local val
  trim_ws "$1"
  val=$REPLY
  val=${val%%[[:space:]]#*}
  trim_ws "$val"
  val=$REPLY
  if [[ $val == \"*\" ]]; then
    val=${val#\"}
    val=${val%\"}
  elif [[ $val == \'*\' ]]; then
    val=${val#\'}
    val=${val%\'}
  fi
  REPLY=$val
}

init_new_from_old() {
  local i j st note
  NEW_ST=()
  NEW_NOTE=()
  for ((i = 0; i < ${#MAP_IDS[@]}; i++)); do
    st=pending
    note=""
    for ((j = 0; j < OLD_N; j++)); do
      if [[ ${OLD_ID[$j]} == "${MAP_IDS[$i]}" ]]; then
        if [[ -n ${OLD_ST[$j]} ]]; then
          st=${OLD_ST[$j]}
          note=${OLD_NOTE[$j]}
        fi
        break
      fi
    done
    NEW_ST+=("$st")
    NEW_NOTE+=("$note")
  done
}

row_index() {
  local id=$1 i
  for ((i = 0; i < ${#MAP_IDS[@]}; i++)); do
    if [[ ${MAP_IDS[$i]} == "$id" ]]; then
      printf '%s' "$i"
      return 0
    fi
  done
  return 1
}

set_row_status() {
  local id=$1 st=$2 clear_note=$3 idx
  idx=$(row_index "$id") || return 1
  NEW_ST[$idx]=$st
  if [[ "$clear_note" -eq 1 ]]; then
    NEW_NOTE[$idx]=""
  fi
}

id_in_sel() {
  local id=$1 s
  if [[ ${#SEL_IDS[@]} -eq 0 ]]; then
    return 1
  fi
  for s in "${SEL_IDS[@]}"; do
    if [[ "$s" == "$id" ]]; then
      return 0
    fi
  done
  return 1
}

skip_note_for() {
  local id=$1 i
  for ((i = 0; i < ${#SKIP_IDS[@]}; i++)); do
    if [[ ${SKIP_IDS[$i]} == "$id" ]]; then
      printf '%s' "${SKIP_NOTES[$i]}"
      return 0
    fi
  done
  return 1
}

recalc_progress() {
  local i
  STEPS_TOTAL=${#MAP_IDS[@]}
  STEPS_DONE=0
  for ((i = 0; i < STEPS_TOTAL; i++)); do
    case ${NEW_ST[$i]} in
      done) STEPS_DONE=$((STEPS_DONE + 1)) ;;
      skipped)
        # An out-of-step-scope skip is unfinished work, not progress.
        if ! note_blocks_completed "${NEW_NOTE[$i]}"; then
          STEPS_DONE=$((STEPS_DONE + 1))
        fi
        ;;
    esac
  done
  if [[ "$STEPS_TOTAL" -eq 0 ]]; then
    PROG=0
  else
    PROG=$(( (100 * STEPS_DONE + STEPS_TOTAL / 2) / STEPS_TOTAL ))
  fi
}

rows_satisfy_completed() {
  local i
  if [[ "$STEPS_TOTAL" -eq 0 ]]; then
    return 1
  fi
  for ((i = 0; i < STEPS_TOTAL; i++)); do
    case ${NEW_ST[$i]} in
      done) ;;
      skipped)
        if note_blocks_completed "${NEW_NOTE[$i]}"; then
          return 1
        fi
        ;;
      *) return 1 ;;
    esac
  done
  return 0
}

selected_any_done() {
  local s idx
  if [[ ${#SEL_IDS[@]} -eq 0 ]]; then
    return 1
  fi
  for s in "${SEL_IDS[@]}"; do
    idx=$(row_index "$s") || continue
    if [[ ${NEW_ST[$idx]} == "done" ]]; then
      return 0
    fi
  done
  return 1
}

apply_start_rows() {
  local reexecute=$1 i id note oldst
  for ((i = 0; i < ${#MAP_IDS[@]}; i++)); do
    id=${MAP_IDS[$i]}
    oldst=${NEW_ST[$i]}
    if id_in_sel "$id"; then
      if [[ "$reexecute" -eq 0 && "$oldst" == "done" ]]; then
        continue
      fi
      NEW_ST[$i]=pending
      NEW_NOTE[$i]=""
      continue
    fi
    if note=$(skip_note_for "$id"); then
      if [[ "$oldst" == "done" ]]; then
        continue
      fi
      NEW_ST[$i]=skipped
      NEW_NOTE[$i]=$note
    fi
  done
}

apply_done_ids() {
  local id
  if [[ $# -eq 0 ]]; then
    return
  fi
  for id in "$@"; do
    set_row_status "$id" "done" 0
  done
}

apply_failed_ids() {
  local id
  if [[ $# -eq 0 ]]; then
    return
  fi
  for id in "$@"; do
    set_row_status "$id" failed 0
  done
}

mark_selected_done() {
  local s idx
  if [[ ${#SEL_IDS[@]} -eq 0 ]]; then
    return
  fi
  for s in "${SEL_IDS[@]}"; do
    idx=$(row_index "$s") || continue
    case $'\n'"$BLOCKED_IDS"$'\n' in
      *$'\n'"$s"$'\n'*) continue ;;
    esac
    if [[ ${NEW_ST[$idx]} != skipped ]]; then
      set_row_status "$s" "done" 0
    fi
  done
}

mark_selected_failed_unless_done() {
  local s idx
  if [[ ${#SEL_IDS[@]} -eq 0 ]]; then
    return
  fi
  for s in "${SEL_IDS[@]}"; do
    idx=$(row_index "$s") || continue
    case $'\n'"$BLOCKED_IDS"$'\n' in
      *$'\n'"$s"$'\n'*) continue ;;
    esac
    if [[ ${NEW_ST[$idx]} != "done" && ${NEW_ST[$idx]} != skipped ]]; then
      NEW_ST[$idx]=failed
    fi
  done
}

emit_line() {
  printf '%s\n' "$1" >>"$OUT_TMP"
}

emit_exec_block() {
  local status=$1 pct=$2 done_n=$3 total=$4 skill=$5 started=$6 updated=$7 completed=$8 append_run=$9
  emit_line "execution:"
  emit_line "  status: $status"
  emit_line "  progress_pct: $pct"
  emit_line "  steps_done: $done_n"
  emit_line "  steps_total: $total"
  emit_line "  last_skill: $skill"
  yaml_quote "$started"
  emit_line "  started_at: $REPLY"
  yaml_quote "$updated"
  emit_line "  updated_at: $REPLY"
  if [[ -n "$completed" ]]; then
    yaml_quote "$completed"
    emit_line "  completed_at: $REPLY"
  else
    emit_line "  completed_at: null"
  fi
  local i have_runs=0 placeholder=0
  if [[ ${#RUNS_LINES[@]} -gt 0 ]]; then
    have_runs=1
    if [[ ${#RUNS_LINES[@]} -eq 1 ]]; then
      case ${RUNS_LINES[0]} in
        "  runs:" | "  runs: []" | "  runs: null") placeholder=1 ;;
      esac
    fi
  fi
  if [[ "$append_run" -ne 1 ]]; then
    if [[ $have_runs -eq 1 ]]; then
      for ((i = 0; i < ${#RUNS_LINES[@]}; i++)); do
        emit_line "${RUNS_LINES[$i]}"
      done
    fi
    return
  fi
  if [[ $have_runs -eq 0 || $placeholder -eq 1 ]]; then
    emit_line "  runs:"
  else
    for ((i = 0; i < ${#RUNS_LINES[@]}; i++)); do
      emit_line "${RUNS_LINES[$i]}"
    done
  fi
  emit_line "    - skill: $RUN_SKILL"
  emit_line "      backend: $RUN_BACKEND"
  yaml_quote "$RUN_REQUESTED"
  emit_line "      model_requested: $REPLY"
  yaml_quote "$RUN_RESOLVED"
  emit_line "      model_resolved: $REPLY"
  yaml_quote "$RUN_EFFORT"
  emit_line "      effort: $REPLY"
  yaml_quote "$RUN_STARTED"
  emit_line "      started_at: $REPLY"
  yaml_quote "$updated"
  emit_line "      ended_at: $REPLY"
  emit_line "      tokens_in: $RUN_TOKENS_IN"
  emit_line "      tokens_cached: $RUN_TOKENS_CACHED"
  emit_line "      tokens_out: $RUN_TOKENS_OUT"
  emit_line "      review_findings: $RUN_FINDINGS"
  emit_line "      fix_loops: $RUN_LOOPS"
  if [[ "$RUN_FALLBACK" == null ]]; then
    emit_line "      fallback: null"
  else
    yaml_quote "$RUN_FALLBACK"
    emit_line "      fallback: $REPLY"
  fi
  emit_line "      outcome: $RUN_OUTCOME"
}

emit_run_md() {
  local fb=$RUN_FALLBACK
  if [[ "$fb" == null ]]; then
    fb=none
  fi
  emit_line "### Run ${NOW_TS} (${RUN_SKILL})"
  emit_line "- Outcome: ${RUN_OUTCOME}"
  emit_line "- Run: backend=${RUN_BACKEND} model=${RUN_REQUESTED}→${RUN_RESOLVED} effort=${RUN_EFFORT} findings=${RUN_FINDINGS} fix_loops=${RUN_LOOPS} fallback=${fb} tokens_in=${RUN_TOKENS_IN} tokens_cached=${RUN_TOKENS_CACHED} tokens_out=${RUN_TOKENS_OUT} (${RUN_STARTED}→${NOW_TS})"
  if [[ -n "$RUN_NOTES" ]]; then
    emit_line "- Notes: ${RUN_NOTES}"
  else
    emit_line "- Notes:"
  fi
}

emit_review_md() {
  emit_line "### Run ${NOW_TS} (review)"
  emit_line "- Outcome: ${RUN_OUTCOME}"
  emit_line "- Run: runner=${RUN_RUNNER} findings=${RUN_FINDINGS}"
  if [[ -n "$RUN_NOTES" ]]; then
    emit_line "- Notes: ${RUN_NOTES}"
  else
    emit_line "- Notes:"
  fi
}

emit_log_section() {
  local i note append_run=$1
  emit_line "## Execution log"
  emit_line ""
  emit_line "- **Overall:** ${NEW_STATUS} — ${PROG}% (${STEPS_DONE}/${STEPS_TOTAL})"
  emit_line "- **Last skill:** ${SKILL}"
  emit_line "- **Updated:** ${NOW_TS}"
  emit_line ""
  emit_line "| ID | Status | Notes |"
  emit_line "| --- | --- | --- |"
  for ((i = 0; i < ${#MAP_IDS[@]}; i++)); do
    escape_cell "${NEW_NOTE[$i]}"
    note=$REPLY
    if [[ -n "$note" ]]; then
      printf '| %s | %s | %s |\n' "${MAP_IDS[$i]}" "${NEW_ST[$i]}" "$note" >>"$OUT_TMP"
    else
      printf '| %s | %s | |\n' "${MAP_IDS[$i]}" "${NEW_ST[$i]}" >>"$OUT_TMP"
    fi
  done
  if [[ ${#HIST[@]} -gt 0 ]]; then
    emit_line ""
    for ((i = 0; i < ${#HIST[@]}; i++)); do
      emit_line "${HIST[$i]}"
    done
  fi
  if [[ "$append_run" -eq 1 ]]; then
    emit_line ""
    emit_run_md
  elif [[ "$append_run" -eq 2 ]]; then
    emit_line ""
    emit_review_md
  fi
  emit_line ""
}

# mktemp is 0600. Copy the plan's mode onto the temp before mv, or a tracked
# plan flips 0644 → 0600 (core.filemode). 0600 is kept only when the source is.
apply_source_mode() {
  local src=$1 dest=$2 mode=""
  if mode=$(stat -c %a "$src" 2>/dev/null); then
    :
  elif mode=$(stat -f %OLp "$src" 2>/dev/null); then
    :
  else
    echo "plan-status.sh: cannot read mode of $src" >&2
    exit 2
  fi
  case "$mode" in
    [0-7][0-7][0-7] | [0-7][0-7][0-7][0-7]) ;;
    *)
      echo "plan-status.sh: cannot read mode of $src" >&2
      exit 2
      ;;
  esac
  chmod "$mode" "$dest"
}

# One temp file, then mv. Non-execution frontmatter lines are copied unchanged.
commit_write() {
  local plan=$1 status=$2 skill=$3 now=$4 started=$5 completed=$6 append_run=$7
  local i k anchor insert_k
  local -a keep=()
  NEW_STATUS=$status
  SKILL=$skill
  NOW_TS=$now
  remove_out_tmp
  OUT_TMP=$(mktemp "$(dirname "$plan")/.plan-status.XXXXXX")
  local body_start=0
  if [[ $HAS_FM -eq 1 ]]; then
    local end_pre=$FM_CLOSE
    if [[ $EXEC_S -ge 0 ]]; then
      end_pre=$EXEC_S
    fi
    for ((i = 0; i < end_pre; i++)); do
      emit_line "${LINES[$i]}"
    done
    emit_exec_block "$status" "$PROG" "$STEPS_DONE" "$STEPS_TOTAL" "$skill" "$started" "$now" "$completed" "$append_run"
    local rest=$FM_CLOSE
    if [[ $EXEC_S -ge 0 ]]; then
      rest=$EXEC_E
    fi
    for ((i = rest; i <= FM_CLOSE; i++)); do
      emit_line "${LINES[$i]}"
    done
    body_start=$((FM_CLOSE + 1))
  else
    emit_line "---"
    emit_exec_block "$status" "$PROG" "$STEPS_DONE" "$STEPS_TOTAL" "$skill" "$started" "$now" "$completed" "$append_run"
    emit_line "---"
    body_start=0
  fi
  for ((i = body_start; i < ${#LINES[@]}; i++)); do
    if [[ $LOG_S -ge 0 && $i -ge $LOG_S && $i -lt $LOG_E ]]; then
      continue
    fi
    keep+=("$i")
  done
  anchor=-1
  for ((k = 0; k < ${#keep[@]}; k++)); do
    h2_title "${LINES[${keep[$k]}]}"
    if [[ "$REPLY" == "Execution map" ]]; then
      anchor=$k
      break
    fi
  done
  if [[ $anchor -lt 0 ]]; then
    for ((k = 0; k < ${#keep[@]}; k++)); do
      h2_title "${LINES[${keep[$k]}]}"
      if [[ "$REPLY" == "Implementation steps" ]]; then
        anchor=$k
        break
      fi
    done
  fi
  insert_k=${#keep[@]}
  if [[ $anchor -ge 0 ]]; then
    for ((k = anchor + 1; k < ${#keep[@]}; k++)); do
      if is_h2 "${LINES[${keep[$k]}]}"; then
        insert_k=$k
        break
      fi
    done
  fi
  for ((k = 0; k < ${#keep[@]}; k++)); do
    if [[ $k -eq $insert_k ]]; then
      emit_log_section "$append_run"
    fi
    emit_line "${LINES[${keep[$k]}]}"
  done
  if [[ $insert_k -eq ${#keep[@]} ]]; then
    emit_log_section "$append_run"
  fi
  apply_source_mode "$plan" "$OUT_TMP"
  mv "$OUT_TMP" "$plan"
  OUT_TMP=""
}

prepare_write() {
  local plan=$1
  read_plan_lines "$plan"
  extract_plan_state
  load_map_ids "$plan"
  parse_log_state "$plan"
  init_new_from_old
}

check_sel_and_skip_known() {
  if [[ ${#SEL_IDS[@]} -gt 0 ]]; then
    require_known "${SEL_IDS[@]}"
  fi
  if [[ ${#SKIP_IDS[@]} -gt 0 ]]; then
    require_known "${SKIP_IDS[@]}"
  fi
}

started_or_now() {
  local now=$1
  if [[ $HAS_STARTED -eq 1 ]]; then
    printf '%s' "$OLD_STARTED"
  else
    printf '%s' "$now"
  fi
}

cmd_start() {
  local plan skill rows now="" reexecute=0 started
  if [[ $# -lt 3 ]]; then
    die_usage
  fi
  plan=$1
  skill=$2
  rows=$3
  shift 3
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --reexecute) reexecute=1; shift ;;
      --now)
        [[ $# -ge 2 ]] || die_usage
        now=$2
        shift 2
        ;;
      *) die_usage ;;
    esac
  done
  require_plan_file "$plan"
  require_skill "$skill"
  if [[ -n "$now" ]]; then
    require_iso_ts "$now"
  else
    now=$(now_ts)
  fi
  load_rows_json "$rows"
  local status
  status=$(execution_status_of "$plan")
  if [[ "$reexecute" -eq 0 && "$status" == completed ]]; then
    echo "plan already completed; confirm re-execute" >&2
    exit 4
  fi
  prepare_write "$plan"
  check_sel_and_skip_known
  apply_start_rows "$reexecute"
  recalc_progress
  started=$(started_or_now "$now")
  commit_write "$plan" "in-progress" "$skill" "$now" "$started" "" 0
}

cmd_batch() {
  local plan skill now="" sid snote i idx
  local -a done_ids=() failed_ids=() skip_ids=() skip_notes=()
  if [[ $# -lt 2 ]]; then
    die_usage
  fi
  plan=$1
  skill=$2
  shift 2
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --now)
        [[ $# -ge 2 ]] || die_usage
        now=$2
        shift 2
        ;;
      --done)
        shift
        while [[ $# -gt 0 && "$1" != --* ]]; do
          done_ids+=("$1")
          shift
        done
        ;;
      --failed)
        shift
        while [[ $# -gt 0 && "$1" != --* ]]; do
          failed_ids+=("$1")
          shift
        done
        ;;
      --skipped)
        [[ $# -ge 4 ]] || die_usage
        shift
        sid=$1
        shift
        [[ "${1:-}" == "--note" ]] || die_usage
        shift
        snote=$1
        shift
        skip_ids+=("$sid")
        skip_notes+=("$snote")
        ;;
      *) die_usage ;;
    esac
  done
  require_plan_file "$plan"
  require_skill "$skill"
  if [[ -n "$now" ]]; then
    require_iso_ts "$now"
  else
    now=$(now_ts)
  fi
  if [[ ${#done_ids[@]} -eq 0 && ${#failed_ids[@]} -eq 0 && ${#skip_ids[@]} -eq 0 ]]; then
    die_usage
  fi
  prepare_write "$plan"
  if [[ ${#done_ids[@]} -gt 0 ]]; then
    require_known "${done_ids[@]}"
  fi
  if [[ ${#failed_ids[@]} -gt 0 ]]; then
    require_known "${failed_ids[@]}"
  fi
  if [[ ${#skip_ids[@]} -gt 0 ]]; then
    require_known "${skip_ids[@]}"
  fi
  if [[ ${#failed_ids[@]} -gt 0 ]]; then
    apply_failed_ids "${failed_ids[@]}"
  fi
  if [[ ${#done_ids[@]} -gt 0 ]]; then
    apply_done_ids "${done_ids[@]}"
  fi
  for ((i = 0; i < ${#skip_ids[@]}; i++)); do
    idx=$(row_index "${skip_ids[$i]}")
    if [[ ${NEW_ST[$idx]} == "done" ]]; then
      continue
    fi
    NEW_ST[$idx]=skipped
    NEW_NOTE[$idx]=${skip_notes[$i]}
  done
  recalc_progress
  local status started
  status=$(execution_status_of "$plan")
  case "$status" in
    in-progress | partial | failed | aborted | completed) ;;
    *) status="in-progress" ;;
  esac
  started=$(started_or_now "$now")
  local completed=""
  if [[ "$status" == completed ]]; then
    if [[ $HAS_COMPLETED -eq 1 ]]; then
      completed=$OLD_COMPLETED
    else
      completed=$now
    fi
  fi
  commit_write "$plan" "$status" "$skill" "$now" "$started" "$completed" 0
}

require_count() {
  [[ "$1" =~ ^[0-9]+$ ]] || die_usage
}

cmd_terminal() {
  local plan skill rows now="" outcome="" backend="" requested="" resolved_raw="" effort=""
  local started_run="" findings="" loops="" fallback="" notes="" usage_json=""
  local tokens_in=null tokens_cached=null tokens_out=null
  local -a done_ids=()
  local saw_fallback=0 saw_outcome=0 saw_backend=0 saw_requested=0 saw_resolved=0
  local saw_effort=0 saw_started=0 saw_findings=0 saw_loops=0 deferred=0
  if [[ $# -lt 3 ]]; then
    die_usage
  fi
  plan=$1
  skill=$2
  rows=$3
  shift 3
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --now)
        [[ $# -ge 2 ]] || die_usage
        now=$2
        shift 2
        ;;
      --outcome)
        [[ $# -ge 2 ]] || die_usage
        outcome=$2
        saw_outcome=1
        shift 2
        ;;
      --backend)
        [[ $# -ge 2 ]] || die_usage
        backend=$2
        saw_backend=1
        shift 2
        ;;
      --model-requested)
        [[ $# -ge 2 ]] || die_usage
        requested=$2
        saw_requested=1
        shift 2
        ;;
      --model-resolved)
        [[ $# -ge 2 ]] || die_usage
        resolved_raw=$2
        saw_resolved=1
        shift 2
        ;;
      --effort)
        [[ $# -ge 2 ]] || die_usage
        effort=$2
        saw_effort=1
        shift 2
        ;;
      --started)
        [[ $# -ge 2 ]] || die_usage
        started_run=$2
        saw_started=1
        shift 2
        ;;
      --findings)
        [[ $# -ge 2 ]] || die_usage
        findings=$2
        saw_findings=1
        shift 2
        ;;
      --fix-loops)
        [[ $# -ge 2 ]] || die_usage
        loops=$2
        saw_loops=1
        shift 2
        ;;
      --fallback)
        [[ $# -ge 2 ]] || die_usage
        fallback=$2
        saw_fallback=1
        shift 2
        ;;
      --usage)
        [[ $# -ge 2 ]] || die_usage
        usage_json=$2
        shift 2
        ;;
      --notes)
        [[ $# -ge 2 ]] || die_usage
        notes=$2
        shift 2
        ;;
      --done)
        shift
        while [[ $# -gt 0 && "$1" != --* ]]; do
          done_ids+=("$1")
          shift
        done
        ;;
      --deferred-review)
        deferred=1
        shift
        ;;
      *) die_usage ;;
    esac
  done
  require_plan_file "$plan"
  require_skill "$skill"
  if [[ $saw_outcome -eq 0 || $saw_backend -eq 0 || $saw_requested -eq 0 || $saw_resolved -eq 0 \
    || $saw_effort -eq 0 || $saw_started -eq 0 || $saw_findings -eq 0 || $saw_loops -eq 0 \
    || $saw_fallback -eq 0 ]]; then
    die_usage
  fi
  case "$outcome" in
    pass | fail | abort) ;;
    *) die_usage ;;
  esac
  if ! valid_backend "$backend"; then
    die_usage
  fi
  require_iso_ts "$started_run"
  require_count "$findings"
  require_count "$loops"
  if [[ -n "$usage_json" ]]; then
    usage_json=$(jq -r '
      def count: . == null or (type == "number" and . >= 0 and . == floor);
      if type == "object" and has("tokens_in") and has("tokens_cached") and has("tokens_out")
        and (.tokens_in | count) and (.tokens_cached | count) and (.tokens_out | count)
      then .tokens_in, .tokens_cached, .tokens_out else empty end' <<<"$usage_json" 2>/dev/null) || die_usage
    [[ -n "$usage_json" ]] || die_usage
    { read -r tokens_in; read -r tokens_cached; read -r tokens_out; } <<<"$usage_json"
  fi
  if [[ -n "$now" ]]; then
    require_iso_ts "$now"
  else
    now=$(now_ts)
  fi
  load_rows_json "$rows"
  prepare_write "$plan"
  check_sel_and_skip_known
  if [[ ${#done_ids[@]} -gt 0 ]]; then
    require_known "${done_ids[@]}"
    apply_done_ids "${done_ids[@]}"
  fi
  case "$outcome" in
    pass)
      if [[ ${#done_ids[@]} -eq 0 && $deferred -eq 0 ]]; then
        mark_selected_done
      fi
      ;;
    fail)
      mark_selected_failed_unless_done
      ;;
  esac
  recalc_progress
  local status completed=""
  case "$outcome" in
    pass)
      if [[ $deferred -eq 1 ]]; then
        status=partial
      elif rows_satisfy_completed; then
        status=completed
      else
        status=partial
      fi
      ;;
    fail)
      status=failed
      ;;
    abort)
      if selected_any_done; then
        status=partial
      else
        status=aborted
      fi
      ;;
  esac
  if [[ "$status" == completed ]]; then
    completed=$now
  fi
  local started
  started=$(started_or_now "$started_run")
  # When the plan has never recorded started_at, this run's --started is that stamp.
  if [[ $HAS_STARTED -eq 0 ]]; then
    started=$started_run
  fi
  RUN_SKILL=$skill
  RUN_BACKEND=$backend
  if [[ "$backend" == claude-code ]]; then
    # `none` = no implementer Task ran (delegate stop, early abort, session-only rows).
    [[ "$requested" == none ]] || model_list_ok "$requested" || die_usage
    [[ "$resolved_raw" == none ]] || model_list_ok "$resolved_raw" || die_usage
    RUN_REQUESTED=$(single_line "$requested")
    RUN_RESOLVED=$(single_line "$resolved_raw")
  else
    RUN_REQUESTED=$(single_line "$requested")
    RUN_RESOLVED=$(normalize_resolved "$resolved_raw")
  fi
  RUN_EFFORT=$(single_line "$effort")
  RUN_STARTED=$started_run
  RUN_FINDINGS=$findings
  RUN_LOOPS=$loops
  RUN_FALLBACK=$(single_line "$fallback")
  RUN_TOKENS_IN=$tokens_in
  RUN_TOKENS_CACHED=$tokens_cached
  RUN_TOKENS_OUT=$tokens_out
  RUN_OUTCOME=$status
  RUN_NOTES=$(single_line "$notes")
  commit_write "$plan" "$status" "$skill" "$now" "$started" "$completed" 1
}

review_refuse_reason() {
  local idx=$1 tier runner review files
  tier=${ROW_TIER[$idx]}
  runner=${ROW_RUNNER[$idx]}
  review=${ROW_REVIEW[$idx]}
  files=${ROW_FILES_RAW[$idx]-}
  if [[ "$tier" != top ]]; then
    printf 'Tier is not top'
    return 1
  fi
  if [[ "$runner" != session ]]; then
    printf 'Runner is not session'
    return 1
  fi
  if ! is_blank_dash "$files"; then
    printf 'Files is not —'
    return 1
  fi
  case "$review" in
    top@*) ;;
    *)
      printf 'Review is not top@*'
      return 1
      ;;
  esac
  return 0
}

cmd_review() {
  local plan id="" now="" outcome="" runner="" findings="" notes=""
  local saw_outcome=0 saw_runner=0 saw_findings=0 saw_notes=0
  local idx reason status started completed row_note
  if [[ $# -lt 1 ]]; then
    die_usage
  fi
  plan=$1
  shift
  if [[ $# -gt 0 && "$1" != --* ]]; then
    id=$1
    shift
  fi
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --outcome)
        [[ $# -ge 2 ]] || die_usage
        outcome=$2
        saw_outcome=1
        shift 2
        ;;
      --runner)
        [[ $# -ge 2 ]] || die_usage
        runner=$2
        saw_runner=1
        shift 2
        ;;
      --findings)
        [[ $# -ge 2 ]] || die_usage
        findings=$2
        saw_findings=1
        shift 2
        ;;
      --notes)
        [[ $# -ge 2 ]] || die_usage
        notes=$2
        saw_notes=1
        shift 2
        ;;
      --now)
        [[ $# -ge 2 ]] || die_usage
        now=$2
        shift 2
        ;;
      *) die_usage ;;
    esac
  done
  require_plan_file "$plan"
  require_skill review
  if [[ $saw_outcome -eq 0 || $saw_runner -eq 0 || $saw_findings -eq 0 ]]; then
    die_usage
  fi
  case "$outcome" in
    pass | fail) ;;
    *) die_usage ;;
  esac
  if [[ ! "$runner" =~ ^top@[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
    die_usage
  fi
  require_count "$findings"
  if [[ -n "$now" ]]; then
    require_iso_ts "$now"
  else
    now=$(now_ts)
  fi
  if [[ "$outcome" == pass ]]; then
    row_note="review=${runner} clean"
  else
    row_note="review=${runner} findings=${findings}"
  fi
  if [[ $saw_notes -eq 0 ]]; then
    notes=$row_note
  fi
  prepare_write "$plan"
  if [[ -n "$id" ]]; then
    if ! idx=$(row_index "$id"); then
      printf 'REFUSE: %s: unknown ID\n' "$id" >&2
      exit 3
    fi
    if ! reason=$(review_refuse_reason "$idx"); then
      printf 'REFUSE: %s: %s\n' "$id" "$reason" >&2
      exit 3
    fi
    if [[ "$outcome" == pass ]]; then
      NEW_ST[$idx]="done"
    else
      NEW_ST[$idx]=failed
    fi
    NEW_NOTE[$idx]=$row_note
  fi
  recalc_progress
  if [[ "$outcome" == pass ]] && rows_satisfy_completed; then
    status=completed
  else
    status=partial
  fi
  if [[ "$status" == completed ]]; then
    completed=$now
  else
    completed=""
  fi
  started=$(started_or_now "$now")
  RUN_OUTCOME=$status
  RUN_RUNNER=$runner
  RUN_FINDINGS=$findings
  RUN_NOTES=$(single_line "$notes")
  commit_write "$plan" "$status" review "$now" "$started" "$completed" 2
}

# Replace or insert top-level frontmatter keys. Never creates or changes created_at.
# Other lines, including the execution: block, are copied verbatim.
upsert_top_keys() {
  local plan=$1
  shift
  remove_out_tmp
  OUT_TMP=$(mktemp "$(dirname "$plan")/.plan-status.XXXXXX")
  SPEC_TMP=$(mktemp "${TMPDIR:-/tmp}/plan-status-keys.XXXXXX")
  while [[ $# -ge 2 ]]; do
    printf '%s\t%s\n' "$1" "$2" >>"$SPEC_TMP"
    shift 2
  done
  awk -F '\t' '
    BEGIN { n = 0; fm = 0 }
    NR == FNR { key[n] = $1; val[n] = $2; n++; next }
    FNR == 1 && $0 !~ /^---[[:space:]]*$/ {
      print "---"
      for (i = 0; i < n; i++) printf "%s: \"%s\"\n", key[i], val[i]
      print "---"
      print
      next
    }
    FNR == 1 { fm = 1; print; next }
    fm == 1 && $0 ~ /^execution:[[:space:]]*$/ {
      for (i = 0; i < n; i++) if (!(key[i] in done)) printf "%s: \"%s\"\n", key[i], val[i]
      for (i = 0; i < n; i++) done[key[i]] = 1
      print
      next
    }
    fm == 1 && $0 ~ /^---[[:space:]]*$/ {
      for (i = 0; i < n; i++) if (!(key[i] in done)) printf "%s: \"%s\"\n", key[i], val[i]
      fm = 2
      print
      next
    }
    fm == 1 {
      replaced = 0
      for (i = 0; i < n; i++) {
        if (index($0, key[i] ":") == 1) {
          printf "%s: \"%s\"\n", key[i], val[i]
          done[key[i]] = 1
          replaced = 1
          break
        }
      }
      if (!replaced) print
      next
    }
    { print }
    END {
      if (fm == 1) {
        print "plan-status.sh: unclosed frontmatter" > "/dev/stderr"
        exit 1
      }
    }
  ' "$SPEC_TMP" "$plan" >"$OUT_TMP"
  rm -f "$SPEC_TMP"
  SPEC_TMP=""
  apply_source_mode "$plan" "$OUT_TMP"
  mv "$OUT_TMP" "$plan"
  OUT_TMP=""
}

delete_top_key() {
  local plan=$1 key=$2
  remove_out_tmp
  OUT_TMP=$(mktemp "$(dirname "$plan")/.plan-status.XXXXXX")
  awk -v key="$key" '
    FNR == 1 && $0 !~ /^---[[:space:]]*$/ { fm = 0; print; next }
    FNR == 1 { fm = 1; print; next }
    fm == 1 && $0 ~ /^---[[:space:]]*$/ { fm = 2; print; next }
    fm == 1 && index($0, key ":") == 1 { next }
    { print }
  ' "$plan" >"$OUT_TMP"
  apply_source_mode "$plan" "$OUT_TMP"
  mv "$OUT_TMP" "$plan"
  OUT_TMP=""
}

valid_run_id() {
  local id=$1
  [[ -n "$id" && "$id" != "null" && "$id" != "~" && "$id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

cmd_handoff() {
  local clear=0 plan run_id="" cur
  if [[ "${1:-}" == "--clear" ]]; then
    clear=1
    shift
  elif [[ "${1:-}" == -* ]]; then
    die_usage
  fi
  if [[ $clear -eq 1 ]]; then
    [[ $# -ge 1 && $# -le 2 ]] || die_usage
    plan=$1
    require_plan_file "$plan"
    if [[ $# -eq 2 ]]; then
      run_id=$2
      valid_run_id "$run_id" || die_usage
    fi
    cur=$(frontmatter_top_key "$plan" handoff_run)
    if [[ -z "$cur" ]]; then
      exit 0
    fi
    if [[ -n "$run_id" && "$cur" != "$run_id" ]]; then
      printf 'REFUSE: plan handed off to unattended run %s (expected %s)\n' "$cur" "$run_id" >&2
      exit 3
    fi
    delete_top_key "$plan" handoff_run
    exit 0
  fi
  [[ $# -eq 2 ]] || die_usage
  plan=$1
  run_id=$2
  require_plan_file "$plan"
  valid_run_id "$run_id" || die_usage
  cur=$(frontmatter_top_key "$plan" handoff_run)
  if [[ -n "$cur" ]]; then
    if [[ "$cur" == "$run_id" ]]; then
      exit 0
    fi
    printf 'REFUSE: plan already handed off to unattended run %s\n' "$cur" >&2
    exit 3
  fi
  upsert_top_keys "$plan" handoff_run "$run_id"
}

take_now() {
  local now=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --now)
        [[ $# -ge 2 ]] || die_usage
        now=$2
        shift 2
        ;;
      *) die_usage ;;
    esac
  done
  if [[ -n "$now" ]]; then
    require_iso_ts "$now"
  else
    now=$(now_ts)
  fi
  printf '%s' "$now"
}

cmd_stamp() {
  local plan now bytes sha
  [[ $# -ge 1 ]] || die_usage
  plan=$1
  shift
  require_plan_file "$plan"
  now=$(take_now "$@")
  load_lock_fns
  bytes=$(plan_body "$plan" | wc -c | tr -d '[:space:]')
  sha=$(plan_sha "$plan")
  lower_ascii "$sha"
  sha=$REPLY
  sha=${sha//[[:space:]]/}
  upsert_top_keys "$plan" plan_sha "$sha" approved_at "$now"
  printf '%s\n' "$bytes"
  if [[ "$bytes" -gt 15000 ]]; then
    printf 'WARN: plan body is %s bytes (over 15000)\n' "$bytes" >&2
  fi
}

local_to_utc() {
  local spec=$1 epoch
  # GNU date: parse the wall time in the local zone, then print UTC.
  # `date -u -d` would treat the string as already UTC.
  if epoch=$(date -d "$spec" +%s 2>/dev/null); then
    date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ
    return
  fi
  epoch=$(date -j -f "%Y-%m-%d %H:%M:%S" "$spec" "+%s")
  date -u -r "$epoch" +%Y-%m-%dT%H:%M:%SZ
}

recency_ts() {
  local f=$1 base created yy year
  base=$(basename "$f")
  created=$(frontmatter_top_key "$f" created_at)
  if [[ "$created" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
    printf '%s' "$created"
    return
  fi
  if [[ "$base" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})- ]]; then
    local_to_utc "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} 00:00:00"
    return
  fi
  if [[ "$base" =~ ^([0-9]{2})([0-9]{2})([0-9]{2})([0-9]{2})([0-9]{2})- ]]; then
    yy=$((10#${BASH_REMATCH[1]}))
    year=$((2000 + yy))
    local_to_utc "$(printf '%04d-%s-%s %s:%s:00' "$year" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}")"
    return
  fi
  date -u -r "$f" +%Y-%m-%dT%H:%M:%SZ
}

cmd_recent() {
  local dir=${1:-} f base ts best_ts="" best_path="" tie=0
  [[ -n "$dir" && -d "$dir" ]] || die_usage
  shopt -s nullglob
  for f in "$dir"/*.md; do
    base=$(basename "$f")
    case "$base" in
      *.notes.md) continue ;;
    esac
    [[ -f "$f" ]] || continue
    ts=$(recency_ts "$f")
    if [[ -z "$best_ts" || "$ts" > "$best_ts" ]]; then
      best_ts=$ts
      best_path=$f
      tie=0
    elif [[ "$ts" == "$best_ts" ]]; then
      tie=1
    fi
  done
  shopt -u nullglob
  if [[ -z "$best_path" ]]; then
    echo "usage: plan-status.sh: no plans in $dir" >&2
    exit 2
  fi
  if [[ $tie -eq 1 ]]; then
    echo "tie" >&2
    exit 3
  fi
  printf '%s\n' "$best_path"
}

cmd_approve() {
  local plan now key have want
  [[ $# -ge 1 ]] || die_usage
  plan=$1
  shift
  require_plan_file "$plan"
  now=$(take_now "$@")
  check_not_handed_off "$plan"
  load_lock_fns
  key=$(frontmatter_plan_sha "$plan")
  if [[ -z "$key" ]]; then
    exit 3
  fi
  have=$(plan_sha "$plan")
  lower_ascii "$have"
  have=$REPLY
  have=${have//[[:space:]]/}
  lower_ascii "$key"
  want=$REPLY
  if [[ "$have" != "$want" ]]; then
    printf '%s\n' "plan body changed since approval; re-approve with /make-plan update $plan" >&2
    exit 3
  fi
  upsert_top_keys "$plan" gate_b_sha "$want" gate_b_at "$now"
}

# claude-code is the in-process host name. Any other backend must be a
# registry delegate id (enabled or not).
valid_backend() {
  case "$1" in
    claude-code) return 0 ;;
  esac
  in_list "$1" "$REG_DELEGATES"
}

tool_enabled() {
  lower_ascii "$1"
  in_list "$REPLY" "$REG_ENABLED_LC"
}

# Resolve bare review runner name to owning tool id via tiers.sh, caching
# hits in parallel indexed arrays (Bash 3.2). Sets REVIEW_TOOL_LAST.
lookup_review_tool() {
  local bare=$1 i n=${#REVIEW_TOOL_CACHE_K[@]} tool="" line orig_bare=$1
  for ((i = 0; i < n; i++)); do
    if [[ "${REVIEW_TOOL_CACHE_K[$i]}" == "$bare" ]]; then
      REVIEW_TOOL_LAST=${REVIEW_TOOL_CACHE_V[$i]}
      return 0
    fi
  done
  while IFS= read -r line; do
    lower_ascii "$line"
    if [[ "$REPLY" == "top@$bare" ]]; then
      orig_bare=${line#top@}
      break
    fi
  done <<<"$REG_RUNNERS"
  tool=$(bash "$REG_TIERS" runner-tool "$orig_bare") || registry_unavailable "$REG_TIERS"
  REVIEW_TOOL_CACHE_K+=("$bare")
  REVIEW_TOOL_CACHE_V+=("$tool")
  REVIEW_TOOL_LAST=$tool
}

# For top@<x> other than top@session, print the owning tool id (and set
# REVIEW_TOOL_LAST) and return 0 when that tool is disabled; else return 1.
review_tool_disabled() {
  local review=$1 bare=""
  REVIEW_TOOL_LAST=""
  case "$review" in
    top@session) return 1 ;;
    top@*) bare=${review#top@} ;;
    *) return 1 ;;
  esac
  lookup_review_tool "$bare" || return 1
  if ! tool_enabled "$REVIEW_TOOL_LAST"; then
    printf '%s' "$REVIEW_TOOL_LAST"
    return 0
  fi
  return 1
}

# Read delegate ids, review runners, and enabled tools once, in this shell,
# from tiers.sh beside this script. Later $(...) subshells inherit the lists.
# A missing or failing resolver is an environment error (exit 2, not the exit 3
# plan-body refusal); there is no built-in list.
registry_unavailable() {
  echo "plan-status.sh: tier registry unavailable: $1" >&2
  exit 2
}

load_registry() {
  local dir tiers lists tag value
  dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  tiers="$dir/tiers.sh"
  [[ -f "$tiers" ]] || registry_unavailable "$tiers"
  REG_TIERS="$tiers"
  lists=$(bash "$tiers" lists) || registry_unavailable "$tiers"
  REG_DELEGATES=""
  REG_RUNNERS=""
  REG_ENABLED=""
  while IFS=$'\t' read -r tag value; do
    case "$tag" in
      delegate) REG_DELEGATES+="$value"$'\n' ;;
      runner) REG_RUNNERS+="$value"$'\n' ;;
      tool) REG_ENABLED+="$value"$'\n' ;;
    esac
  done <<<"$lists"
  lower_ascii "$REG_DELEGATES"; REG_DELEGATES_LC=$REPLY
  lower_ascii "$REG_RUNNERS"; REG_RUNNERS_LC=$REPLY
  lower_ascii "$REG_ENABLED"; REG_ENABLED_LC=$REPLY
  REVIEW_TOOL_CACHE_K=()
  REVIEW_TOOL_CACHE_V=()
  REVIEW_TOOL_LAST=""
}

main() {
  local cmd=${1:-}
  if [[ -z "$cmd" ]]; then
    usage
    exit 2
  fi
  shift
  case "$cmd" in
    rows | start | batch | terminal | review)
      load_registry
      ;;
    lock | stamp | recent | approve | handoff) ;;
    *)
      usage
      exit 2
      ;;
  esac
  case "$cmd" in
    lock) cmd_lock "$@" ;;
    rows) cmd_rows "$@" ;;
    start) cmd_start "$@" ;;
    batch) cmd_batch "$@" ;;
    terminal) cmd_terminal "$@" ;;
    review) cmd_review "$@" ;;
    stamp) cmd_stamp "$@" ;;
    recent) cmd_recent "$@" ;;
    approve) cmd_approve "$@" ;;
    handoff) cmd_handoff "$@" ;;
  esac
}

main "$@"

#!/usr/bin/env bash
# mr-feedback.sh [<mr-iid>] — read-only GitLab MR review & CI feedback JSON.
# Same shape as pr-feedback.sh, so the skill triages both alike. Differences:
#   threads[].id           discussion id (reply and resolve both use it)
#   comments[].discussion_id   set on top-level comments too
#   reviews[]              reviewers whose state is requested_changes (no body)
#   checks[].run_id        failed *job* id; null for a failed child pipeline
# Reads origin's project: exports GITLAB_REPO from forge.sh (overriding any set),
# since glab alone prefers a remote named upstream or gitlab.
# Never mutates GitLab. Bash 3.2. Requires glab and jq.
set -euo pipefail

tmp_dir=""
MR=""
PROJECT="projects/:fullpath"

cleanup() { [[ -z "$tmp_dir" ]] || rm -rf "$tmp_dir"; }
trap cleanup EXIT

die() { echo "mr-feedback.sh: $*" >&2; exit 2; }
usage() { echo "usage: mr-feedback.sh [<mr-iid>]" >&2; exit 2; }

# Point glab at origin's project. The skills dir is found by name, not physically:
# each installed skill can be its own symlink.
set_repo() {
  local skills info repo
  skills=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
  info=$(bash "$skills/commit/scripts/forge.sh") || die "forge.sh failed; cannot tell which project origin is"
  repo=$(sed -n 's/^repo=//p' <<<"$info")
  [[ -n "$repo" ]] || die "origin is not detected as GitLab (no repo= from forge.sh); set NNG_FORGE=gitlab if it is"
  export GITLAB_REPO="$repo"
}

# get <name> <endpoint> <json-type> [--paginate]
# glab prints one array per page, so pages are merged into one.
get() {
  local name=$1 endpoint=$2 type=$3
  shift 3
  if ! glab api "$@" "$endpoint" >"$tmp_dir/raw" 2>"$tmp_dir/err"; then
    cat "$tmp_dir/err" >&2
    die "GitLab request failed: $name"
  fi
  jq -s 'if length > 0 and all(.[]; type == "array") then add else (.[0] // null) end' \
    "$tmp_dir/raw" >"$tmp_dir/$name.json" 2>/dev/null || die "invalid JSON from glab: $name"
  jq -e --arg t "$type" 'type == $t' "$tmp_dir/$name.json" >/dev/null \
    || die "unexpected response from glab: $name"
}

# The open MR whose source branch is the current branch, in this project.
resolve_mr() {
  [[ -z "$MR" ]] || return 0
  local branch enc count
  branch=$(git branch --show-current 2>/dev/null || true)
  [[ -n "$branch" ]] || die "detached HEAD; pass the merge request number"
  enc=$(jq -rn --arg b "$branch" '$b | @uri')
  get list "$PROJECT/merge_requests?state=opened&per_page=100&source_branch=$enc" array
  # The list also has MRs from forks whose branch has the same name.
  jq 'map(select(.source_project_id == .target_project_id))' "$tmp_dir/list.json" >"$tmp_dir/own.json"
  count=$(jq 'length' "$tmp_dir/own.json")
  [[ "$count" -gt 0 ]] || die "no open merge request found for current branch"
  [[ "$count" -eq 1 ]] || die "$count open merge requests for this branch; pass the number"
  MR=$(jq -r '.[0].iid' "$tmp_dir/own.json")
}

fetch() {
  local pipeline pipeline_project base
  get mr "$PROJECT/merge_requests/$MR" object
  jq -e '.iid != null' "$tmp_dir/mr.json" >/dev/null || die "merge request !$MR not found"
  get discussions "$PROJECT/merge_requests/$MR/discussions?per_page=100" array --paginate
  get reviewers "$PROJECT/merge_requests/$MR/reviewers" array
  printf '[]\n' >"$tmp_dir/jobs.json"
  printf '[]\n' >"$tmp_dir/bridges.json"
  pipeline=$(jq -r '.head_pipeline.id // empty' "$tmp_dir/mr.json")
  [[ -n "$pipeline" ]] || return 0
  # Fork pipelines live in the source project.
  pipeline_project=$(jq -r '.head_pipeline.project_id // empty' "$tmp_dir/mr.json")
  base="$PROJECT"
  [[ -z "$pipeline_project" ]] || base="projects/$pipeline_project"
  get jobs "$base/pipelines/$pipeline/jobs?per_page=100&scope[]=failed" array --paginate
  get bridges "$base/pipelines/$pipeline/bridges?per_page=100&scope[]=failed" array --paginate
}

render() {
  jq -cn \
    --slurpfile mr "$tmp_dir/mr.json" \
    --slurpfile disc "$tmp_dir/discussions.json" \
    --slurpfile rev "$tmp_dir/reviewers.json" \
    --slurpfile jobs "$tmp_dir/jobs.json" \
    --slurpfile bridges "$tmp_dir/bridges.json" '
    def login: (.username // "") | if . == "" then "ghost" else . end;
    # REST notes carry no bot flag; access-token bots have a fixed name shape.
    def is_bot: (.username // "")
      | test("^(project|group)_[0-9]+_bot") or test("(\\[bot\\]|[-_]bot)$") or . == "GitLabDuo";
    $mr[0] as $m
    | ($m.diff_refs.head_sha // $m.sha) as $head
    | def note: {
        id: .id, author: (.author | login), is_bot: (.author | is_bot),
        body: (.body // ""), url: ($m.web_url + "#note_" + (.id | tostring)),
        created_at: (.created_at // "")
      };
    [$disc[0][] | {id, notes: [(.notes // [])[] | select((.system // false) | not)]}
      | select(.notes | length > 0)] as $d
    | {
        pr: {
          number: $m.iid,
          url: $m.web_url,
          state: (if $m.state == "opened" then "OPEN" else ($m.state // "" | ascii_upcase) end),
          is_draft: ($m.draft // false),
          head_ref: $m.source_branch,
          head_oid: $m.sha,
          base_ref: $m.target_branch,
          is_cross_repository: ($m.source_project_id != $m.target_project_id),
          author: ($m.author | login)
        },
        threads: [
          $d[]
          | select(any(.notes[]; .resolvable // false))
          | select(any(.notes[]; (.resolvable // false) and ((.resolved // false) | not)))
          | .notes[0].position as $p
          | {
              id: .id,
              path: ($p.new_path // $p.old_path // null),
              line: ($p.new_line // $p.old_line // null),
              is_outdated: ($p != null and $p.head_sha != $head),
              comments: [.notes[] | note]
            }
        ],
        reviews: [
          $rev[0][] | select(.state == "requested_changes")
          | {
              id: .user.id, author: (.user | login), is_bot: (.user | is_bot),
              state: "CHANGES_REQUESTED", body: "", submitted_at: null
            }
        ],
        comments: [
          $d[] | select(any(.notes[]; .resolvable // false) | not)
          | .id as $id | .notes[] | note + {discussion_id: $id}
        ],
        checks: (
          [$jobs[0][] | select((.allow_failure // false) | not)
            | {name, state: "FAILURE", workflow: (.stage // ""), link: (.web_url // ""),
               run_id: (.id | tostring)}]
          + [$bridges[0][] | select((.allow_failure // false) | not)
            | {name, state: "FAILURE", workflow: (.stage // ""),
               link: (.downstream_pipeline.web_url // .web_url // ""), run_id: null}]
        ),
        truncated: false
      }'
}

main() {
  [[ $# -le 1 ]] || usage
  if [[ $# -eq 1 ]]; then
    MR=${1#[#!]}
    [[ "$MR" =~ ^[1-9][0-9]*$ ]] || usage
  fi
  command -v glab >/dev/null 2>&1 || die "glab is required"
  command -v jq >/dev/null 2>&1 || die "jq is required"
  set_repo
  tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/mr-feedback.XXXXXX")
  resolve_mr
  fetch
  render
}

main "$@"

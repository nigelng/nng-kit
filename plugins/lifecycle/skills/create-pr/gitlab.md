# GitLab equivalents

Read this when `forge.sh` prints `forge=gitlab`. The calling skill's steps, gates and safety rules stay the same; only the commands below replace the `gh` ones. "PR" means merge request, `<n>` is the MR number (`iid`), and a "run" is a pipeline or job. `glab api` fills in `:fullpath` itself: type it literally.

## Rules

- Use `glab` only (no `curl`, raw tokens or `gh`). Never run `glab mr merge` or set auto-merge.
- Prefix every `glab` command, including those in the tables, with `GITLAB_REPO=<repo>`, the `repo=` value from `forge.sh`: `glab` otherwise prefers a remote named `upstream` or `gitlab` over `origin`. Use the full URL as printed (a bare `group/project` goes to gitlab.com). For a fork, this targets the fork itself. If `forge.sh` needed `NNG_FORGE=gitlab`, set it on `mr-feedback.sh` too.
- **Quick actions.** GitLab executes any line that starts with `/` (`/merge`, `/close`, `/approve`) in an MR description or comment. Before posting a body file, run the check below. If it prints a line, put that text in backticks mid-sentence and show the user the changed text; never post it as is.

```bash
grep -nE '^[[:space:]]*/[A-Za-z]' <body-file>
```

- Write every description and reply to a file with the host's file-writing tool, never through the shell.

## Create or find the MR

| Step | Command |
| --- | --- |
| Existing MR for this branch | `glab api "projects/:fullpath/merge_requests?state=opened&source_branch=<url-encoded branch>"`: keep only entries where `source_project_id` equals `target_project_id` (a fork's MR can use the same branch name); none left means none; else use `web_url` and `iid`. An error is not "none": stop |
| Project URL for permalinks | `glab api projects/:fullpath`, field `web_url`; a permalink is `<web_url>/-/blob/<sha>/<path>` |
| Squash-only check (`compact.md`) | same response: `squash_option` is `always` → skip the compaction offer |
| Template | `.gitlab/merge_request_templates/Default.md`; if there are only others, ask which one applies |
| Create | below |

```bash
glab api -X POST projects/:fullpath/merge_requests -f source_branch='<branch>' \
  -f target_branch='<default>' -f title='<title>' -F description=@<body-file>
```

Share `web_url` from the response; `iid` is `<n>`. Push first, as the skill says: the source branch must exist on GitLab. Quote the title and branch names for the shell: single quotes, with any `'` in them written as `'\''`.

The create call has no draft field: where the caller asks for a draft (`--draft`), prefix the title with `Draft: ` and check that `draft` is `true` in the response.

## CI

| Step | Command |
| --- | --- |
| MR pipeline | `glab api projects/:fullpath/merge_requests/<n>`, field `head_pipeline` (`id`, `status`, `sha`, `web_url`) |
| Failed jobs | `glab api --paginate "projects/:fullpath/pipelines/<pipeline-id>/jobs?per_page=100&scope[]=failed"` |
| Failed job log | `glab ci trace <job-id>` |
| Rerun one failed job | `glab ci retry <job-id>` |
| Pipelines for a commit | `glab ci list --sha <sha> --ref <branch-or-tag> --output json` |

- There is no `--watch`: poll the MR pipeline every 30–60 seconds, with the same ~20 minute limit. Right after a push, wait until `head_pipeline.sha` is the pushed commit; an older pipeline says nothing about it. (A merged-results pipeline has its own `sha`: then match the newest entry of `merge_requests/<n>/pipelines`.)
- `success` passes; `failed` and `canceled` fail; `skipped`, or no pipeline after ~2 minutes, counts as no checks. `manual` means it waits for someone to start a job: report it and stop. Never start a manual job.
- A failed job with `allow_failure: true` does not block. Mention it, but do not treat it as a failure.

## Address review

`mr-feedback.sh` prints the same JSON as `pr-feedback.sh`, with these differences:

- `checks[].run_id` is a **job** id: use `glab ci trace` and `glab ci retry` on it, once per id. `null` is a failed child pipeline; report its `link`.
- A thread with `path: null` is a general thread on the MR, not on a line. `is_outdated` means it was written on an older commit, so check whether it still applies.
- `reviews` lists reviewers who requested changes. They have no body and no reply target: answer in their threads.

Reply to a thread (`threads[].id`) or a top-level comment (`comments[].discussion_id`):

```bash
glab api -X POST projects/:fullpath/merge_requests/<n>/discussions/<discussion-id>/notes -F body=@<reply-file>
```

New top-level comment: the same call on `merge_requests/<n>/notes`. The reply's URL is `<pr.url>#note_<id>`, with `id` from the response. Resolve an opted-in thread after its reply succeeded, and confirm that the returned notes have `resolved: true`:

```bash
glab api -X PUT "projects/:fullpath/merge_requests/<n>/discussions/<discussion-id>?resolved=true"
```

## Tag a release

- CI on the default branch: `glab ci list --sha "$(git rev-parse HEAD)" --ref <default> --output json`, then poll that pipeline's `status` with `glab api projects/:fullpath/pipelines/<id>`. The status rules above apply; only `success` allows the tag.
- No CI at all: `.gitlab-ci.yml` is absent **and** the list is `[]`. Otherwise a missing pipeline is a stop, not a skip.
- After the tag push, share the `web_url` from `glab ci list --ref v<version> --output json`. If it is `[]` after ~2 minutes, say that no tag pipeline ran: the project's `rules:` may not match tags.
- A protected tag or branch can reject the push. Report it and stop.

# Changelog

Notable changes to the nng-kit plugins, newest first. Each sync commit on
nigelng/nng-kit quotes the lines added here since the previous sync, so write
for plugin users. This file is public: keep private names and paths out.

## 2027-01-01

- exec-observe 0.8.1: `readNewLines` now advances its byte offset accurately
  across blank lines (including CRLF) via `completeLinesBatch`, and skips past
  oversized truncated single lines instead of re-tailing the same prefix forever.
- delegate 0.24.10, lifecycle 0.34.2: `delegate-review-launch.sh` removes newly
  created files/directories before restoring overwritten tracked paths, fixing
  recovery when a file is replaced by a directory. `delegate-usage.sh` and
  `delegate-verdict.sh` select the last matching Grok `result` record before
  taking the tail rather than assuming it is the final line. `plan-status.sh`
  fixes Bash `local` scoping (`SC2318`), normalizes YAML `null`/`~` in
  `frontmatter_top_key`, fails cleanly on unclosed frontmatter, and cleans up
  temporary key specs on exit. `git-preflight.sh` matches exact TOML section
  headers, cleans up fingerprint temps on exit, and hashes symlink targets via
  `readlink` instead of dereferencing. `worktree.sh` rejects symlinked plan
  files; `lessons.sh` uses `readlink` instead of parsing `ls -l`;
  `vendor-skills.sh` cleans up failed fetch temp directories.
- relay 0.7.1: `session-start.sh` refuses symlinked handoff files and symlinked
  `docs/relay` or `docs/handoffs` directories so an untrusted repo cannot
  inject local files into session context. `relay_iso_to_epoch` passes `TZ=UTC`
  for `Z` timestamps and strips colons from numeric offsets on BSD `date`
  (macOS), fixing snooze and age shifts.
- delegate 0.24.9, lifecycle 0.34.1: `delegate-verify.sh` refuses symlinked
  commands files (and symlinked ancestor dirs inside the repo), rejects
  `DELEGATE_VERIFY_TIMEOUT=0`, and checks whether `HEAD` moved during
  verification. `delegate-launch.sh` rejects leading-dash model names and adds
  `Bash(gh pr merge*)` to the Grok deny list. `tiers.sh` `is_override_in_repo`
  now checks whether the override file's own directory sits inside any git repo,
  not only the caller's working directory.

## 2026-12-25

- lifecycle 0.34.0 (**breaking**): the four `gh-` skills lose their prefix:
  `/gh-create-pr` is now `/create-pr`, `/gh-address-review` `/address-review`,
  `/gh-tag-release` `/tag-release`, and `/gh-draft-release` `/draft-release`.
  The old names no longer work.
- lifecycle 0.34.0: `/create-pr`, `/address-review` and `/tag-release` now also
  work on GitLab through `glab` (merge requests, discussions,
  pipelines, tag pipelines). New `forge.sh` picks the forge from `origin`,
  including SSH aliases and self-hosted hosts; set `NNG_FORGE=github|gitlab`
  when it cannot tell. New `mr-feedback.sh` prints a GitLab MR's open threads,
  comments, change requests and failed jobs in the `pr-feedback.sh` JSON shape.
  Replies and descriptions are checked for lines GitLab would run as quick
  actions (`/merge`, `/close`). `/conduct` with `finish=pr` checks the login of
  the matching CLI. `/critique change` accepts a GitLab MR number (`123`, `#123`
  or `!123`). `/draft-release` stays GitHub only.
- relay 0.7.0: new `RELAY_BACKEND=gdrive`, which mirrors handoffs to a Google
  Drive folder through the Google Workspace CLI (`gws`). `RELAY_ROOT` is the
  Drive folder id. Claims use a file id reserved at save time, because Drive
  allows duplicate names. Run `relay-drive.sh probe` once per root to test this
  on your account. Without `gws`, a Drive connector can only list and read.
  Dropbox behaviour is unchanged.

## 2026-12-23

- lifecycle 0.33.0: approved plans can now run unattended one after another. New
  `queue.sh add <plan> [--start]`, `list`, `run` and `cancel <id>|--all` keep
  one queue per user across repos, and each plan starts from the default branch
  on `origin`. Gate B **Continue unattended** now adds the plan to this queue
  when the launcher is `headless`. Two failures in a row pause the queue, and a
  notification is sent when a run finishes or pauses (`conduct.headless.notify`
  if set, else macOS `osascript`). Also new: `worktree.sh create
  --from-default`, `launch.sh check` and `status.sh notify`. `status.sh write`
  now ignores a `notify` setting stored inside any git repo, not only the run's
  own.
- lifecycle 0.32.12: when `launch.sh` refuses a missing or mismatched headless
  probe marker, it prints the full `bash <path>/launch.sh probe headless …`
  command, so it can be pasted as is.
- lifecycle 0.32.11: the planning rules add an early top-tier review row for a
  step that touches a hook, auth, secrets, permissions or CI credentials when
  later steps depend on it, so that risk is reviewed before those steps run, not
  only at the final pass.
- lifecycle 0.32.10: `/conduct` resumes a started plan only when `lock --gate`
  also passes, so a plan edited and re-stamped after its approval asks for
  approval again before any stage runs (unattended workers stop instead). A
  plan started with `/execute-plan` alone, or approved before `gate_b_sha`
  existed, is asked for approval on its first resume.

## 2026-12-22

- lifecycle 0.32.9, delegate 0.24.8: new `tiers.sh lists` prints the enabled
  tools, delegates and review runners in one call. `plan-status.sh` uses it
  instead of three separate calls, so `rows`, `start`, `batch`, `terminal`
  and `review` start faster.
- lifecycle 0.32.8, delegate 0.24.7: `plan-status.sh` starts about 25 times
  fewer processes in its test suite, so plan status checks and updates are
  faster, most of all on macOS and on plans with large tables. Rows JSON
  whose `selected`, `skipped` or `blocked` entries are not objects is now
  refused with the usage message and exit 2.
- lifecycle 0.32.7, delegate 0.24.6: Claude Code and Grok tiers move to
  Opus 5.6 and Sonnet 5.6 (`claude-opus-5-6`, `claude-sonnet-5-6`; Grok
  `-high`/`-medium` variants). Haiku stays on 5.5. Devin and agy keep
  their Opus and Sonnet 5.5 slugs until those tools offer 5.6.

## 2026-12-21

- lifecycle 0.32.5, delegate 0.24.4: wording left over from the Cursor era is
  corrected for Grok Build. `/delegate:execute-via-grok` and
  `/delegate:review` now allow the `grok` command instead of `agent`, so
  the `grok models` preflight no longer asks for permission. Skills name
  Grok's session `plan.md` and its bundled `/code-review` instead of
  `.cursor/plans` and `/review-bugbot`. The Grok `mid` relaunch note no
  longer restates a chain that had drifted from `model-tiers.md`.
- lifecycle 0.32.6, delegate 0.24.5: `.grok/rules` and `.claude/rules` are
  now protected like `.cursor/rules`. The delegate review scope check
  reports an edit to either as a `protected` finding, the implementer brief
  forbids editing them, and the `/critique change` rules lens reads them.

## 2026-12-20

- lifecycle 0.32.1, delegate 0.24.1: Claude Code's advisor tool is
  deprecated, so `/make-plan` no longer offers a `mid` + advisor run for
  small plans; planning always runs at `top-plan`.
- lifecycle 0.32.2: the headless `/conduct` probe (`launch.sh probe
  headless`) is now a plain liveness check that expects `PROBE_OK`; it no
  longer calls the advisor, so headless runs keep working after the advisor
  turns off. Unattended workers no longer stop on an unavailable advisor.
  Existing probe markers stay valid.
- lifecycle 0.32.3, delegate 0.24.2: Grok `execute`, `mid` implement and
  `low` now fall back to `composer-2.5` (first-party pool) before `auto`.
  `auto` is no longer described as free: on legacy plans a request it routes
  to a third-party model draws from the Other Models pool at list price.
- lifecycle 0.32.4, delegate 0.24.3: Grok, Devin and agy `top-plan`,
  `top-review` and `top-critique` lead with gemini-4-neon-high instead of
  xhigh, and their Opus `top-review` fallback runs at medium (Devin:
  fusion-claude-opus-5-5-medium-sidekick-swe-2-1-medium). agy `mid` implement
  moves from gemini-helium-xhigh to gemini-helium-high. Lower effort keeps
  quota and third-party pools for the rows that need them.

## 2026-12-19

- lifecycle 0.32.0, delegate 0.24.0: agy execute, mid implement, and low
  pins move from Gemini 4 Hydrogen to Gemini Helium. Execute is
  gemini-helium-high with gemini-4-neon-medium fallback; mid implement is
  gemini-helium-xhigh with gemini-4-neon-high fallback; low is
  gemini-helium-medium. Hydrogen is no longer a pin or fallback. Neon
  top-* and agy mid-review leads are unchanged.

## 2026-12-16

- lifecycle 0.31.2, delegate 0.23.2: in a v2 map, a Files cell ending in "/"
  now covers every path beneath it. Files under a listed directory are no
  longer reported as out of scope, and two rows in one wave that list a
  directory and a path under it are refused as overlapping. A bare "/" covers
  nothing.

## 2026-12-14

- lifecycle 0.31.1, delegate 0.23.1: `progress_pct` and `steps_done` no
  longer count rows skipped as out of step-scope. Those rows are still to do,
  so a step-scoped run now shows real progress (for example 5/9) instead of
  100%. Rows skipped as not scheduled still count.

## 2026-12-13

- next-steps 1.3.0: `NEXT_STEPS_OFF` (anything but empty, `0` or `false`)
  turns it off for a session. For `claude --bg`, pass it with
  `--settings '{"env":{"NEXT_STEPS_OFF":"1"}}'`; a plain environment
  variable reaches a background session only when that launch starts the
  background service.
- next-steps 1.2.0: no suggestions, and no fork, in a session with nobody at
  the prompt (`claude -p`, SDK hosts). `claude --bg` sessions still fork: the
  plugin API cannot tell them apart from an attended terminal.
- next-steps 1.1.0:
  - Asks nothing after a subagent's turn or while background agents run.
  - A suggestion's prompt longer than 600 characters is dropped instead of
    cut short, and duplicates are dropped.
  - Stops showing "next steps…" when the fork hasn't answered in 45 seconds.
  - Draws the list on one row when it fits; new `layout` option (`auto`,
    `rows`) and `language` option. Parts follow hamzafer/claude-code-mods
    (MIT); see the plugin's NOTICE.
- next-steps 1.0.1 (new): after each turn, suggests up to three next prompts
  above the input; 1, 2 or 3 drafts one in the prompt box and 0 dismisses.
  Imported unchanged in behaviour from Anthropic's claude-plugins-community
  (by Thariq Shihipar), which is being retired. Licensed Apache-2.0, as its
  source repository is; the kit's MIT licence does not cover it. Claude Code
  only.

## 2026-12-12

- exec-observe 0.8.0: runs numbered 1000 and up are treated as one-off runs
  recorded by a local wrapper, not by `/delegate:execute-via-*`. Their pane,
  status line and `/exec history` entry carry no plan or step, so a brief
  left in `.claude/tmp` by a skill run no longer labels them.

## 2026-12-09

- lifecycle 0.31.0:
  - `/retro` decision records can carry an `Enforce:` bullet under
    Consequences. When a plan's runs or an approved lesson show a mistake that
    could recur, it names the strongest check that would catch it (type, hook,
    lint, CI check, test, and a doc only when no check fits). `/retro` repeats
    it as a follow-up for `/make-plan` and never implements it.
  - Unattended `/conduct` workers keep a decision log: each choice the worker
    contract allows without asking is one line in
    `.claude/tmp/conduct-<run-id>.decisions.tsv` (time, stage, decision,
    reason; at most 20 lines), and the Final summary, so also the draft PR
    body, lists them.

## 2026-12-04

Cursor is now Grok Build (announced 2026-11-30); its CLI is `grok`. The kit
supports only Grok Build: the Cursor CLI and the `cursor` id are dropped.

- delegate 0.23.0 (breaking: tool id renamed):
  - The tool id `cursor` is now `grok`: registry key, `delegate:grok` runner,
    `top@grok-ask` reviewer, `/delegate:execute-via-grok`, and
    `.claude/tmp/exec-grok-*` / `exec-run-grok-<n>.*` files. The old ids are
    not accepted: rewrite `delegate:cursor`, `top@cursor-ask` and a
    `tiers.json` override's `tools.cursor` to the `grok` forms.
  - Launches `grok` with its documented flags: `--cwd` for `--workspace`,
    `--include-partial-messages` for `--stream-partial-output`,
    `--always-approve` for `--force` (`DELEGATE_SANDBOX=off`), and
    `--permission-mode plan` for the reviewer's `--mode=ask`. `--trust` stays:
    without it Grok skips the repo's `AGENTS.md`/`CLAUDE.md`.
  - Both runners pass a `--deny` list (`git push`, `git commit`, `~/.ssh`,
    `~/.aws`, `~/.config/gh`), since Grok no longer reads
    `~/.cursor/cli-config.json`.
  - The registry's grok `authEnv` adds `XAI_API_KEY` and `GROK_HOME`. Help
    fixtures are `grok-help.txt`/`grok-version.txt`, and the contract allows
    hidden flags (`GROK_HIDDEN_FLAGS`).
- exec-observe 0.7.0: the backend id is `grok` (history lines written as
  `cursor` are skipped), the resume hint is `grok --resume <id>`, and the
  adapter reads Grok Build streams:
  - tools sent as `tool_call.function` with JSON-string arguments (edits now
    count toward files);
  - `result.failure` marks a failed tool;
  - the untimestamped end-of-turn message updates "says" instead of adding a
    duplicate row.
- relay 0.6.1: docs and skill descriptions name Grok Build in place of the
  retired Cursor.
- exec-observe 0.7.0 also labels runs `Grok` / `Grok run` in the pane.
- lifecycle 0.30.0: model tiers name the `grok` tool (Grok, cli `grok`) and
  `delegate:grok`; `execute-via-grok` compares a pin's base slug with `grok
  models` (it omits effort suffixes such as `-high`) before falling back to
  `auto`.
- delegate 0.23.0 / lifecycle 0.30.0: the Grok `low` tier pins
  `grok-4.7-medium` (was `composer-2.5`), still falling back to `auto`.

## 2026-11-28

- lifecycle 0.29.0: Distil & Drop plan archive — `gh-create-pr/scripts/pr-artifacts.sh
  archive` writes a parentless local commit at `refs/plan-archive/<slug>` and
  records `archive_ref`/`archive_sha` in the artifact inventory; `/gh-create-pr`
  moves its artifact gate to `artifacts.md` with Distil & Drop (default), Drop
  and Keep, and a separate archive-push approval (step `4c`); permalinks use the
  archive SHA so they survive compaction (`compact.md` §6); `/retro` writes an
  ADR to `docs/decisions/<slug>.md` (`decision.md`); unattended `/conduct` with
  `plan=drop` is not archived; updated `LIFECYCLE.md` and `README.md`.
- lifecycle 0.28.0: smaller implementer cycles and optional PR branch
  compaction — `execute-plan/implementer.md` now enforces small one-behavior
  test-and-implement → lint → verify cycles, targeted edits instead of
  rewrites, tools before hand edits, and `git diff --numstat` reporting;
  new `gh-create-pr/scripts/pr-compact.sh` (`signals`, `apply` via git
  plumbing with `refs/backups/pr-compact/*` backup ref; message files must
  live under `<git-dir>/pr-compact`); `/gh-create-pr`
  adds step `4b` compaction (`compact.md`) with a separate
  `--force-with-lease` approval pinned to the recorded remote tip SHA;
  `conduct/finish.md` skips step `4b`; updated `LIFECYCLE.md` and `README.md`.
- README refactored and refreshed: updated plugin versions (`lifecycle 0.27.0`,
  `delegate 0.22.0`), fixed Antigravity (`agy`) default-enabled status and
  install docs, documented `.conduct` guardrail policy and standalone
  `relax.executePlanCommit`, added a Mermaid diagram of the lifecycle and
  `/conduct` flow, and extracted per-surface setup details into
  `plugins/lifecycle/INSTALL.md`. `LIFECYCLE.md` now lists `/gh-address-review`,
  `pr-feedback.sh`, and `plan-status.sh` `rows --runners` / `handoff`.

## 2026-11-27

- lifecycle 0.27.0: unattended `/conduct` hardening — new
  `conduct/scripts/status.sh` (validated status writes, `.started` marker,
  detached argv `notify`); `launch.sh` eligibility gate (exit 4), timeout and
  process-group cleanup, pid file with `lstart`, and config permission mode;
  `worktree.sh` `.meta.json` tracking, `handoff_run` double-run block, and
  `list`/`remove` subcommands; `/conduct` prose consolidation within budget;
  updated `tiers.example.json` and `LIFECYCLE.md`.
- delegate 0.22.0: `tiers.sh` `defaults.continue` and `.conduct.headless`
  validation plus `tiers.sh headless` subcommand; `plan-status.sh`
  `handoff`/`--clear` (`handoff_run` lock/approve refusals) and
  `rows --runners`; updated `delegate/README.md`.
- lifecycle 0.26.0: `/conduct` guardrail policy wiring (`Step 0.5`
  `defaults`/`skipChoicePrompt` + `policy:` disclosure, `Step 0.6.3`
  `reuseAheadBranch`, Gate B & worker `unattendedFinish` with
  `committed`/`pushed` + `branch`/`commits` status schema and `launch.sh`
  exit-watcher parity, unrelaxable `Safety (never)` rules); standalone
  `/execute-plan` Step 6 `executePlanCommit` auto-commit with strict safety
  gates; updated `tiers.example.json` and `LIFECYCLE.md`; synced `tiers.sh`.
- delegate 0.21.0: `tiers.sh policy` subcommand reading `.conduct.defaults` and
  `.conduct.relax` from `$OVERRIDE` only with strict defaults, schema
  validation rejecting unknown keys, and a Bash 3.2 iterative symlink/git repo
  guard returning `ignored:in-repo`.

## 2026-11-26

- lifecycle 0.25.0, delegate 0.20.0: `/conduct` gains unattended worker
  launches (`unattended=yes|no`, `launcher=<name>`). At Gate B, **Continue
  unattended** creates a detached sibling worktree (`../<repo>-conduct-<run-id>`)
  via `conduct/scripts/worktree.sh`, resolves `.conduct.launcher` (default
  `print`) via `tiers.sh launcher`, and starts or prints a `mid`-model
  `/conduct … unattended=yes` session via `conduct/scripts/launch.sh`
  (refusing plans with `delegate:*` rows). `headless` requires a matching probe
  marker from `launch.sh probe headless --model <id>` and falls back to `print`
  on exit 3; an exit watcher writes `status: "failed"` if the worker exits
  without writing `<worktree>/.claude/tmp/conduct-<run-id>.json`. Unattended
  workers never prompt, stop with `finish=none` (`status: "stopped"`) on
  foreign paths, ahead branches, unavailable `advisor`, or any downgrade, and
  otherwise create a feature branch at Stage 4 and open a draft PR
  (`status: "pr-opened"`). The exit watcher runs in its own session (`perl`
  `setsid` when available), so a process-group kill of the launching session
  does not reach it; `handle=pid:<n>` is the watcher's PID. `git-preflight.sh fingerprint`
  and the Stage 5 review inputs now also exclude `.claude/tmp/**`.
- lifecycle 0.24.0, delegate 0.19.0 (breaking): plans must have an Execution
  map v2 and a `plan_sha` stamp. `plan-status.sh rows` and `rows --lint` now
  refuse (exit 3) a plan with no Execution map, a legacy map without a Runner
  column, and the tier aliases `opus`, `sonnet`, `auto` and `haiku`; `start`,
  `batch`, `terminal` and `review` refuse a plan with no map or a legacy map
  before writing.
  `lock` refuses an unstamped plan (no `plan_sha`) with exit 3 instead of
  warning. `/execute-plan` no longer drafts a missing map into the plan. Each
  refusal names the fix: run `/make-plan update <path>` to convert, then
  re-stamp.
- lifecycle 0.23.0, delegate 0.18.0: `/conduct` gains `delegate=run|print` and
  `finish=commit`. With `delegate=run` (Claude Code only, explicit consent,
  `finish` other than `none`), the conductor runs `/execute-plan`, makes
  checkpoint commits on the feature branch, follows `/delegate:execute-via-*`
  and the external `/delegate:review` final review in-session, and re-enters
  until the plan is `completed`; any delegate FAIL, reviewer failure, unanswered
  questions file, rejected or declined checkpoint, or leftover excluded path
  stops the run and reports the checkpoint commits already made.
  `delegate=print` (default) keeps printing Dispatch lines. `finish=commit`
  creates the branch and local commits without push or PR, and Push/PR now ship
  checkpoint commits (squash-merge suggested). New
  `conduct/scripts/delegate-skill.sh` locates the installed delegate skill (else
  the kit source tree) and refuses disabled backends. The delegate README
  documents the relationship to `/conduct` and in-session permission prompts.
- lifecycle 0.22.0, delegate 0.17.0: tier pins rebalanced in `tiers.json`.
  Review, `top-plan` and `top-critique` rows on Cursor, Devin and agy lead
  with `gemini-4-neon-xhigh` (mid review `gemini-4-neon-high`), then Sonnet
  (mid review), Opus (`top-plan`/`top-review`) or `gemini-4-carbon-high` →
  Fable (`top-critique`; agy has no Fable, so Opus). Devin moves to SWE-2.1
  (`swe-2-1-*`), drops `swe-2-medium` from `mid` implement, and its
  `top-review` is Neon then `fusion-claude-opus-5-5-high-sidekick-swe-2-1-medium`;
  standalone Fusion guidance uses GPT-6.2 Sol with a SWE-2.1 sidekick. agy
  drops every Argon row; its `mid` review is `claude-sonnet-5-5-high` first
  (cross-family to its Gemini implementer), then Neon. Cursor `mid` implement falls back to
  `claude-sonnet-5-5-high` before `auto`; `low` stays `composer-2.5`
  (Standard, never `-fast`). Claude Code `top-plan` adds `claude-fable-5-2`
  (medium) after Opus. `delegate-review-launch.sh`: the `devin-fusion`
  runner now accepts any Devin `top-review` pin, not only `fusion-*`;
  Fusion is still refused on every other runner.
  `/delegate:execute-via-cursor`: on a usage or quota error, a `mid` run
  relaunches once on `claude-sonnet-5-5-high` before the `auto` relaunch.
- lifecycle 0.21.0, delegate 0.16.0: Antigravity (`agy`) is enabled again
  (`enabled: true`, `delegate: true` in `tiers.json`). Tier resolution,
  `/delegate:execute-via-agy`, and the `top@agy-plan` review runner work
  again; `top@agy-plan` is listed in the generated Review runners, its
  summary block returns, and the grunt-work and review-family rules list agy
  Gemini again.

## 2026-11-24

- lifecycle 0.20.0: `/brainstorm` persists a required **Decisions** section (option
  picked + reason), and `/make-plan` lists those decisions under the plan's
  Assumptions as settled choices. `/brainstorm` notes that
  `docs/brainstorms/` is usually gitignored (run `/make-plan` in the same
  checkout or copy the file); when the `Brainstorm:` file is missing,
  `/make-plan` continues from the prompt's inline markers.
- lifecycle 0.20.0: `/critique change` now has a mid-tier verifier confirm each
  blocking/important lean finding before it is auto-applied (unconfirmed
  PLAUSIBLE ones go to the closing pass), requires a failure scenario per
  finding, adds a project-rules check and `--depth quick|standard|deep`, and
  re-checks closing-pass fixes.
- lifecycle 0.20.0, delegate 0.15.0: Devin `top-critique` (the
  `/critique plan` review Task and the `kit-critique` profile) is now
  `gemini-4-neon-xhigh`, falling back to `gpt-6-1-sol-high`. Reinstall the
  Devin `kit-*` profiles to pick up the new pin.

## 2026-11-22

- exec-observe 0.6.0: an old run no longer lingers in the status line. A
  finished run shows there only if it ended after this session started and
  less than 10 minutes ago; running and stalled runs always show. After
  `/clear` or in a new session the line starts empty, while `/exec` still
  opens the latest run's pane. New `/exec history` lists the last 10 finished
  runs (newest first: backend, number, plan and step, result, tools, files,
  duration, age). Each finished run is appended once to
  `<repo>/.claude/exec-history.ndjson`, capped at the newest 50, so history
  outlives the `.claude/tmp` files the skill clears. The file is local state:
  if the repo does not already ignore it, the plugin adds it to
  `.git/info/exclude` (never a tracked file).

## 2026-11-21

- lifecycle 0.19.0, delegate 0.14.0: Antigravity (`agy`) now ships disabled
  (`enabled: false`, `delegate: false` in `tiers.json`). Tier resolution,
  `/delegate:execute-via-agy`, and the `top@agy-plan` review runner refuse
  `agy`; the generated Review runners list now skips disabled tools, so
  `top@agy-plan` is no longer listed; its summary block is gone, and the grunt-work and review-family rules
  no longer list it. Pins are kept; to re-enable, set
  `{"tools":{"agy":{"enabled":true,"delegate":true}}}` in
  `~/.config/nng-kit/tiers.json`.
- lifecycle 0.19.0, delegate 0.14.0: Cursor gains a second model family for
  review work: `top-critique` (the `/critique plan` review Task) is
  `gemini-4-neon-xhigh`, and `top-review` falls back from
  `claude-opus-5-5-medium` to `gemini-4-neon-high` (both `--mode=ask`). Both
  draw on Cursor's third-party pool; `top-plan` stays on Opus.
- lifecycle 0.19.0, delegate 0.14.0: Claude Code pins `top-critique` (the
  `/critique plan` review Task) to `claude-fable-5-2` at effort medium
  (`Task(model: "fable")`); it falls back to `top-review` when Fable is
  unavailable. Every other Claude Code tier stays on Opus, Sonnet or Haiku.

## 2026-11-20

- lifecycle 0.18.0, delegate 0.13.0: Antigravity (`agy`) tiers now use the full
  Gemini 4 Hydrogen / Neon / Argon lineup (`top-plan` `claude-opus-5-5-high` →
  `gemini-4-neon-xhigh` → `gemini-4-argon-high`; `top-review`
  `claude-opus-5-5-medium` → `gemini-4-neon-high` → `gemini-4-argon-medium`;
  `top-critique` `gemini-4-neon-xhigh` → `gemini-4-argon-high`; `execute`
  `gemini-4-hydrogen-high` → `gemini-4-neon-high` → `gemini-4-argon-medium`;
  `mid` implement `gemini-4-neon-high` → `gemini-4-hydrogen-high` →
  `gemini-4-argon-medium`; `mid` review `gemini-4-argon-medium` →
  `gemini-4-neon-high` → `gemini-4-hydrogen-high`; `low`
  `gemini-4-hydrogen-medium`). `hosts.md`, `brief-template.md`, and the README
  now route `agy` subagents to `invoke_subagent` (`Model: "inherit"`) only when
  the resolved pin matches the session model, and to a pinned `swarm` worker
  (`action: "add"`, `model: "<slug>"`, `workspace: "inherit"`, then `kill`) for
  any other tier or effort level—dropping legacy `flash_lite`/`flash`/`pro`
  approximations and `else stop` row notes.

- lifecycle 0.18.0: `/retro [plan]` writes one approved lessons entry to
  `docs/lessons.md` through `lessons.sh` (at most 500 bytes and 3 lessons
  per entry, 8 entries, and 4096 bytes). It never commits.

## 2026-11-15

- delegate 0.12.0: Cursor delegate runs default to `--sandbox enabled` with
  no `--force`; `DELEGATE_SANDBOX=off` restores the old argv. The Cursor
  sandbox blocks writes outside the workspace (including `$HOME` and
  `.git/hooks/`) and rejects network-classified commands such as
  `curl https://…` before they run; it does not stop reads outside the
  workspace, `git commit`, or ssh egress. Devin and agy runs are unchanged
  (`DELEGATE_SANDBOX` is validated for every backend but changes only the
  Cursor argv). Known gap: a run whose commands were refused still exits 0
  and classifies `ok:true` in `delegate-verdict.sh`.

- lifecycle 0.17.0, delegate 0.12.0: Devin `mid` review passes now fall back
  `gpt-6-1-sol-high` → `claude-sonnet-5-5-high` → `kimi-k3-1-pro-high`. The
  dated `gemini-4-argon-medium` row is gone (its Devin price doubles on
  2026-12-01). The standalone Devin Fusion guidance keeps the `swe-2-medium`
  sidekick with no end date. No `until:` rows remain in the shipped tiers.

## 2026-11-14

- lifecycle 0.17.0, delegate 0.12.0: `enabled: false` in the tier registry
  (`~/.config/nng-kit/tiers.json` or `$NNG_KIT_TIERS`) is now enforced as a
  real off switch across row selection, lint, and launch (`cursor`, `devin`,
  `agy`). `plan-status.sh rows` refuses a disabled delegate backend or any
  selected row whose external `Review` runner belongs to a disabled tool
  (exit 3, `REFUSE:`); `rows --lint` flags non-`done` rows whose `Runner` or
  `Review` tool is disabled while leaving completed (`done`) rows valid.
  `delegate-launch.sh` (run, `--print`, `--interactive`) and
  `delegate-review-launch.sh run` (including `--print`) refuse disabled tools
  with exit 3 even when an explicit model slug is given, before writing
  `.claude/tmp` files or snapshots. Status-recording commands (`start`, `batch`,
  `terminal`, `review`), review guard/verdict helpers (`snapshot`, `check`,
  `scope`, `verdict`), and `tiers.sh delegates` keep accepting disabled ids so
  in-flight runs can finish. Agent references (`execute-via-core.md`,
  `review-runner.md`), `model-tiers.md`, and the README document the switch,
  verification via `tiers.sh`, and refusals.

- lifecycle 0.17.0: `/make-plan` runs its context reads (git state, recent
  plan, architecture-doc and coverage probes, template and drafting rules) as
  one parallel batch before the requirements interview. It asks the coverage
  target in that same batch instead of a second round. Drafting rules now
  schedule each map row in the earliest wave its dependencies allow, let docs
  and CHANGELOG rows run alongside implementation when nothing needs quoting,
  and say how to handle same-file rows, which `rows --lint` refuses in one
  wave. Plans keep each wave on one runner where the policy allows, so the
  whole wave runs as one parallel batch. `/critique` adds the recent-plan
  lookup to its first parallel batch. In change mode it merges security
  findings into lean round 1's fixes, so round 2 reviews them, and it runs
  fixes as one fix Task per separate file group, all launched together.

- delegate 0.12.0: the execute-via brief now passes each row's `Wave`. Backends
  run waves in order and run same-wave rows in parallel subagents when the CLI
  supports them, instead of working out row independence themselves.

- lifecycle 0.16.0 (Devin follow-ups): Devin needs the six `kit-*` profiles
  linked into `~/.config/devin/agents/` (README, Install (Devin)); the plugin
  install does not place them. Without `kit-critique` and `kit-review-top`,
  `/critique plan` reviews in-session, warns once and marks the verdict
  `in-session review`; `/execute-plan` and `/critique change` still stop.
  Read-only Devin profiles have no shell, so the session writes the diff and
  `rows --lint` output to `.claude/tmp/` and passes the paths.

- lifecycle 0.16.0, delegate 0.11.2 (ultrareview fixes): `gh-tag-release`
  waits up to about 2 minutes for the push-triggered CI run before stopping.
  The branch-divert check always covers `main`, `master`, `develop` and
  `trunk`, plus the `origin/HEAD` default. Read-only Devin reviewer profiles
  drop `exec` and have no shell. `/execute-plan` review findings outside the
  plan's Files go to the user, not to fix Tasks. `relay` `check` names the
  variable that supplied a bad root.

- lifecycle 0.16.0, delegate 0.11.2: agy (Antigravity) re-pin, balanced
  across its quota pools. Gemini 4 Hydrogen replaces Gemini 3.8 Flash.
  `execute` and `mid` implement are `gemini-4-hydrogen-high`, then
  `gemini-4-argon-medium` (Generic pool first, Argon on overflow; subagents
  use `Model: "inherit"`, which runs the session model, so a row matches
  only when the session is on that model). New `mid` review list:
  `gemini-4-argon-medium`, then `gemini-4-hydrogen-high` (same `inherit`
  rule, so the reviewer is the session model; logs `same-family mid
  review`). `low` is
  `gemini-4-hydrogen-medium` (`Model: "flash_lite"`, which resolves to
  `gemini-3.5-flash-lite`). `top-plan` and
  `top-review` inherit when the parent session is top, else stop.
  `top-critique` stays `gemini-4-argon-high`. The agy tools no longer expire
  (tool-level `until` removed).

- lifecycle 0.16.0, delegate 0.11.2: Devin model re-pin (2026-11-13). Devin
  `top-plan` is plain `claude-opus-5-5-high` (no Fusion, so planning
  exploration stays on the lead). Devin `top-review` is
  `fusion-claude-opus-5-5-medium-sidekick-swe-2-medium`, provisional until a
  Fusion-vs-plain-Opus review test. Devin `top-critique` gains a
  `gpt-6-1-terra-high` fallback. Devin `execute` `swe-2-high` no longer
  expires. Devin `mid` implement is `swe-2-high`, then `swe-2-medium`, then
  `gpt-6-1-terra-high` (review stays `gpt-6-1-sol-high`, then
  `gemini-4-argon-medium`). Devin `low` is `swe-2-medium`, then
  `claude-haiku-5-5-high`. The review runner and `execute-via-devin` resolve
  pins through `tiers.sh` instead of listing slugs.

- lifecycle 0.16.0: `/critique plan` reviews in a separate read-only Task at
  the host's `top-critique` pin (else `top-review`). The drafting session only
  applies edits and stamps. New `execute-plan/hosts.md` names the subagent
  mechanism per host: Claude Code Task model alias, Cursor Task slug, Devin
  `run_subagent` profile `kit-<role>`, and agy `invoke_subagent` `Model` alias
  (`inherit` or `flash_lite`). Any other host, or a model that cannot
  be pinned, stops the run. Devin custom subagent profiles
  (`host-profiles/devin/kit-{execute,mid,low,review-mid,review-top,critique}.md`)
  are generated from `tiers.json` by the sync script. Read-only reviewer
  profiles have no edit or write tools.

- lifecycle 0.16.0: `/execute-plan` final review and escalation diff against
  `merge-base origin/<default> HEAD`, so multi-run plans are reviewed whole.
  Step 5 deferral rules are one decision table. Run files under
  `.claude/tmp/exec-claude-*` are deleted after the run. The coverage target
  applies to files the plan changes. `/conduct` never stages `.claude/tmp/**`.
  Gate B and `/make-plan` show a plan summary plus the path, not the full
  plan. `/make-plan` suggests `pin subagent`, allows delegate runners only on
  a Claude Code host, and requires a CHANGELOG step when the repo has
  `CHANGELOG.md`. `git-preflight.sh version` prints `manifest_file=`.
  `/gh-tag-release` waits for the CI run on HEAD and stages that manifest.
  `/gh-draft-release` restores the branch and stash on every stop. Skills name
  the host's question tool (`AskQuestion`, `AskUserQuestion` or
  `ask_user_question`).

- delegate 0.11.2: `execute-via-cursor` and `execute-via-agy` no longer
  hardcode model chains. They resolve pins with `tiers.sh resolve`.
  `/delegate:review` and the branch-divert check resolve the default branch
  from `origin/HEAD`, then `main`, then `master`. The branch-divert check
  also always covers `main`, `master`, `develop` and `trunk`.

- relay 0.6.0 (breaking): the legacy remote root (`RELAY_LEGACY_ROOT`) is
  removed, with its folder move, straggler adoption, absent and empty-root
  gates, and `superseded` lock. `relay_resolve_remote` prints three fields
  (`backend<TAB>root<TAB>status`). Before upgrading, run 0.5.x
  `/relay:pickup` to migrate any handoffs still under the legacy root: they
  become invisible afterwards and no tool can recover them. If you still set
  `RELAY_LEGACY_ROOT`, remove it; it is ignored. `RELAY_DROPBOX_ROOT`, the `docs/handoffs`
  repo-path migration and the `.claude/handoff/active.md` import are
  unchanged.

- lifecycle 0.16.0, delegate 0.11.2, relay 0.6.0 (follow-ups): aligned agy
  `invoke_subagent` alias guidance across `tiers.json`, `hosts.md`, and
  `brief-template.md` to probe-verified `inherit` (session tier) and
  `flash_lite` (`low`), removing `else "pro"` and `"pro"`/`"flash"` claims.
  Expanded `relay` `env-snippet.sh` to cover the full snippet (resolver
  cases and `check` root masking) and removed remaining legacy folder-move
  wording in `relay`/`pickup` references. Updated `delegate` `model-tiers.md`
  to refer to the `lifecycle` plugin's `skills/execute-plan/hosts.md` as text
  instead of a broken relative link. Clarified `execute-plan` Step 5
  `/delegate:review` print count (one per skipped row, else at most one),
  restored the `, ineffective cache` review criterion, added the `critique`
  `top-plan` session warning note, and added the `LIFECYCLE.md` host-guard
  bullet.

## 2026-11-12

- README gains a Models & configuration section (tier roles, user
  `tiers.json` override, advisor note).

- delegate 0.11.1, lifecycle 0.15.1: `tiers.sh` gains `authenv <tool>`
  (the merged `authEnv` names) and `runner-tool <runner>` (the tool whose
  `reviewRunners` lists the runner; exit 3 when none does). The review
  launcher now looks a runner's tool up in the registry instead of a fixed
  table, so an override that adds a runner gets that tool's `authEnv`, and
  an unlisted runner is refused rather than launched with no `authEnv`. Both
  launchers source one `env -i` allowlist (`scripts/lib-clean-env.sh`) and
  read `authEnv` through `tiers.sh`, so the shipped-plus-override merge lives
  in one place. `tiers.sh` no longer needs `HOME` or `date` outside
  `resolve`. lifecycle carries the updated `tiers.sh` copy.

## 2026-11-11

- lifecycle 0.15.0, delegate 0.11.0, relay 0.5.0: model tiers re-pinned ahead of the
  2026-11-26 and 2026-11-30 expiries. Devin `execute` falls back to
  `swe-2-medium` after `swe-2-high`. Devin and Cursor `mid` split implement
  and review passes; review uses a second model family (Devin
  `gpt-6-1-sol-high`; Cursor `claude-sonnet-5-5-high`). Devin `mid`
  implement falls back to `swe-2-flash-medium` after `swe-2-high`, so its
  reviewer stays a second family. Devin gets a `top-critique` row
  (`gpt-6-1-sol-high`). When Devin is active and not the host,
  `top-review` falls back to `top@devin-fusion` and logs the fallback. The
  delegate `model-tiers.md` copy carries the same change. Publishing now
  creates a `<plugin>-v<version>` tag for each plugin version (for example
  `lifecycle-v0.15.0`) and never moves an existing tag. Tools, the default host
  and tier pins are now data. A registry (`tiers.json`) with a resolver
  (`tiers.sh`: `tools`, `host`, `order`, `delegates`, `runners`, `resolve`,
  `validate`) replaces the tool lists in prose and scripts; an optional
  `~/.config/nng-kit/tiers.json` (or `NNG_KIT_TIERS`) is deep-merged over it.
  `model-tiers.md` per-tool rows, review runners and per-tool summary blocks
  are generated from the registry; the cross-tool master chains are gone and
  the compact skill copies no longer carry a summary block. `plan-status.sh`
  reads runner, review, backend and skill names from the registry and
  refuses when it is missing. New review runner `top@claude-headless`
  (Claude Code in print mode, plan permission mode, read-only tools) gives a
  Cursor or Devin host a Claude review. Skill preconditions and the default
  final-review runner are host-neutral. `vendor-skills.sh --neutral` vendors
  neutral example tiers instead of the owner's pins. Delegate and review
  launches run under an `env -i` allowlist (base names, the registry's
  per-tool `authEnv`, and `DELEGATE_ENV_ALLOW`); `--print` shows names only.
  The headless Claude reviewer starts with no MCP servers; `DELEGATE_MCP=1`
  opts back in. The delegate README adds a threat model. `/execute-plan` may run
  on a `mid` orchestrator when the map is v2 and `plan-status.sh rows --lint`
  passes, and `/conduct` skips the closing pass when Phase A was skipped and
  Stage 4's final review was a clean `top@*`. The relay SessionStart hook fires
  on startup and clear only and injects at most `RELAY_INJECT_LINES` (default
  20) body lines.
- lifecycle 0.13.0: lock, map selection, and status writes go through
  `plan-status.sh` (`rows claude-code`, `rows --lint`, `stamp`, `recent`,
  `approve`, `lock --gate`, `batch --skipped`, `terminal --deferred-review`).
  `/execute-plan` runs Verification through `delegate-verify.sh`. Review
  tasks receive a base ref and produce the diff themselves. `/gh-create-pr`
  inventories plans and relay files with `pr-artifacts.sh` (read-only; it
  never runs `git rm`). `/commit` and the release skills read branch,
  version, bump, and fingerprint facts from `git-preflight.sh`.
  `sync-kit-scripts.sh` copies `plan-status.sh` and `delegate-verify.sh`
  from delegate into the lifecycle skill. The five lifecycle
  `model-tiers.md` copies are a compact generated excerpt (Fallback,
  per-tool resolution, review runners, and the summary); edit the canonical
  file and run `sync-model-tiers.sh`. `skill-budget.sh` checks each skill's
  own bytes and its closure (the skill file plus the `.md` files it links
  directly) against `scripts/nng-kit-skill-budgets.tsv`.
- lifecycle 0.13.0: `/conduct` Gate B Approve writes `gate_b_sha` via
  `plan-status.sh approve`, then offers a fresh session. That session
  starts at Stage 4 only when `lock --gate` matches. A mismatch, a missing
  stamp, or a legacy plan still requires Gate B. Stage 5 skips its lean
  review rounds only when this session's execute fingerprint is unchanged
  and `head` equals the review base. The closing top pass and the security
  pass still run.
- lifecycle 0.13.0: three budget targets are the achieved size, because
  meeting the original number would drop a rule. `execute-plan` own 18864
  (was 14000) and closure 60991 (was 58500), blocked by the wave schedule
  and single Dispatch-line rule, the in-host top@session paragraph, the
  summary checklist, and the closure's linked references. `gh-create-pr`
  own 12014 (was 9500), blocked by the Keep/Drop questions, the printed
  git rm, `/relay:discard`, and `/commit` commands, the stop rules, and
  Safety.
- delegate 0.9.0: `plan-status.sh` gains the lifecycle commands above.
  Delegate-backend `rows` selection is unchanged. `delegate-verify.sh`
  remains the verification runner. The delegate `model-tiers.md` copy
  stays the full canonical file.

## 2026-11-09

- lifecycle 0.12.2: Cursor plugin manifests (`.cursor-plugin/`) so the
  plugin can be imported as a Cursor team marketplace and used in Cursor
  Cloud Agents.
- relay 0.4.1: Cursor plugin manifest plus a Cursor-format `sessionStart`
  hook (`hooks/cursor-hooks.json`) for Cursor installs; Cursor Cloud
  Agents don't run plugin hooks, so use `/relay:pickup` there.
- lifecycle 0.12.1: `/conduct` now downgrades to no-commit when the Stage 5
  review base (fetch or merge-base) cannot be resolved, and stops without
  pushing or opening a PR when there is nothing to commit, unless a reused
  branch with approved existing commits still has work to ship.
- lifecycle 0.12.0: new `/lifecycle:conduct` skill — drives brainstorm →
  make-plan → critique plan → execute-plan → full critique change, then
  branch/commit/push or a PR per an up-front finish mode; hands-off after
  plan approval and downgrades to no-commit on any dirty review or failed
  verification.
- delegate 0.8.0: a deterministic verify script
  (`delegate-verify.sh`) replaces the low-tier LLM verifier for
  execution and `/delegate:review` Verification — exit codes 0/1/3/2
  distinguish pass, command failure, tree mutation and usage error;
  `runs:` records now store token usage (`tokens_in`, `tokens_cached`,
  `tokens_out`) collected by `delegate-usage.sh` from Cursor,
  Antigravity and Devin run outputs.
- lifecycle 0.11.0: small-plan fast lane — plans the planner records
  `Plan size: small` skip the per-wave review lines and the mid-tier
  review passes (final top-tier pass unchanged); the `runs:` schema
  gains the token fields above.
- delegate 0.7.1: `execute-via-core.md` trimmed by about a quarter
  (37.5 KB → 27 KB) — model default and fallback fields are stated once
  (one table the status audit and verdict steps refer to); external
  review-runner steps (Devin Fusion, Cursor ask, Antigravity plan) moved
  to `references/review-runner.md`, read only for those reviews and by
  `/delegate:review`. Wording only; no behavior change.
- delegate 0.7.0: review runners — each delegated batch is reviewed at its
  strongest map Review (`mid`, read-only Opus Task, host, or an external
  read-only reviewer: Devin Fusion `--permission-mode auto`, Cursor
  `--mode=ask`, Antigravity `--mode plan`); new `delegate-review-launch.sh`
  (git guard that reverts any reviewer edit, scope check, launch, verdict
  trailer → PASS/FIX/FAIL); a PASS also needs the verifier and scope check
  clean; reviewer failure stops and asks; new `/delegate:review` for the
  final whole-branch review; `plan-status.sh review`; review brief template;
  Devin Fusion allowed only as a reviewer; contract tests cover review flags.
- lifecycle 0.10.0: `/execute-plan` honors external `top@*` reviews
  (in-host when the host is that tool, otherwise defers to
  `/delegate:review`); `/critique change` skips lean rounds and the closing
  pass after a converged delegate PASS (security pass still runs);
  `model-tiers.md` documents review runners; drafting rules generate the
  final-review Dispatch line; execution status gains `last_skill: review`.
- lifecycle 0.9.0: `/make-plan` asks for (or accepts `runner=`) a **Runner
  policy** and records it under Assumptions; drafting rules map `auto`, `pin`,
  `order`, and `round-robin` to Execution-map runners, and plan updates can
  re-route rows that are not `done`. Cursor `mid` in `model-tiers.md` pins
  `grok-4.7-high` with logged `auto` fallback (drops stale no-mid-pin wording).
- delegate 0.6.0: `plan-status` allows Cursor `mid` rows; `execute-via-cursor`
  resolves the mid pin and no longer refuses mid-tier dispatch; README matches
  the new routing.

## 2026-11-08

- delegate 0.5.0: map-routed execute-via-* (scripts for launch, verdict, and
  status); skills shrink to bindings; Antigravity runs without `AGY_ENABLED`;
  on Cursor, all-low `Model: auto` maps to `auto(router)`; contract and CI
  always run Antigravity.
- lifecycle 0.8.1: execution-status documents `auto(router)` and script writer
  notes; drafting-rules forbid `mid` rows on `delegate:cursor` (Cursor has no
  mid pin) and say to escape a literal `|` in map cells as `\|`; model-tiers
  uses parked wording (no `AGY_ENABLED` gate).
- lifecycle 0.8.0: `model-tiers.md` splits top tier by role (`top-plan`,
  `top-review`, optional `top-critique`), makes `execute` a map tier, documents
  the grunt-work rule and per-tool pins (Cursor Grok/Composer, Devin SWE-2
  first, Antigravity Gemini-only for execute/mid/low). Antigravity rows are
  active until 2026-11-26. Planning skills and `LIFECYCLE.md` use the new role
  names; Devin delegate docs match Cursor/Antigravity pinned-only execute
  behaviour.
- delegate 0.4.1: synced `references/model-tiers.md` matches the lifecycle 0.8.0
  tier chains and Antigravity metadata.
- lifecycle 0.7.0: execution-map v2 routing columns (tier, runner, files,
  acceptance, review); `/make-plan` adds a `## Dispatch` section; approved plans
  lock the body with `plan_sha`; brainstorm and plan files use `YYYY-MM-DD`
  naming; batched `AskQuestion` during planning; `/execute-plan` refuses a
  plan whose body changed after approval, accepts step-scope IDs, keeps each
  step to its listed files, and leaves delegate steps to their Dispatch lines.
- lifecycle 0.6.1: the marketplace listing now reports the same version as the
  plugin itself, and `LIFECYCLE.md` documents installing the plugin on Devin,
  Cursor and Antigravity alongside Claude Code.
- relay 0.4.0: skills are tool-neutral across Claude Code, Devin, Cursor and
  agy. The SessionStart hook resolves the project directory on each tool and
  emits Cursor's native context output; `RELAY_*` values fall back to
  `~/.config/relay/env` when unset; without the Dropbox MCP, remote access is
  read-only via `dbxcli` (claims and writes need Claude Code). Each skill also
  carries its own copy of the `format.md` and `storage.md` references, so
  links keep resolving when a skill folder is copied or linked elsewhere.

## 2026-11-06

- exec-observe 0.5.0: the run pane says what is running and lets you act on it.
  A **task** row shows the plan and step scope from the run's brief; **now**
  says `⚙ <tool> <file>`, `✎ writing a reply`, `… thinking` or `waiting for the
  model`, and how long the stream has been quiet before the 90 s stall; **says**
  shows the latest agent message. Counters hide zero kinds and show failures in
  red; the meaningless activity strip is replaced by events and time since the
  last event. Buttons gain hotkeys (`v` Full/Compact, `f` Show filter
  all/msgs/tools/errors, `c` copy session id, `r` copy resume command, `e`
  stderr), and Full view wraps rows. Fixes Cursor messages being shown twice
  (streamed deltas plus the final message) and spaced punctuation (`7 , 8 .`).
  Visuals: the RUNNING badge spins while the run is running and the elapsed time
  ticks live; timeline tags are colored by kind (read blue, search cyan, edit
  green, shell pink, task purple, errors red); a sparkline shows events per
  poll; a quiet gauge fills toward the stall and turns amber past half.
  Elapsed time comes from the run itself (Cursor event timestamps, else the
  `.err` file's creation) and stops at `.exit`, so it no longer resets when a
  session starts; a dead run found at session start shows as stalled at once.
  Text from the stream is stripped of control characters before it is drawn,
  and `r` offers a resume command only for a plain session id.
- lifecycle 0.6.0: skills can be vendored into consumer repos (Devin Cloud
  workspaces, other machines) via `plugins/lifecycle/scripts/vendor-skills.sh`.
  It copies `plugins/lifecycle/skills/*` from a `lifecycle-v*` tag into
  `<repo>/.agents/skills/` and stamps `.nng-kit-version`; `--check` fails on any
  drift from the stamped tag. The `plugins/lifecycle/ci/vendor-check` composite
  action runs the check in consumer-repo CI
  (`nigelng/nng-kit/plugins/lifecycle/ci/vendor-check@lifecycle-vX.Y.Z`).

## 2026-11-05

- lifecycle 0.5.0: plan execution status gains per-run records. Each finished
  `/execute-plan` or `delegate` run appends a `runs:` entry to the plan's
  `execution:` frontmatter (backend, requested and resolved model, effort,
  start/end, review findings, FIX loops, fallback, outcome) and a matching
  `Run:` line in its `### Run` stanza. A model the CLI does not report is
  recorded as `auto(unresolved)`.
- delegate 0.4.0: `execute-via-cursor`, `execute-via-agy` and
  `execute-via-devin` read the model each CLI actually reports and write it to
  the run record verbatim.
- exec-observe 0.4.0: the pane shows Devin runs. Devin does not stream, so the
  pane shows the run as running until it exits, then reads the conversation
  export and shows the summary.
- delegate 0.3.0: `/delegate:execute-via-devin` hands implementation to the Devin CLI with an exact pinned model (never Adaptive or Fusion). Headless runs use print mode and a conversation export; a resolved model that differs from the requested slug fails the run. Repository contents go to Cognition. The skill deletes Devin's run files (which can hold secrets) once the verdict is final, and the README now warns that headless runs auto-approve every tool and, for Devin, skip the workspace-trust check.
- lifecycle 0.4.0: `model-tiers.md` adds per-row `status: active|parked` and
  `until: YYYY-MM-DD` metadata plus a new `execute` tier (per-backend delegate
  default pin). Cursor sets `execute` to `grok-4.7-high` → `auto` (logged
  fallback only), `low` to `claude-haiku-5-5-high` → `composer-2.5`, and `mid`
  to none (escalates to `claude-code`). Devin pins `top` (`gpt-6-astra-medium`),
  `execute` (`swe-2-high` until 2026-11-30 → `gpt-6-1-terra-high`), `mid`
  (`gpt-6-1-sol-high` → `gemini-4-argon-medium` until 2026-12-01), and `low`
  (`gpt-6-1-terra-high`), with guidance for standalone Fusion/Adaptive tasks.
  Antigravity (`agy`) rows are marked `status: parked (agy-ai-pro)` unless
  `AGY_ENABLED=1`. Resolver rules skip expired `until:` rows (logging
  `fallback: expired <slug>`) and forbid unlogged router (`auto`, `adaptive`)
  runs in review loops.
- delegate 0.2.0: when `model=` is omitted, `/delegate:execute-via-cursor` and
  `/delegate:execute-via-agy` now resolve the backend's `execute` pin from
  `model-tiers.md` and always pass `--model <slug>`; platform Auto is used only
  as a logged fallback. `delegate` now ships its own synced copy of
  `model-tiers.md` under `plugins/delegate/references/model-tiers.md`.
  `/delegate:execute-via-agy` stops unless `AGY_ENABLED=1`, reports "agy is parked; set AGY_ENABLED=1 to re-enable", and writes nothing.
- lifecycle 0.3.1: the `/make-plan` template's Rollback section now asks
  steps that force-push, rewrite history or delete remote refs to check
  repository rulesets (`gh api repos/<owner>/<repo>/rulesets`) as well as
  classic branch protection. Rulesets can block force-pushes or require signed
  commits even when branch protection returns 404.
- delegate 0.1.3: contract tests under `plugins/delegate/tests/` (help-fixture
  flag inventory, stub NDJSON predicates, skill predicate-string guard).
  README documents Long runs (`safe` / `no-force` in tmux as the interim) and
  the local smoke / version-check scripts. Source-of-truth wording no longer
  names the private repo.

## 2026-11-04

- relay 0.3.0: storage is configured with **`RELAY_BACKEND`** (`dropbox` or
  `onedrive`, when supported) and **`RELAY_ROOT`**; optional **`RELAY_LEGACY_ROOT`**
  for read/list on a previous remote root (no claims there). **`RELAY_DROPBOX_ROOT`**
  remains a deprecated alias. New **`references/storage.md`** documents abstract
  remote operations and per-backend mapping; skills and **`format.md`** use
  backend-neutral “remote” wording. Repo handoffs live under **`docs/relay/`**;
  **`docs/handoffs/`** is still read for pickup, check, SessionStart, and orphan
  scan. **`/relay:save`** writes only the new path and can offer a local
  **`git mv`** migration first; **`/relay:pickup`** can migrate all legacy repo
  files and offers guarded remote folder migration plus straggler adoption.
  OneDrive is documented but not implemented (repo-only until an adapter lands).
  A tab or newline in a root env value resolves to `invalid-root` (repo-only).
- lifecycle 0.3.0: **`docs/plans/**`** may be committed when the repo tracks that
  path; **`/commit`** stages plan files only when they are not gitignored and
  belong to the change. **`/gh-create-pr`** adds a **planning-artifacts gate**:
  changed plans get Keep/Drop; changed **`docs/relay/**`** (and legacy
  **`docs/handoffs/**`**) get Keep/Discard via **`/relay:discard`**; another
  branch's relay file can be dropped only when it has no remote twin. Dropped
  plans get a PR-body permalink before removal. **`LIFECYCLE.md`** and
  **`/make-plan`** note that plans are committable and the gate decides what
  ships.

## 2026-11-03

- lifecycle 0.2.0: canonical **model-tiers** policy (`top` / `mid` / `low`
  per-tool chains) lives in `plugins/lifecycle/model-tiers.md`; skill copies
  stay in sync via `bash scripts/sync-model-tiers.sh` (`--check` in CI).
  `/brainstorm`, `/make-plan` and `/critique plan` run as top-tier sessions;
  `/critique change` runs up to two lean mid-tier rounds plus at most two
  top-tier passes per run (escalate + closing pass); `/execute-plan` uses
  mid-tier review passes with one top-tier final pass (plus at most one
  escalation), and `haiku` map rows fall back to `mid` when capped.
  Behaviour-changing `/execute-plan` steps follow `test & implement → lint →
  verify` (justified skip + validate checks for docs/config). Includes token
  trims, changelog and git-safety tightening across the skill chain, portable
  byte-identity checks for vendored references, and optional rule summary-block
  sync when marker comments are present.
- delegate 0.1.2: `/delegate:execute-via-cursor` and
  `/delegate:execute-via-agy` default to the backend's Auto model when `model=`
  is omitted, and the vendored **execution-status** reference stays byte-synced
  with `lifecycle` (enforced by the portable drift guard).

## 2026-11-02

- Sync commits now list the plugins and versions they change, plus the new
  lines from this changelog, instead of a bare snapshot note.
- delegate 0.1.0 (new plugin): `/delegate:execute-via-cursor` (Cursor `agent`)
  and `/delegate:execute-via-agy` (Google Antigravity `agy`). Both skills
  share one core reference and one brief template. Claude Code gates the run,
  reviews the diff and drives the PASS / FIX / FAIL loop. Install the CLI for
  the backend you use.
- exec-observe 0.3.0 replaces the retired observe plugin. **Breaking:**
  uninstall `evc-observe@nng-kit` and install `exec-observe@nng-kit`
  (`claude plugin uninstall evc-observe@nng-kit`, then
  `claude plugin install exec-observe@nng-kit`). Run files are renamed from
  `evc-run-<n>.{ndjson,err,exit}` to
  `exec-run-<backend>-<n>.{ndjson,err,exit}`. The `/exec` command replaces
  `/evc`. The header shows a backend badge for Cursor and Antigravity runs.
- lifecycle 0.1.1: `execution-status.md`, `LIFECYCLE.md` and `plan-template.md`
  now point to `/delegate:execute-via-cursor` and `/delegate:execute-via-agy`.
  `execute-via-cursor` moved from local-only into the published `delegate`
  plugin.

## 2026-11-01

- relay 0.2.0: one-time import of a legacy `.claude/handoff/active.md`;
  `/relay:check` reports handoff files whose branch is gone and
  `/relay:pickup` offers to clean them up on the default branch. Supersedes
  the older `handoff` plugin.
- Snapshots of this repo are now GitHub-signed commits (shown as Verified).

## Earlier

- Initial releases of `lifecycle`, `evc-observe` and `relay`.

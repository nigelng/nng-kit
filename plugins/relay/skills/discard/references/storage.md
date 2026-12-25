# relay storage

Backend seam for remote handoff storage. Front-ends (the claude.ai chat skill and the agent plugin skills) name the operations in this file; each backend supplies the call. Layout, locks, and claim-first verbs are in [format.md](format.md).

Personal roots and space names are **not** part of this spec. Code selects a backend with `$RELAY_BACKEND` and a root with `$RELAY_ROOT`. Chat skills supply their own. There is no default root and no default backend.

## Operations

| Operation | Class | Meaning |
| --- | --- | --- |
| `create_if_absent` | sync, atomic | Create a file at a path with the given body. Succeeds only when that path was absent. On conflict, returns the backend's conflict signal: the path already existed, with no overwrite and no autorename. |
| `list` | sync read | List one folder. Follow pagination to the end. An unfinished listing is **unknown** — never guess. |
| `read` | sync read | Return one file's body. |
| `move` | eventual | Move or rename a file or folder. The call may return before the namespace updates. The return value is not a correctness signal. Confirm later with `list`. |
| `delete` | eventual | Remove a file or folder. Same rule as `move`: the return value is not a correctness signal. Confirm later with `list`. |
| `create_folder` | sync, not a claim | Create a folder. An "already exists" result is an ordinary outcome, not a claim. |

`create_if_absent` is the only correctness signal. `move` and `delete` are cleanup.

## `atomic_create`

`atomic_create` means `create_if_absent` is synchronous and exclusive: exactly one concurrent caller succeeds, and every other caller receives the conflict signal.

| Backend | Status | `atomic_create` | Conflict signal |
| --- | --- | --- | --- |
| `dropbox` | implemented | yes, via MCP `create_file` only | `[ALREADY_EXISTS]` |
| `gdrive` | implemented | yes, via `relay-drive.sh create-lock` only | exit 3, `CONFLICT` |
| `onedrive` | planned / unverified | no, until the mapping below is verified | 409 `nameAlreadyExists` (planned) |
| any other value | unimplemented | no | — |

A backend without `atomic_create` may mirror (write pending files) and must not offer claim-first verbs. Claim-first verbs are Execute, Discard, and lazy expiry, and any create of a file under `locks/`.

An unimplemented backend is **repo-only**: no mirror and no remote calls. `onedrive` stays in that set until a later plan ships an adapter. Do not send that traffic to Dropbox.

## Env

Pick the backend from the environment before any remote call (process env; `~/.config/relay/env` fills keys still unset):

- `$RELAY_ROOT` set — backend is `$RELAY_BACKEND`, or `dropbox` when `$RELAY_BACKEND` is unset.
- `$RELAY_ROOT` unset and `$RELAY_DROPBOX_ROOT` set — backend `dropbox`, root `$RELAY_DROPBOX_ROOT`. That name is a deprecated alias.
- Neither root set — repo-only.
- Backend `gdrive` — `$RELAY_ROOT` is the Drive **folder id** of the root, not a path. The folder must be in My Drive; shared drives are not supported. Set `$RELAY_BACKEND=gdrive`; it is never a default.
- Backend `onedrive`, or any other value — repo-only. Name the backend in the message.

## Repo-only

The committed repo file (path in [format.md](format.md)) is git, not one of the operations above. Repo-only means read, write, and delete that file, and skip every remote operation. Say why: no root, an unimplemented backend, or an unknown backend.

## Dropbox

Implemented. `atomic_create` is MCP `create_file`, which fails synchronously with `[ALREADY_EXISTS]` when the path exists (no overwrite, no autorename).

Paths sit under `<root>`: `$RELAY_ROOT`, or `$RELAY_DROPBOX_ROOT` when only the deprecated alias is set. Role paths (`pending/`, `archive/`, `locks/`) are in [format.md](format.md).

| Operation | Call |
| --- | --- |
| `create_if_absent` | MCP `create_file` |
| `list` | MCP `list_folder` (follow `cursor` / `has_more` to the end) |
| `read` | MCP `fetch` |
| `move` | MCP `move` |
| `delete` | MCP `delete` |
| `create_folder` | MCP `create_folder` |

relay does not call `check_job_status`. After `move` or `delete`, confirm with `list`.

### `dbxcli` fallback

`dbxcli` `list` and `read` (`ls`, `get` to a temp file) may substitute for an unavailable MCP read tool on any surface. Every `dbxcli` write — `move`, `delete`, `create_folder`, or a pending-file upload — applies only when the Dropbox MCP `create_file` tool is available (a partial MCP surface, i.e. Claude Code). When `create_file` is absent, follow § Without the Dropbox MCP: remote access is read-only and writes are refused with `remote claim needs Claude Code (Dropbox MCP)`.

When a `dbxcli` write is allowed, discover the subcommand with `dbxcli … --help --output=json`, then pass `--output=json` on the call.

`dbxcli` upload does not provide `atomic_create`. Its behaviour when the path already exists is unverified, so a `dbxcli` write is not a conflict signal; `dbxcli` writes apply only when the Dropbox MCP `create_file` tool is available. Lock files (`locks/*.lock`, including rev locks) are created with MCP `create_file` only. When a step needs a lock and MCP `create_file` is unavailable, stop.

## Without the Dropbox MCP (Devin, Grok, agy)

On tools without the Dropbox MCP `create_file` tool, remote access is read-only:

- `list` and `read` may use `dbxcli` (`dbxcli ls`, `dbxcli get` to a temp file).
- Claim (`create_if_absent`), mirror writes, `create_folder`, `move`, and `delete` on the remote are refused. Say exactly: `remote claim needs Claude Code (Dropbox MCP)`. Never create a lock with `dbxcli`. Never write to the remote root with `dbxcli`.
- A branch-file handoff with `mirror:` set keeps the pickup "twin can't be claimed" path: warn that the twin may still be pending, ask **Execute anyway / Cancel**; **Execute anyway** deletes only the repo file — no remote write.
- A remote-only handoff (pending list, no repo file) is view only: Execute is refused with the message above; tell the user to run `/relay:pickup` in Claude Code.
- `/relay:save` writes the repo file only; the mirror step is refused with the message, and the handoff stays repo-only.
- `/relay:discard` discards the repo file only after the usual confirm; no remote lock, `move`, or `delete`.
- Unmirrored repo files are unchanged.

## Google Drive

Implemented through the Google Workspace CLI (`gws`) and one helper. Run it, do not source it; `<relay-plugin>` is the plugin directory (`../..` from a skill's own directory). Pass the resolved root in the environment:

```bash
RELAY_ROOT="$root" bash <relay-plugin>/scripts/relay-drive.sh <operation> …
```

This section replaces every Dropbox call and Dropbox MCP condition in the skills. Where a skill asks whether MCP `create_file` is available, ask instead whether `relay-drive.sh check` exits 0. `dbxcli` and the Dropbox MCP never touch a `gdrive` root. Claims work on every surface that has `gws` logged in, including Devin, Grok and agy.

| Operation | Call |
| --- | --- |
| `create_if_absent`, pending file | `create-pending <id>__<slug>.r<rev>.md <body-file>` |
| `create_if_absent`, lock | `create-lock <id>.lock "<body>"` or `create-lock <id>.r<rev>.lock "<body>"` |
| `list` | `list pending`, `list archive`, `list locks` (all pages, one name per line) |
| `read` | `read pending <name>`, `read archive <name>`, `read-readme` |
| `move` | `move <pending-name> <state>-<pending-name>` |
| `delete` | `delete archive <name>`, `delete locks <name>` (moves to the Drive trash) |
| `create_folder` | `ensure-folders` |

| Exit | Meaning |
| --- | --- |
| 0 | Done. For `create-lock`: this surface owns the claim. |
| 2 | Refused: bad name, bad root, or a pending file that cannot be claimed. Show the message. For a mirrored handoff, use the "twin can't be claimed" confirm. |
| 3 | **The conflict signal.** |
| 4 | Unknown: API or network error, or an unfinished listing. Stop that step; never treat it as success or as a conflict. |
| 5 | `gws` or `jq` is missing, or `gws` is not logged in. Remote access is read-only at best (below). |

### Why the claim is atomic

Drive allows several files with one name in a folder, so a create by name never conflicts. File ids are unique: a create with a pre-generated id that is already used returns HTTP 409. `create-pending` requests two ids from Drive and stores them on the pending file as the properties `relayLock` (terminal lock, the same for every rev) and `relayNextLock` (this rev's edit lock). All claimants create the lock with that one id, so one succeeds and the rest get 409.

- Create pending and lock files with `relay-drive.sh` only. A file added by hand, by a connector or by a plain `gws` upload has no lock id and cannot be claimed (exit 2).
- A lock whose create timed out may exist. Trying again then reports a conflict: at most the handoff is lost, it never runs twice.
- `relay-drive.sh probe` tests this on the real root: eight parallel creates with one id, then it trashes the probe file. Run it once per root before relying on claims.

### Without `gws`

A Google Drive connector or MCP server may stand in for `list` and `read` only (`search_files` with `parentId = '<folder-id>'`, following `nextPageToken`, then `read_file_content`). Do not claim, mirror, edit, move or delete through it: what its `create_file` does with an id already in use is undocumented. Say `remote claim needs the gws CLI`, then follow the read-only behaviour in § Without the Dropbox MCP with that message.

claude.ai chat stays on Dropbox: it cannot pick up a handoff mirrored to Drive.

## OneDrive

**Planned / unverified. Not implemented.** `$RELAY_BACKEND=onedrive` is repo-only. The table is the contract for the next plan. Skills must not call Graph until that plan verifies the conflict signal and sets `atomic_create` to yes.

Intended `create_if_absent`:

`PUT /me/drive/root:/{item-path}:/content?@microsoft.graph.conflictBehavior=fail`

`{item-path}` is `$RELAY_ROOT` joined with the role-relative path, with no leading slash, then URL-encoded. This spec fixes neither a drive nor a root. A root outside the signed-in user's default drive uses `/drives/{drive-id}/root:/{item-path}:` in place of `/me/drive/root:`.

Planned conflict signal: HTTP **409** whose Graph error `code` is `nameAlreadyExists`. Match the code, not the message text. Recorded as **planned; verify when implementing**: the PUT is atomic, does not overwrite, and does not autorename. The `driveItem` conflictBehavior attribute documents `replace` as the PUT default, and the put-content reference does not describe this parameter or its behaviour under concurrency, so `fail` has to be proven against the real drive. A PUT that omits it is not `create_if_absent`. Treat **201 Created** as success. A **200** that means the item was replaced fails verification; leave `atomic_create` at no.

Lock and handoff bodies use this simple PUT (small files). `createUploadSession` is a different API: a 409 from it can arrive before any file is committed, so it is not `create_if_absent`.

| Operation | Graph call (planned) | Verify |
| --- | --- | --- |
| `create_if_absent` | `PUT …/root:/{item-path}:/content?@microsoft.graph.conflictBehavior=fail` | 201 versus 409 `nameAlreadyExists`. Two concurrent creates of one lock path: exactly one succeeds. |
| `list` | `GET …/root:/{folder-path}:/children` | Follow `@odata.nextLink` until it is absent. A truncated page is **unknown** — never guess. |
| `read` | `GET …/root:/{item-path}:/content` | Follow the redirect and return the body. |
| `move` | `PATCH …/root:/{item-path}` with a new `parentReference` and `name` | 200 or 202. Confirm with `list`. |
| `delete` | `DELETE …/root:/{item-path}` | Not a correctness signal. Confirm with `list`. |
| `create_folder` | `POST …/root:/{parent-path}:/children` with `name`, `"folder": {}`, and `"@microsoft.graph.conflictBehavior": "fail"` | 409 `nameAlreadyExists` when the name is taken. Not a claim. |

Until that conflict check passes, OneDrive has no `atomic_create` and must not offer claim-first verbs. Until the adapter exists, the backend is unimplemented, so it is repo-only (no mirror either).

### Auth prerequisites (next plan)

Auth, token storage, and the HTTP client are out of scope here. The next plan needs all of the following before the first OneDrive call:

1. An Entra app registration. Least privileged delegated scope for the content PUT is `Files.ReadWrite`. Use `Files.ReadWrite.All` or `Sites.ReadWrite.All` only when the root is outside the signed-in user's default drive. Confirm the scope when implementing.
2. Token acquisition and refresh. Store the token in the OS keychain. Keep it out of the repo, out of `settings.json`, and out of this file.
3. An HTTP client that maps status codes onto the table above. For `create_if_absent`, 409 `nameAlreadyExists` is the conflict signal and 201 is success. Any other 4xx or 5xx, on any operation, is an error. Confirm the service honours `conflictBehavior=fail` on the PUT URL, including however `@` is encoded.
4. The concurrency check in the `create_if_absent` row. `atomic_create` stays no until it passes.
5. claude.ai chat stays on Dropbox. The Microsoft 365 connector's write and create-if-absent support is unverified.

## Which class may do what

| Class | Use |
| --- | --- |
| `create_if_absent` on a backend with `atomic_create` | Terminal locks, rev locks, and any create that must not clobber |
| `create_if_absent` on an implemented backend without `atomic_create` | Pending mirror only. A conflict result from that write is meaningless. |
| `list`, `read` | Lookups. Identity comes from filenames; see [format.md](format.md). |
| `move`, `delete` | Cleanup after a lock is already held. Re-check with `list`. |
| `create_folder` | Make sure `pending/`, `archive/`, and `locks/` exist. |

# next-steps

> Modified in nng-kit from Anthropic's claude-plugins-community (Apache-2.0); see [NOTICE](NOTICE).

After each turn, suggests up to three next prompts above the input box.

```
next:
  1: run the tests you just wrote
  2: do the same for the settings page
  3: /code-review high
  0: dismiss
```

Press `1`, `2` or `3` from an empty prompt box (or click one) and that prompt is written into the box as a draft. Edit it, then press Enter yourself. `0` dismisses. The top suggestion also shows as the box's dim ghost text, so Tab takes it.

The plugin never submits a prompt on its own.

## How it works

It is a function-hooks plugin (`hooks/register.tsx`):

- `turn.complete`: forks the session with `$.model.fork` to ask for likely next prompts. The fork shares the session's prompt cache, so it costs about one short reply.
- `$.command.list`: the session's skills and slash commands (plugin, user and MCP ones with their descriptions) go into the fork's question, so a suggestion can be `/skill arguments`. A suggestion that names a command the session does not have is dropped.
- `ui.render` on `AbovePrompt`: draws the suggestions as buttons.
- A press calls `$.prompt.fill`; the top suggestion goes to `$.prompt.suggest`.
- `turn.start`: hides the suggestions.
- A session with nobody at the prompt (`claude -p`, an SDK host) never forks. A `claude --bg` background session runs the full terminal UI and looks attended to the plugin, so turn it off there with `NEXT_STEPS_OFF` (below).
- A subagent's turn, or a turn that ends while background agents still run, asks nothing: the main thread picks up again when they finish.
- A fork that hasn't answered after 45 seconds stops showing "next steps…"; its late reply is dropped.
- A prompt longer than 600 characters is dropped rather than cut, and a suggestion repeating another (whatever its case) is dropped.
- The list draws on one row when it fits the band's width, else one per row.

Suggestions draw in the terminal. Other surfaces show nothing.

## Options

| Option | Default | What it does |
| --- | --- | --- |
| `minAnswerChars` | `80` | Skip suggestions after answers shorter than this |
| `suggestSkills` | `true` | Tell the suggester which skills and slash commands the session has |
| `layout` | `auto` | `auto`: one row when the list fits, else one per row. `rows`: one per row whenever the band has room |
| `language` | empty | Write suggestions in this language (for example `French`); file names, commands and identifiers stay as they are |

## Turning it off for a session

Set `NEXT_STEPS_OFF` to anything but empty, `0` or `false`, and next-steps neither forks nor draws in that session. For a background session pass it through `--settings`, which reaches the session whatever else is running:

```bash
claude --bg --settings '{"env":{"NEXT_STEPS_OFF":"1"}}' "…"
```

A plain `NEXT_STEPS_OFF=1 claude --bg …` works only when that command also starts the background service: a session started while the service is already up gets the service's environment, not the shell's.

## Cost

The fork re-reads the whole conversation from the prompt cache after every answer of at least `minAnswerChars` characters. Cache reads are billed at a fraction of the input price, but on a long session that is still a sizeable read per turn. Raise `minAnswerChars` or disable the plugin if that matters.

## Tests

`claude plugin test plugins/next-steps` (needs Claude Code 2.1.332 or later).
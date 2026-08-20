# cmux runner

`cmux` is a terminal-workspace manager controlled through its Unix-socket CLI.
Overwatch's `:cmux` runner is the default. The installed CLI reports the
following execution primitives:

```sh
cmux new-workspace --name "agent-name" --cwd /path/to/project --command "codex ..."
cmux send --workspace workspace:1 --surface surface:1 "prompt text\n"
cmux read-screen --workspace workspace:1 --surface surface:1 --scrollback --lines 200
```

`new-workspace` accepts `--name`, `--description`, `--cwd`, `--command`,
repeatable `--env KEY=VALUE`, and `--focus`. Use `cmux identify --json` or
`cmux tree --all` to discover targets. Commands accept UUIDs, short references
such as `workspace:1` and `surface:1`, or indexes.

`send` writes text to a terminal surface; `\n` submits Enter. `read-screen`
returns terminal text, with optional scrollback. cmux also exposes agent hook
commands (`cmux hooks setup <agent>`), but an initial Overwatch runner should
use the generic workspace, send, and read primitives for every client.

Source: local `cmux --help`, `cmux new-workspace --help`, `cmux send --help`,
and `cmux read-screen --help`; upstream [API docs](https://cmux.com/docs/api).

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

For the initial generic integration, Overwatch adds a unique completion-token
instruction to each prompt and polls scrollback until that exact turn token is
printed. It retains a per-session screen boundary, so an earlier turn's token
or output cannot complete a later turn. This works without changing the user's
global cmux hook configuration; a future event-stream adapter can use
preinstalled cmux agent hooks for stronger lifecycle detection.

Configure a particular cmux instance in the DSL with:

```ruby
runner :desktop do
  kind :cmux
  socket_path "~/.local/state/cmux/cmux.sock"
  socket_password_env "CMUX_SOCKET_PASSWORD"
  window "window:1"
end
```

`socket_path` maps to `CMUX_SOCKET_PATH`. `socket_password_env` names the
environment variable from which Overwatch should read the socket password; it
does not contain the password itself. `window` selects the window in which new
workspaces are created. Together these fields distinguish multiple running cmux
instances and windows on the same machine.

Source: local `cmux --help`, `cmux new-workspace --help`, `cmux send --help`,
and `cmux read-screen --help`; upstream [API docs](https://cmux.com/docs/api).

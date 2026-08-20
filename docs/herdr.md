# herdr runner

`herdr` is a persistent terminal workspace manager with first-class coding-agent
awareness. An Overwatch `:herdr` runner should create or select a workspace,
split an available shell pane, start the desired client, then prompt and wait:

```sh
herdr pane split --current --direction right --cwd /path/to/project --no-focus
herdr agent start researcher --kind codex --pane w1:p2 -- --model gpt-5
herdr agent prompt researcher "Research the project." --wait --timeout 120000
herdr agent read researcher --source recent-unwrapped --lines 120
```

The installed CLI supports `claude`, `codex`, `cursor`, `omp`, and `opencode`.
`agent start` requires an existing pane at an interactive shell prompt and
accepts client-native arguments after `--`. `agent prompt --wait` settles at
`idle`, `done`, or `blocked`; a runner must inspect a blocked state rather than
automatically approving it.

Herdr's control CLI is designed to run only from a managed pane. A future
runner must check `HERDR_ENV=1`; otherwise report that Herdr control is
unavailable. IDs returned by Herdr (`w1`, `w1:t1`, `w1:p1`) are opaque and
should be retained rather than inferred.

Configure a local or remote Herdr session in the DSL with:

```ruby
runner :cloud do
  kind :herdr
  remote "agent@builder.example.com"
  session "overwatch"
  config_path "/etc/herdr/config.toml"
end
```

Without `remote`, Overwatch should control the local Herdr session and require
`HERDR_ENV=1`. Herdr's `--remote` flag attaches the interactive application and
cannot prefix control subcommands. With `remote`, Overwatch therefore runs the
same control commands through `ssh <remote> ...`; `session` selects the named
persistent session on that host. `config_path` maps to `HERDR_CONFIG_PATH` in
the remote command environment. Shutdown closes only the pane Overwatch created
and leaves the persistent Herdr session running.

Source: local `herdr --help`, `herdr --skill`, `herdr agent start --help`,
`herdr agent prompt --help`, and `herdr pane split --help`; official
[agent guide](https://herdr.dev/agent-guide.md).

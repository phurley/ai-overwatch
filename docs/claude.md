# Claude CLI

Use `claude` for interactive operation and `claude --print "prompt"` for a
non-interactive result. Relevant parameters for an Overwatch adapter are:

| DSL field | Claude parameter |
| --- | --- |
| model | `--model <alias-or-model>` |
| thinking | `--effort <low|medium|high|xhigh|max>` |
| permissions | `--permission-mode <acceptEdits|auto|bypassPermissions|manual|dontAsk|plan>`; `--allowed-tools` and `--disallowed-tools` further constrain it |
| instructions | `--append-system-prompt <text>` (or `--system-prompt`) |
| workspace | `--add-dir <directory>` |

Useful execution controls: `--print`, `--output-format <text|json|stream-json>`,
`--max-budget-usd <amount>`, `--resume`, and `--continue`. Avoid
`--dangerously-skip-permissions` except in a separately sandboxed environment.

Source: local `claude --help`.

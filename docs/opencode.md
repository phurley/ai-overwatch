# OpenCode CLI

Use `opencode run "prompt"` for a runner-managed request. Relevant parameters:

| DSL field | OpenCode parameter |
| --- | --- |
| model | `--model <provider/model>` |
| thinking | `--variant <provider-specific-effort>`; `--thinking` shows thinking blocks |
| permissions | `--auto` automatically approves permissions not explicitly denied |
| workspace | `--dir <directory>` |
| agent level / instructions | `--agent <agent>` selects a configured OpenCode agent; include the remaining task instructions in the message |

Use `--format <default|json>` for captured output; `--continue` or `--session`
resumes a session and `--fork` branches it. `--file` attaches files. Do not use
`--auto` as the default permissions mapping.

Source: local `opencode --help` and `opencode run --help`.

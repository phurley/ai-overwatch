# Cursor Agent CLI

Use `cursor agent "prompt"` interactively or add `--print` for runner capture.

| DSL field | Cursor parameter |
| --- | --- |
| model | `--model <model>`; parameterized models can include bracket overrides |
| thinking | include the provider-supported effort override in the model string when available |
| permissions | `--sandbox <enabled|disabled>`, `--auto-review`, or `--force`/`--yolo` |
| workspace | `--workspace <path>` and repeatable `--add-dir <path>` |
| task mode | `--mode <plan|ask>` or `--plan` for read-only planning |

`--output-format <text|json|stream-json>` is available with `--print`.
`--worktree [name]` runs in an isolated Cursor worktree. An adapter should not
map normal permissions to `--force` or `--yolo` without an explicit policy.

Source: local `cursor agent --help`.

# OMP CLI

Use `omp "prompt"` interactively or `omp --print "prompt"` to return a result.

| DSL field | OMP parameter |
| --- | --- |
| model | `--model <model>` |
| thinking | `--thinking <off|minimal|low|medium|high|xhigh|max|auto>` |
| permissions | `--approval-mode <always-ask|write|yolo>` or `--auto-approve` |
| instructions | `--system-prompt <text>` or `--append-system-prompt <text>` |
| workspace | `--cwd <directory>` and repeatable `--add-dir <directory>` |

Additional controls: `--mode <text|json|rpc|rpc-ui>`, `--no-session`,
`--max-time <duration>`, `--resume`, and `--continue`. `--no-tools` offers a
safe no-tool mode; `--no-pty` disables terminal execution. `yolo` should only
be exposed through an explicit, high-trust permissions policy.

Source: local `omp --help`.

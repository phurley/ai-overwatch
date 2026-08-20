# Codex CLI

For a runner-managed task, use `codex exec "prompt"`. Relevant parameters are:

| DSL field | Codex parameter |
| --- | --- |
| model | `--model <model>` |
| permissions | `--sandbox <read-only|workspace-write|danger-full-access>`; optionally `--approve-for-me` |
| instructions | append the agent instructions to the submitted prompt, or use `--config <key=value>` for supported configuration overrides |
| workspace | `--cd <directory>` and repeatable `--add-dir <directory>` |

Additional controls: `--json` emits JSONL events, `--output-last-message <file>`
captures the final answer, `--ephemeral` disables session persistence, and
`resume` or `fork` continues prior sessions. Do not use
`--dangerously-bypass-approvals-and-sandbox` as a normal permissions mapping.

Source: local `codex exec --help`.

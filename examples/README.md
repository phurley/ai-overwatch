# Examples

## Unreliable Narrator project queue

[`unreliable_narrator_project.rb`](unreliable_narrator_project.rb) runs four
agents in separate cmux workspaces:

- orchestrator: Codex `gpt-5.6-sol`, medium thinking
- worker: Codex `gpt-5.6-terra`, medium thinking
- verifier: OpenCode `openrouter/z-ai/glm-5.2`, medium thinking
- reviewer: Claude `sonnet`, medium thinking

The Ruby task makes exactly one `gh project item-list 1 --owner phurley` call to
collect every open issue. Its `--jq` expression filters project statuses
`Backlog`, `Ready`, `In progress`, and `In review`. All project transitions use
`gh project item-edit`; agents are
explicitly instructed not to mutate project state.

Set the project number and the directory containing the relevant checked-out
repository or repositories:

```sh
export UNRELIABLE_NARRATOR_WORKDIR=/absolute/path/to/checkouts

bundle exec overwatch validate examples/unreliable_narrator_project.rb
bundle exec overwatch run examples/unreliable_narrator_project.rb work_project_queue
```

Project owner `phurley` and project number `1` are the defaults; override them
with `UNRELIABLE_NARRATOR_PROJECT_OWNER` and
`UNRELIABLE_NARRATOR_PROJECT_NUMBER`. Optional cmux selection variables are `CMUX_SOCKET_PATH`,
`CMUX_SOCKET_PASSWORD`, and `CMUX_WINDOW`. The active `gh` account needs access
to the private organization and the `project`, `read:org`, and `repo` scopes.
The Project must have a single-select field named `Status` with the exact option
names `Backlog`, `Ready`, `In progress`, `In review`, and `Done`.

Each worker/check turn has a runner-enforced 15-minute deadline. A timed-out or
failed worker is retried with orchestrator guidance. Verification and review
start in parallel; ordinary rejection routes back through worker rework, while
timeouts let the orchestrator choose worker, verifier, reviewer, or both checks.
After eight cycles the example returns the ticket to `Ready` for human triage.

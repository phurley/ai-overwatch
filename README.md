# ai-overwatch

A small Ruby DSL for declaring AI-agent workflows. An agent is launched through
either `cmux` (the default) or `herdr`; it then runs one of the supported AI CLI
clients: `claude`, `codex`, `cursor`, `omp`, or `opencode`.

```ruby
# workflow.rb
Overwatch.define do
  runner :desktop do
    kind :cmux
    socket_path "~/.local/state/cmux/cmux.sock"
    socket_password_env "CMUX_SOCKET_PASSWORD"
    window "window:1"
  end

  runner :cloud do
    kind :herdr
    remote "agent@builder.example.com"
    session "overwatch"
    config_path "/etc/herdr/config.toml"
  end

  default_runner :desktop

  model :deep_codex do
    cli :codex
    model "gpt-5"
    thinking :high
    level :senior
    permissions :read_only
  end

  model :editor_claude do
    runner :cloud
    cli :claude
    model "opus"
    thinking :high
    level :editor
    permissions :workspace_write
  end

  agent :researcher do
    model :deep_codex
    goal "Find the key facts."
    instructions "Cite primary sources and distinguish facts from inference."
  end

  agent :writer do
    model :editor_claude
    goal "Turn the research into a concise brief."
    depends_on :researcher
  end

  task :decision_brief do
    goal "Deliver a brief a leader can act on."
    agents :researcher, :writer
    context "The repository and its issue tracker are the source of truth."
    success_when "Claims are cited and open questions are explicit."
  end
end
```

Inspect a workflow with:

```sh
bundle exec overwatch workflow.rb
```

`runner` describes a particular terminal environment, not merely a runner kind.
That distinction allows several cmux sockets/windows on one machine and local
or remote Herdr sessions. The first runner is the global default;
`default_runner` can select a different one explicitly. A model inherits that
default unless its block contains `runner :another_runner`.

Runner blocks support the shared `env` and `option` escape hatches in addition
to the named settings shown above. Passwords should be referenced by environment
variable name with `socket_password_env`, never embedded in the workflow.

`model` captures the CLI client, client-specific model identifier, thinking
level, role level, permissions, and an optional runner override. Model
definitions are reusable: the model's symbolic name is what an agent references.
`cli` must be one of `:claude`, `:codex`, `:cursor`, `:omp`, or `:opencode`. An
`agent` adds its goal, instructions, and dependencies.

The DSL validates runner/client names, model references, and task assignments,
but does not launch agents yet.

## Task runtime direction

A task needs to be an executable Ruby procedure, not merely a static list of
agents. The `run` block is therefore captured when the workflow loads and will
be evaluated later by the task runtime. That preserves ordinary Ruby control
flow instead of inventing DSL-specific loop and condition syntax.

The first-pass API treats every asynchronous operation as an awaitable. Calling
`dispatch` starts the agent turn immediately; `await` suspends this task until
the operation completes while other tasks and agents continue running.

The proposed API looks like this:

```ruby
task :repair_issues do
  goal "Repair every queued issue and get an independent approval."
  agents :implementer, :reviewer

  run do
    queued_issues.each do |issue|
      approved = false

      3.times do
        attempt = dispatch(
          :implementer,
          prompt: "Repair #{issue.id}: #{issue.description}"
        )

        on_complete attempt do |completion|
          log "#{issue.id}: #{completion.status}"
        end

        change = await attempt, timeout: 900
        approved = await(
          verify(
            :reviewer,
            prompt: "Is this change correct and complete?",
            input: change
          ),
          timeout: 900
        )
        break if approved
      end

      raise "Issue #{issue.id} failed verification" unless approved
    end

    event = await any(
      keyword(:implementer, :reviewer, pattern: /READY|BLOCKED/, match: :any),
      after(300)
    )

    log "Finished waiting because #{event.source} completed"
  end
end
```

The important runtime contracts are:

- `dispatch` is eager and returns `Awaitable<Result>`. The handle represents
  exactly one agent turn and owns its eventual output and status.
- `await handle, timeout:` suspends the current task without blocking the
  scheduler. A failed operation raises its error at the `await` point. Timing
  out stops that wait but does not silently cancel the agent turn.
- `all(*handles)` resolves when every input succeeds and preserves input order.
  `any(*handles)` resolves on the first terminal input and returns its source
  along with its value or error.
- `on_complete handle` registers a once-only callback for success, failure, or
  cancellation. Its `Completion` argument has `status`, `value`, and `error`.
  Registering a callback does not consume or await the handle.
- `verify` returns `Awaitable<Boolean>`. It uses structured output where the CLI
  supports it and rejects ambiguous prose rather than guessing truthiness.
- `keyword(*agents, pattern:, match:)`, `after(seconds)`, and `at(time)` create
  awaitables for output signals and time. A keyword subscription begins when
  it is created so output cannot be missed before `await` is reached.
- Iteration, branching, retries, collections, and error handling remain normal
  Ruby (`each`, `times`, `until`, `break`, `raise`).

Before implementing this runtime, the remaining decisions are cancellation,
whether dispatches to one agent are queued or rejected while it is busy,
durable resume after process restart, and how task-local outputs become inputs
to downstream tasks.

The complete first-pass contract is in [docs/tasks.md](docs/tasks.md).

`task` still feels like the right name: it describes an executable unit of
work, while `workflow` describes the collection and `run` describes its body.

Runner notes: [cmux](docs/cmux.md) · [herdr](docs/herdr.md)

Client notes: [Claude](docs/claude.md) · [Codex](docs/codex.md) ·
[Cursor](docs/cursor.md) · [OMP](docs/omp.md) · [OpenCode](docs/opencode.md)

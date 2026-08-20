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

    result :json do |log|
      log[/<result>(.*?)<\/result>/m, 1]
    end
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

    run do
      research = dispatch(
        :researcher,
        prompt: "Find the facts needed for the decision brief."
      )

      on_complete research do |completion|
        log "research: #{completion.status}"
      end

      facts = await research, timeout: 600

      draft = dispatch(
        :writer,
        prompt: "Write a concise, decision-ready brief.",
        input: facts
      )

      brief = await draft, timeout: 600
      approved = await(
        verify(
          :researcher,
          prompt: "Are all claims supported and open questions explicit?",
          input: brief
        ),
        timeout: 300
      )

      raise "The brief failed verification" unless approved

      brief
    end
  end
end
```

Inspect a workflow with:

```sh
bundle exec overwatch inspect workflow.rb
```

`runner` describes a particular terminal environment, not merely a runner kind.
That distinction allows several cmux sockets/windows on one machine and local
or remote Herdr sessions. The first runner is the global default;
`default_runner` can select a different one explicitly. A model inherits that
default unless its block contains `runner :another_runner`.

Runner blocks support the shared `env` and `option` escape hatches in addition
to the named settings shown above. Passwords should be referenced by environment
variable name with `socket_password_env`, never embedded in the workflow. A
runner-level `cwd` overrides the workflow file's directory as the checkout root
for every agent using that runner.

`model` captures the CLI client, client-specific model identifier, thinking
level, role level, permissions, and an optional runner override. Model
definitions are reusable: the model's symbolic name is what an agent references.
`cli` must be one of `:claude`, `:codex`, `:cursor`, `:omp`, or `:opencode`. An
`agent` adds its goal, instructions, and dependencies.

An agent can also declare how its completed terminal log becomes a task value:

```ruby
result(:boolean) { |log| log.lines.last&.strip == "APPROVED" }
result(:json)    { |log| log[/<result>(.*?)<\/result>/m, 1] }
result(:string)  { |log| log[/FINAL: (.+)/, 1] }
result :none
```

Without `result`, the complete log is returned as a string. Boolean parsers
must return exactly `true`, `false`, or `nil`; JSON parsers may return JSON text
or a JSON-compatible Ruby value; string parsers return a string or `nil`.
`:none` is useful when a completed turn intentionally has no semantic value.
Runner and infrastructure failures reject the awaitable rather than being
silently converted to `nil`.

The DSL validates required configuration, runner/client capabilities,
references, dependency cycles, and task assignments. The async task runtime and
live cmux/Herdr dispatcher are implemented for the 0.1 contract.

## Task execution

A task needs to be an executable Ruby procedure, not merely a static list of
agents. The `run` block is therefore captured when the workflow loads and will
be evaluated later by the task runtime. That preserves ordinary Ruby control
flow instead of inventing DSL-specific loop and condition syntax.

The first-pass API treats every asynchronous operation as an awaitable. Calling
`dispatch` starts the agent turn immediately; `await` suspends this task until
the operation completes while other tasks and agents continue running.

The same API supports ordinary Ruby loops and retries:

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
- A successful dispatch returns an `AgentResult`. Its parsed Ruby value is
  available through `result.value`; it also retains the raw log, agent, runner,
  session/turn IDs, timing, status, and runner metadata. Passing an
  `AgentResult` as another dispatch's `input:` automatically passes its semantic
  value, encoding hashes and arrays as JSON.
- `await handle, timeout:` suspends the current task without blocking the
  scheduler. A failed operation raises its error at the `await` point. Timing
  out stops that wait but does not silently cancel the agent turn.
- `all(*handles)` resolves when every input succeeds and preserves input order.
  `any(*handles)` resolves on the first terminal input and returns its source
  along with its value or error.
- `settled(*handles)` waits for every input and returns ordered `Completion`
  objects, allowing parallel success, failure, and timeout handling without
  fail-fast behavior.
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

The current runtime queues turns for a busy agent in FIFO order and permits
different agents to work concurrently. Explicit cancellation, durable resume,
and task-to-task output wiring remain future work.

The complete first-pass contract is in [docs/tasks.md](docs/tasks.md).

`task` still feels like the right name: it describes an executable unit of
work, while `workflow` describes the collection and `run` describes its body.

Runner notes: [cmux](docs/cmux.md) · [herdr](docs/herdr.md)

Client notes: [Claude](docs/claude.md) · [Codex](docs/codex.md) ·
[Cursor](docs/cursor.md) · [OMP](docs/omp.md) · [OpenCode](docs/opencode.md)

## Releasing

Push a tag matching the version in `lib/overwatch/version.rb`:

```sh
git tag v0.1.0
git push origin v0.1.0
```

The release workflow runs the test suite, publishes the gem to RubyGems.org,
and creates a GitHub Release with the built `.gem` attached. RubyGems trusted
publishing must be configured once with owner `phurley`, repository
`ai-overwatch`, workflow `release.yml`, environment `release`, and gem name
`ai-overwatch`.

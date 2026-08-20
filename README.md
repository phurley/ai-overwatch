# ai-overwatch

A small Ruby DSL for declaring AI-agent workflows. An agent is launched through
either `cmux` (the default) or `herdr`; it then runs one of the supported AI CLI
clients: `claude`, `codex`, `cursor`, `omp`, or `opencode`.

```ruby
# workflow.rb
Overwatch.define do
  agent :researcher,
        model: :codex,
        thinking: :high,
        level: :senior,
        permissions: :read_only do
    goal "Find the key facts."
    instructions "Cite primary sources and distinguish facts from inference."
  end

  agent :writer,
        runner: :herdr,
        model: :claude,
        level: :editor,
        permissions: :workspace_write do
    goal "Turn the research into a concise brief."
    depends_on :researcher
  end

  task :decision_brief do
    goal "Deliver a brief a leader can act on."
    assign :researcher, :writer
    context "The repository and its issue tracker are the source of truth."
    success_when "Claims are cited and open questions are explicit."
  end
end
```

Inspect a workflow with:

```sh
bundle exec overwatch workflow.rb
```

`agent` captures the runner, client model, thinking level, role level,
permissions, goal, instructions, and agent dependencies. `task` is the unit of
real work: it assigns a goal to one or more declared agents and states its
context and success criteria. The DSL validates runner/client names and task
assignments, but does not launch agents yet.

`task` is deliberately a plain name for now. Good future alternatives are
`mission` (a larger outcome), `job` (a schedulable unit), and `run` (an
execution instance). I recommend retaining `task`: it is familiar and leaves
`workflow` to mean the entire declaration.

Runner notes: [cmux](docs/cmux.md) · [herdr](docs/herdr.md)

Client notes: [Claude](docs/claude.md) · [Codex](docs/codex.md) ·
[Cursor](docs/cursor.md) · [OMP](docs/omp.md) · [OpenCode](docs/opencode.md)

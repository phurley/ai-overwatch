Overwatch.define do
  runner :local_cmux do
    kind :cmux
    socket_path "/tmp/cmux.sock"
    window "window:1"
  end

  runner :cloud_herdr do
    kind :herdr
    remote "agent@example.com"
    session "overwatch"
  end

  model :deep_codex do
    cli :codex
    model "gpt-5"
    thinking :high
    level :senior
    permissions :read_only
  end

  model :editor_claude do
    runner :cloud_herdr
    cli :claude
    model "opus"
    thinking :high
    level :editor
    permissions :workspace_write
  end

  agent :researcher do
    model :deep_codex
    goal "Research the topic"
  end

  agent :writer do
    model :editor_claude
    goal "Write the answer"
    depends_on :researcher
  end

  task :briefing do
    goal "Create a cited project brief"
    agents :researcher, :writer
    success_when "The brief is ready for a decision-maker."
    run do
      # This body is retained for execution by the future task runtime.
    end
  end
end

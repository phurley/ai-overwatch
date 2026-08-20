Overwatch.define do
  agent :researcher, model: :codex, thinking: :high, level: :senior, permissions: :read_only do
    goal "Research the topic"
  end

  agent :writer, runner: :herdr, model: :claude, permissions: :workspace_write do
    goal "Write the answer"
    depends_on :researcher
  end

  task :briefing do
    goal "Create a cited project brief"
    assign :researcher, :writer
    success_when "The brief is ready for a decision-maker."
  end
end

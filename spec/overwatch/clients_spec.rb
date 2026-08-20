# frozen_string_literal: true

require "spec_helper"

RSpec.describe Overwatch::Clients do
  def model(cli:, model: "example", thinking: :high, permissions: :read_only)
    Overwatch::Model.new(
      name: :profile, cli: cli, model: model, thinking: thinking,
      permissions: permissions
    )
  end

  it "builds Claude arguments" do
    expect(described_class.command(model(cli: :claude, model: "opus"))).to eq(
      ["claude", "--model", "opus", "--effort", "high", "--permission-mode", "plan"]
    )
  end

  it "builds Codex arguments" do
    expect(described_class.command(model(cli: :codex, model: "gpt-5", permissions: :workspace_write))).to eq(
      ["codex", "--model", "gpt-5", "-c", 'model_reasoning_effort="high"',
       "--sandbox", "workspace-write"]
    )
  end

  it "builds Cursor arguments" do
    expect(described_class.command(model(cli: :cursor, model: "sonnet-4-thinking"))).to eq(
      ["cursor", "agent", "--model", "sonnet-4-thinking", "--sandbox", "enabled", "--mode", "ask"]
    )
  end

  it "builds OMP arguments" do
    expect(described_class.command(model(cli: :omp, model: "openai/gpt-5", thinking: :xhigh,
                                       permissions: :workspace_write))).to eq(
      ["omp", "--model", "openai/gpt-5", "--thinking", "xhigh", "--approval-mode", "write"]
    )
  end

  it "builds OpenCode arguments" do
    expect(described_class.command(model(cli: :opencode, model: "anthropic/opus"))).to eq(
      ["opencode", "--model", "anthropic/opus", "--variant", "high"]
    )
  end

  it "rejects a permissions value that cannot be mapped safely" do
    expect do
      described_class.command(model(cli: :codex, permissions: :unrestricted))
    end.to raise_error(ArgumentError, /permissions.*unrestricted/i)
  end

  it "builds a prompt from agent identity, goal, instructions, and task input" do
    agent = Overwatch::Agent.new(
      name: :researcher, model: :profile, goal: "Find the cause",
      instructions: ["Cite evidence", "State uncertainty"], dependencies: []
    )

    expect(described_class.prompt(agent, prompt: "Investigate issue 42", input: "logs")).to eq(<<~PROMPT.chomp)
      Agent: researcher
      Goal: Find the cause
      Instructions:
      - Cite evidence
      - State uncertainty

      Task:
      Investigate issue 42

      Input:
      logs
    PROMPT
  end

  it "uses an AgentResult's semantic value when chaining one turn into another" do
    agent = Overwatch::Agent.new(
      name: :writer, model: :profile, goal: "Write the answer",
      instructions: [], dependencies: []
    )
    result = Overwatch::AgentResult.new(
      value: { "facts" => ["one", "two"] }, raw_log: "private chain of thought",
      status: :succeeded, agent: :researcher, runner: :desktop,
      session_id: "w1", turn_id: "t1", started_at: Time.now,
      finished_at: Time.now, metadata: {}
    )

    prompt = described_class.prompt(agent, prompt: "Draft from the research", input: result)

    expect(prompt).to include("Input:\n{\"facts\":[\"one\",\"two\"]}")
    expect(prompt).not_to include("#<Overwatch::AgentResult", "private chain of thought")
  end
end

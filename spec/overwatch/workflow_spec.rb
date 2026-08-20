# frozen_string_literal: true

require "spec_helper"

RSpec.describe Overwatch::Workflow do
  it "builds agents and their dependencies from the DSL" do
    workflow = Overwatch.define do
      agent :researcher, model: :codex, thinking: :high, level: :senior, permissions: :read_only do
        goal "Find useful facts"
        instructions "Cite primary sources."
      end

      agent :writer, runner: :herdr, model: :claude, permissions: :workspace_write do
        goal "Write the brief"
        depends_on :researcher
      end
    end

    expect(workflow.agents.map(&:name)).to eq(%i[researcher writer])
    expect(workflow.agents.last).to have_attributes(
      runner: :herdr, model: :claude, permissions: :workspace_write,
      goal: "Write the brief", dependencies: [:researcher]
    )
  end

  it "defines tasks that assign declared agents" do
    workflow = Overwatch.define do
      agent :researcher, model: :opencode

      task :briefing do
        goal "Produce a decision-ready brief"
        assign :researcher
        context "Use the project repository as the source of truth."
        success_when "The brief names assumptions and open questions."
      end
    end

    expect(workflow.tasks.first).to have_attributes(
      name: :briefing, agents: [:researcher], goal: "Produce a decision-ready brief"
    )
  end

  it "rejects unavailable runners and models" do
    expect do
      Overwatch.define { agent :worker, runner: :tmux, model: :unknown }
    end.to raise_error(ArgumentError, /Unknown runner :tmux/)
  end
end

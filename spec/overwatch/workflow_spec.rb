# frozen_string_literal: true

require "spec_helper"

RSpec.describe Overwatch::Workflow do
  it "builds named models and agents from block entries" do
    workflow = Overwatch.define do
      runner :local_cmux do
        kind :cmux
        cwd "/workspaces/game"
        socket_path "/tmp/cmux.sock"
        socket_password_env "CMUX_PASSWORD"
        window "window:1"
      end

      runner :cloud_herdr do
        kind :herdr
        remote "agent@example.com"
        session "overwatch"
        config_path "/etc/herdr/config.toml"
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
        goal "Find useful facts"
        instructions "Cite primary sources."
      end

      agent :writer do
        model :editor_claude
        goal "Write the brief"
        depends_on :researcher
      end
    end

    expect(workflow.default_runner_name).to eq(:local_cmux)
    expect(workflow.runners.last).to have_attributes(
      name: :cloud_herdr, kind: :herdr, remote: "agent@example.com",
      session: "overwatch"
    )
    expect(workflow.runners.first.cwd).to eq("/workspaces/game")
    expect(workflow.runner_for(:deep_codex).name).to eq(:local_cmux)
    expect(workflow.runner_for(:editor_claude).name).to eq(:cloud_herdr)
    expect(workflow.models.first).to have_attributes(
      name: :deep_codex, runner: nil, cli: :codex, model: "gpt-5",
      thinking: :high, level: :senior, permissions: :read_only
    )
    expect(workflow.agents.map(&:name)).to eq(%i[researcher writer])
    expect(workflow.agents.last).to have_attributes(
      model: :editor_claude, goal: "Write the brief", dependencies: [:researcher]
    )
  end

  it "defines tasks that assign declared agents" do
    workflow = Overwatch.define do
      runner :local do
        kind :cmux
      end

      model :open_code do
        cli :opencode
        model "anthropic/opus"
        thinking :high
        level :senior
        permissions :read_only
      end

      agent :researcher do
        model :open_code
        goal "Research the brief"
      end

      task :briefing do
        goal "Produce a decision-ready brief"
        agents :researcher
        context "Use the project repository as the source of truth."
        success_when "The brief names assumptions and open questions."
        run { dispatch :researcher, prompt: "Prepare the brief" }
      end
    end

    expect(workflow.tasks.first).to have_attributes(
      name: :briefing, agents: [:researcher], goal: "Produce a decision-ready brief"
    )
    expect(workflow.tasks.first.body).to be_a(Proc)
  end

  it "rejects unavailable runners and clients" do
    expect do
      Overwatch.define do
        runner :worker do
          kind :tmux
        end
      end
    end.to raise_error(ArgumentError, /Unknown runner kind :tmux/)
  end

  it "rejects agents that reference undefined models" do
    expect do
      Overwatch.define do
        runner :local do
          kind :cmux
        end

        agent :worker do
          model :missing
        end
      end
    end.to raise_error(ArgumentError, /undefined models: missing/)
  end

  it "allows an explicit global default runner" do
    workflow = Overwatch.define do
      runner :desktop do
        kind :cmux
      end

      runner :cloud do
        kind :herdr
      end

      default_runner :cloud

      model :worker do
        cli :cursor
        model "sonnet-4-thinking"
        thinking :high
        level :senior
        permissions :read_only
      end
    end

    expect(workflow.runner_for(:worker).name).to eq(:cloud)
  end
end

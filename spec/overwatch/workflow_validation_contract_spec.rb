# frozen_string_literal: true

require "spec_helper"

RSpec.describe "0.1 workflow validation contract" do
  def define_workflow(&block)
    Overwatch.define(&block)
  end

  it "requires every runner to declare a kind" do
    expect { define_workflow { runner(:local) {} } }
      .to raise_error(ArgumentError, /runner local.*kind.*required/i)
  end

  it "requires model, thinking, level, and permissions in addition to cli" do
    required = %i[model thinking level permissions]

    required.each do |missing|
      expect do
        define_workflow do
          runner(:local) { kind :cmux }
          model :profile do
            cli :codex
            model "gpt-5" unless missing == :model
            thinking :high unless missing == :thinking
            level :senior unless missing == :level
            permissions :read_only unless missing == :permissions
          end
        end
      end.to raise_error(ArgumentError, /model profile.*#{missing}.*required/i)
    end
  end

  it "allows a model to omit runner because the workflow default is global" do
    expect do
      define_workflow do
        runner(:local) { kind :cmux }
        model :profile do
          cli :codex
          model "gpt-5"
          thinking :high
          level :senior
          permissions :read_only
        end
      end
    end.not_to raise_error
  end

  it "rejects permission and thinking values that the selected client cannot safely map" do
    expect do
      define_workflow do
        runner(:local) { kind :cmux }
        model :profile do
          cli :opencode
          model "anthropic/opus"
          thinking :extreme
          level :senior
          permissions :workspace_write
        end
      end
    end.to raise_error(ArgumentError, /profile.*opencode.*thinking|permissions/i)
  end

  it "accepts the extended thinking levels documented by individual clients" do
    { claude: :max, codex: :minimal, cursor: :max, omp: :auto, opencode: :max }.each do |cli, thinking|
      expect do
        define_workflow do
          runner(:local) { kind :cmux }
          model :profile do
            self.cli cli
            model "example"
            self.thinking thinking
            level :senior
            permissions :read_only
          end
        end
      end.not_to raise_error
    end
  end

  it "requires each agent to declare a model and goal" do
    %i[model goal].each do |missing|
      expect do
        define_workflow do
          runner(:local) { kind :cmux }
          model :profile do
            cli :codex
            model "gpt-5"
            thinking :high
            level :senior
            permissions :read_only
          end
          agent :worker do
            model :profile unless missing == :model
            goal "Work" unless missing == :goal
          end
        end
      end.to raise_error(ArgumentError, /agent worker.*#{missing}.*required/i)
    end
  end

  it "detects direct and transitive dependency cycles and prints the cycle" do
    expect do
      define_workflow do
        runner(:local) { kind :cmux }
        model :profile do
          cli :codex
          model "gpt-5"
          thinking :high
          level :senior
          permissions :read_only
        end
        agent(:one) { model :profile; goal "one"; depends_on :two }
        agent(:two) { model :profile; goal "two"; depends_on :three }
        agent(:three) { model :profile; goal "three"; depends_on :one }
      end
    end.to raise_error(ArgumentError, /dependency cycle.*one.*two.*three.*one/i)
  end

  it "requires a task goal, at least one assigned agent, and a run block" do
    %i[goal agents run].each do |missing|
      expect do
        define_workflow do
          runner(:local) { kind :cmux }
          model :profile do
            cli :codex
            model "gpt-5"
            thinking :high
            level :senior
            permissions :read_only
          end
          agent(:worker) { model :profile; goal "Work" }
          task :delivery do
            goal "Deliver" unless missing == :goal
            agents :worker unless missing == :agents
            run { true } unless missing == :run
          end
        end
      end.to raise_error(ArgumentError, /task delivery.*#{missing}.*required/i)
    end
  end

  it "rejects malformed runner options with the runner name in the error" do
    expect do
      define_workflow do
        runner :local do
          kind :cmux
          option :poll_interval, -1
        end
      end
    end.to raise_error(ArgumentError, /runner local.*poll_interval.*non-negative/i)
  end

  it "preserves runner options as an explicit adapter escape hatch" do
    config = define_workflow do
      runner :local do
        kind :cmux
        option :completion_detector, :agent_hooks
        option :client, { experimental_flag: true }
      end
    end

    expect(config.runners.fetch(0).options).to eq(
      completion_detector: :agent_hooks,
      client: { experimental_flag: true }
    )
  end
end

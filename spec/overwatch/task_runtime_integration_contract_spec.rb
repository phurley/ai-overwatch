# frozen_string_literal: true

require "spec_helper"

RSpec.describe "task runtime integration contract" do
  class RuntimeContractDispatcher
    attr_reader :dispatches, :shutdowns

    def initialize
      @dispatches = []
      @shutdowns = 0
    end

    def dispatch(**payload)
      Overwatch::Awaitable.new.tap do |operation|
        @dispatches << payload.merge(operation: operation)
      end
    end

    def keyword(**_payload)
      Overwatch::Awaitable.new
    end

    def shutdown
      @shutdowns += 1
      true
    end
  end

  def workflow(&body)
    Overwatch.define do
      runner(:local) { kind :cmux }
      model :standard do
        cli :codex
        model "gpt-5"
        thinking :high
        level :senior
        permissions :read_only
      end
      agent :worker do
        model :standard
        goal "Do the work"
        instructions "Be precise"
        result :json do |log|
          log[/RESULT=(.+)/, 1]
        end
      end
      task :delivery do
        goal "Deliver the feature"
        agents :worker
        instructions "Do not change unrelated code"
        context "Repository state is authoritative"
        success_when "All tests pass"
        run(&body)
      end
    end
  end

  it "passes task identity and metadata through every dispatch" do
    dispatcher = RuntimeContractDispatcher.new
    config = workflow { await dispatch(:worker, prompt: "Implement") }
    execution = Overwatch::TaskRuntime.new(config, dispatcher: dispatcher).run_async(:delivery)

    expect(dispatcher.dispatches.fetch(0)).to include(
      agent: :worker,
      goal: "Do the work",
      instructions: ["Be precise"],
      task: :delivery,
      task_goal: "Deliver the feature",
      task_instructions: ["Do not change unrelated code"],
      context: ["Repository state is authoritative"],
      success_criteria: ["All tests pass"],
      prompt: "Implement"
    )
    dispatcher.dispatches.fetch(0).fetch(:operation).resolve(nil)
    expect(execution.await(timeout: 1)).to be_nil
  end

  it "exposes a parsed JSON value as a Ruby object on AgentResult inside task code" do
    dispatcher = RuntimeContractDispatcher.new
    observed = nil
    config = workflow do
      result = await dispatch(:worker, prompt: "Inspect")
      observed = result.value
    end
    execution = Overwatch::TaskRuntime.new(config, dispatcher: dispatcher).run_async(:delivery)
    operation = dispatcher.dispatches.fetch(0).fetch(:operation)
    operation.resolve(
      Overwatch::AgentResult.new(
        value: { "files" => ["lib/a.rb"] }, raw_log: "RESULT={...}", status: :succeeded,
        agent: :worker, runner: :local, session_id: "w1", turn_id: "t1",
        started_at: Time.now, finished_at: Time.now, metadata: {}
      )
    )

    execution.await(timeout: 1)
    expect(observed).to eq("files" => ["lib/a.rb"])
  end

  it "keeps verify as an explicit boolean override independent of the agent's configured JSON parser" do
    dispatcher = RuntimeContractDispatcher.new
    config = workflow { await verify(:worker, prompt: "Is it correct?") }
    execution = Overwatch::TaskRuntime.new(config, dispatcher: dispatcher).run_async(:delivery)

    request = dispatcher.dispatches.fetch(0)
    expect(request).to include(response: :boolean)
    request.fetch(:operation).resolve("true")
    expect(execution.await(timeout: 1)).to be(true)
  end

  it "shuts down the dispatcher and task execution threads when the runtime is closed" do
    dispatcher = RuntimeContractDispatcher.new
    config = workflow { await dispatch(:worker, prompt: "Wait forever") }
    runtime = Overwatch::TaskRuntime.new(config, dispatcher: dispatcher)
    execution = runtime.run_async(:delivery)

    expect(runtime.shutdown("interrupt")).to be(true)
    expect(dispatcher.shutdowns).to eq(1)
    expect { execution.await(timeout: 1) }
      .to raise_error(Overwatch::CancelledError, /interrupt/)
  end

  it "rejects new task executions after shutdown" do
    runtime = Overwatch::TaskRuntime.new(workflow { true }, dispatcher: RuntimeContractDispatcher.new)
    runtime.shutdown

    expect { runtime.run_async(:delivery) }.to raise_error(Overwatch::ShutdownError)
  end

  it "does not treat an await timeout as cancellation of the underlying runner turn" do
    dispatcher = RuntimeContractDispatcher.new
    operation = nil
    config = workflow do
      operation = dispatch(:worker, prompt: "Slow")
      await operation, timeout: 0
    end
    execution = Overwatch::TaskRuntime.new(config, dispatcher: dispatcher).run_async(:delivery)

    expect { execution.await(timeout: 1) }.to raise_error(Overwatch::TimeoutError)
    expect(operation).to be_pending
    expect(dispatcher.shutdowns).to eq(0)
  end

  it "does not dispatch work reached by a task thread after runtime shutdown" do
    dispatcher = RuntimeContractDispatcher.new
    config = workflow do
      await after(0.02)
      await dispatch(:worker, prompt: "must not start")
    end
    runtime = Overwatch::TaskRuntime.new(config, dispatcher: dispatcher)
    execution = runtime.run_async(:delivery)

    runtime.shutdown("stop")
    expect { execution.await(timeout: 1) }.to raise_error(Overwatch::CancelledError, /stop/)
    sleep 0.04
    expect(dispatcher.dispatches).to be_empty
  end

  it "cancels local executions even if an injected dispatcher's shutdown raises" do
    dispatcher = RuntimeContractDispatcher.new
    allow(dispatcher).to receive(:shutdown).and_raise("external shutdown failed")
    config = workflow { await dispatch(:worker, prompt: "wait") }
    runtime = Overwatch::TaskRuntime.new(config, dispatcher: dispatcher)
    execution = runtime.run_async(:delivery)

    expect { runtime.shutdown("stop") }.not_to raise_error
    expect { execution.await(timeout: 1) }.to raise_error(Overwatch::CancelledError, /stop/)
  end

  it "cancels every turn still queued behind a running turn during shutdown" do
    dispatcher = RuntimeContractDispatcher.new
    first = nil
    queued = nil
    config = workflow do
      first = dispatch(:worker, prompt: "running")
      queued = dispatch(:worker, prompt: "queued")
      await all(first, queued)
    end
    runtime = Overwatch::TaskRuntime.new(config, dispatcher: dispatcher)
    execution = runtime.run_async(:delivery)

    expect(dispatcher.dispatches.length).to eq(1)
    expect { runtime.shutdown("stop") }.not_to raise_error
    expect { queued.await(timeout: 1) }.to raise_error(Overwatch::CancelledError, /stop/)
    expect { execution.await(timeout: 1) }.to raise_error(Overwatch::CancelledError, /stop/)
  end
end

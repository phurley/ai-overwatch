# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe Overwatch::TaskRuntime do
  class RecordingDispatcher
    attr_reader :dispatches, :keyword_requests

    def initialize
      @dispatches = []
      @keyword_requests = []
    end

    def dispatch(**request)
      Overwatch::Awaitable.new.tap do |operation|
        @dispatches << request.merge(operation: operation)
      end
    end

    def keyword(**request)
      Overwatch::Awaitable.new.tap do |operation|
        @keyword_requests << request.merge(operation: operation)
      end
    end
  end

  def workflow_with_task(&body)
    Overwatch.define do
      runner :local do
        kind :cmux
      end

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
        instructions "Be concise"
      end

      agent :reviewer do
        model :standard
        goal "Review the work"
      end

      task :example do
        goal "Complete the example"
        agents :worker, :reviewer
        run(&body)
      end
    end
  end

  def eventually(timeout: 1)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      raise "condition was not met within #{timeout} second" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.001
    end
  end

  it "runs a task body in an execution context and returns its value" do
    dispatcher = RecordingDispatcher.new
    workflow = workflow_with_task do
      turn = dispatch :worker, prompt: "hello"
      on_complete(turn) { |completion| log completion.status }
      await turn
    end
    output = StringIO.new
    execution = described_class.new(workflow, dispatcher: dispatcher, output: output).run_async(:example)

    expect(dispatcher.dispatches.first).to include(
      agent: :worker, prompt: "hello", goal: "Do the work", instructions: ["Be concise"]
    )
    dispatcher.dispatches.first.fetch(:operation).resolve("done")

    expect(execution.await).to eq("done")
    eventually { output.string.include?("succeeded") }
    expect(output.string).to include("succeeded")
  end

  it "rejects dispatch to an agent not assigned to the task" do
    workflow = workflow_with_task { dispatch :outsider, prompt: "hello" }
    execution = described_class.new(workflow, dispatcher: RecordingDispatcher.new).run_async(:example)

    expect { execution.await }.to raise_error(ArgumentError, /not assigned.*outsider/i)
  end

  it "queues turns for the same agent in FIFO order" do
    dispatcher = RecordingDispatcher.new
    workflow = workflow_with_task do
      first = dispatch :worker, prompt: "first"
      second = dispatch :worker, prompt: "second"
      await all(first, second)
    end
    execution = described_class.new(workflow, dispatcher: dispatcher).run_async(:example)

    expect(dispatcher.dispatches.map { |request| request[:prompt] }).to eq(["first"])
    dispatcher.dispatches.first.fetch(:operation).resolve(1)

    eventually { dispatcher.dispatches.length == 2 }
    expect(dispatcher.dispatches.map { |request| request[:prompt] }).to eq(%w[first second])
    dispatcher.dispatches.last.fetch(:operation).resolve(2)
    expect(execution.await).to eq([1, 2])
  end

  it "allows different agents to run concurrently" do
    dispatcher = RecordingDispatcher.new
    workflow = workflow_with_task do
      await all(
        dispatch(:worker, prompt: "build"),
        dispatch(:reviewer, prompt: "review")
      )
    end
    execution = described_class.new(workflow, dispatcher: dispatcher).run_async(:example)

    expect(dispatcher.dispatches.map { |request| request[:agent] }).to contain_exactly(:worker, :reviewer)
    dispatcher.dispatches.each { |request| request.fetch(:operation).resolve(request[:agent]) }
    expect(execution.await).to eq(%i[worker reviewer])
  end

  it "turns exact boolean verification results into Ruby booleans" do
    dispatcher = RecordingDispatcher.new
    workflow = workflow_with_task do
      [
        await(verify(:reviewer, prompt: "one")),
        await(verify(:reviewer, prompt: "two"))
      ]
    end
    execution = described_class.new(workflow, dispatcher: dispatcher).run_async(:example)

    first = dispatcher.dispatches.first
    expect(first).to include(agent: :reviewer, response: :boolean)
    first.fetch(:operation).resolve("true")

    eventually { dispatcher.dispatches.length == 2 }
    second = dispatcher.dispatches.last
    second.fetch(:operation).resolve(false)
    expect(execution.await).to eq([true, false])
  end

  it "rejects ambiguous boolean verification prose" do
    dispatcher = RecordingDispatcher.new
    workflow = workflow_with_task { await verify(:reviewer, prompt: "correct?") }
    execution = described_class.new(workflow, dispatcher: dispatcher).run_async(:example)

    dispatcher.dispatches.first.fetch(:operation).resolve("Yes, this looks true to me.")

    expect { execution.await }.to raise_error(Overwatch::VerificationError, /boolean/i)
  end

  it "creates keyword subscriptions immediately and awaits any agent" do
    dispatcher = RecordingDispatcher.new
    workflow = workflow_with_task do
      signal = keyword :worker, :reviewer, pattern: /READY/, match: :any
      await signal
    end
    execution = described_class.new(workflow, dispatcher: dispatcher).run_async(:example)

    request = dispatcher.keyword_requests.first
    expect(request).to include(agents: %i[worker reviewer], pattern: /READY/, match: :any)
    request.fetch(:operation).resolve(agent: :reviewer, text: "READY")
    expect(execution.await).to eq(agent: :reviewer, text: "READY")
  end

  it "exposes all, any, after, and at inside task bodies" do
    workflow = workflow_with_task do
      race = await any(after(0.01), at(Time.now + 10))
      race.status
    end

    expect(described_class.new(workflow, dispatcher: RecordingDispatcher.new).run(:example)).to eq(:succeeded)
  end

  it "reports an unknown task without starting an execution thread" do
    workflow = workflow_with_task { true }

    expect do
      described_class.new(workflow, dispatcher: RecordingDispatcher.new).run_async(:missing)
    end.to raise_error(ArgumentError, /Unknown task.*missing/)
  end
end

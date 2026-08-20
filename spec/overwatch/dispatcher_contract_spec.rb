# frozen_string_literal: true

require "spec_helper"

RSpec.describe "production dispatcher contract" do
  class ContractRunner
    attr_reader :launches, :prompts, :waits, :subscriptions, :stops, :poll_count,
                :max_concurrent_waits

    def initialize(wait_delay: 0)
      @launches = []
      @prompts = []
      @waits = []
      @subscriptions = []
      @stops = []
      @results = Queue.new
      @keyword_events = Queue.new
      @poll_count = 0
      @wait_delay = wait_delay
      @wait_lock = Mutex.new
      @active_waits = 0
      @max_concurrent_waits = 0
    end

    def enqueue(result)
      @results << result
    end

    def emit_keyword(event)
      @keyword_events << event
    end

    def launch(**attributes)
      @launches << attributes
      Overwatch::Runners::Session.new(
        workspace: "workspace:#{@launches.length}", agent_name: attributes.fetch(:agent_name),
        pane_id: "pane:#{@launches.length}"
      )
    end

    def prompt(session, text, timeout: nil)
      turn = Overwatch::Runners::Turn.new(id: "turn:#{@prompts.length + 1}", session: session)
      @prompts << { session: session, text: text, timeout: timeout, turn: turn }
      turn
    end

    def wait(turn, timeout: nil)
      @waits << { turn: turn, timeout: timeout }
      @wait_lock.synchronize do
        @active_waits += 1
        @max_concurrent_waits = [@max_concurrent_waits, @active_waits].max
      end
      sleep @wait_delay if @wait_delay.positive?
      value = @results.pop
      raise value if value.is_a?(Exception)

      value
    ensure
      @wait_lock.synchronize { @active_waits -= 1 }
    end

    def subscribe(session, pattern:, &listener)
      runner = self
      subscription = Struct.new(:session, :pattern, :listener, :cancelled, :poller, keyword_init: true) do
        def poll = poller.call
        def cancel = self.cancelled = true
      end.new(
        session: session, pattern: pattern, listener: listener, cancelled: false,
        poller: lambda do
          runner.instance_variable_set(:@poll_count, runner.poll_count + 1)
          event = runner.instance_variable_get(:@keyword_events).pop(true)
          listener.call(event) if pattern.match?(event.fetch(:text))
        rescue ThreadError
          nil
        end
      )
      @subscriptions << subscription
      subscription
    end

    def stop(session)
      @stops << session
    end
  end

  def workflow(result_type: :string, parser: nil)
    Overwatch.define do
      runner :desktop do
        kind :cmux
        option :turn_timeout, 123
      end

      model :deep do
        cli :codex
        model "gpt-5"
        thinking :high
        level :senior
        permissions :read_only
      end

      agent :worker do
        model :deep
        goal "Implement the requested change"
        instructions "Keep changes focused"
        result(result_type, &parser)
      end

      agent :reviewer do
        model :deep
        goal "Review independently"
        result :boolean do |log|
          log.lines.last&.strip == "APPROVED"
        end
      end

      task :delivery do
        goal "Deliver a verified implementation"
        agents :worker, :reviewer
        instructions "Use the repository as the source of truth"
        context "Issue 42 is in scope"
        success_when "The reviewer emits APPROVED"
        run { nil }
      end
    end
  end

  def runner_output(log:, status: :succeeded, metadata: {})
    Overwatch::Runners::Output.new(
      status: status, log: log, started_at: Time.utc(2026, 8, 20, 12),
      finished_at: Time.utc(2026, 8, 20, 12, 0, 1), metadata: metadata
    )
  end

  def eventually(timeout: 1)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      raise "condition was not met" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.001
    end
  end

  def build_dispatcher(workflow:, runner:)
    Overwatch::Dispatcher.new(
      workflow,
      runner_factory: ->(_config) { runner },
      cwd: "/repo"
    )
  end

  it "resolves agent to model and runner, builds the client command, and launches lazily" do
    config = workflow
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "done"))
    dispatcher = build_dispatcher(workflow: config, runner: runner)

    expect(runner.launches).to be_empty
    operation = dispatcher.dispatch(agent: :worker, prompt: "Fix it", input: "trace")
    result = operation.await(timeout: 1)

    expect(runner.launches).to contain_exactly(
      agent_name: :worker,
      cli: :codex,
      command: ["codex", "--model", "gpt-5", "-c", 'model_reasoning_effort="high"',
                "--sandbox", "read-only"],
      cwd: "/repo"
    )
    expect(result).to be_a(Overwatch::AgentResult)
  end

  it "uses a runner cwd override and a per-dispatch timeout for prompt and wait" do
    config = workflow
    config.runners.fetch(0).cwd = "/target-checkouts"
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "done"))
    dispatcher = build_dispatcher(workflow: config, runner: runner)

    dispatcher.dispatch(agent: :worker, prompt: "Fix it", timeout: 900).await(timeout: 1)

    expect(runner.launches.fetch(0)).to include(cwd: "/target-checkouts")
    expect(runner.prompts.fetch(0)).to include(timeout: 900)
    expect(runner.waits.fetch(0)).to include(timeout: 900)
  end

  it "rejects invalid dispatch timeouts before starting a runner thread" do
    dispatcher = build_dispatcher(workflow: workflow, runner: ContractRunner.new)

    [-1, "later"].each do |timeout|
      expect { dispatcher.dispatch(agent: :worker, prompt: "Fix it", timeout: timeout) }
        .to raise_error(ArgumentError, /timeout.*non-negative/i)
    end
  end

  it "reuses one session for later turns from the same agent" do
    runner = ContractRunner.new
    2.times { runner.enqueue(runner_output(log: "done")) }
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)

    dispatcher.dispatch(agent: :worker, prompt: "one").await(timeout: 1)
    dispatcher.dispatch(agent: :worker, prompt: "two").await(timeout: 1)

    expect(runner.launches.length).to eq(1)
    expect(runner.prompts.length).to eq(2)
    expect(runner.prompts.map { |entry| entry[:session] }.uniq.length).to eq(1)
  end

  it "serializes direct concurrent turns that target the same persistent agent session" do
    runner = ContractRunner.new(wait_delay: 0.02)
    2.times { runner.enqueue(runner_output(log: "done")) }
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)

    first = dispatcher.dispatch(agent: :worker, prompt: "one")
    second = dispatcher.dispatch(agent: :worker, prompt: "two")
    first.await(timeout: 1)
    second.await(timeout: 1)

    expect(runner.max_concurrent_waits).to eq(1)
    expect(runner.prompts.map { |entry| entry[:text] }).to all(include("Agent: worker"))
  end

  it "keeps sessions separate for different agents" do
    runner = ContractRunner.new
    2.times { runner.enqueue(runner_output(log: "done")) }
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)

    worker = dispatcher.dispatch(agent: :worker, prompt: "build")
    reviewer = dispatcher.dispatch(agent: :reviewer, prompt: "review")
    worker.await(timeout: 1)
    reviewer.await(timeout: 1)

    expect(runner.launches.map { |entry| entry[:agent_name] }).to contain_exactly(:worker, :reviewer)
  end

  it "includes model level, agent dependencies, and all task metadata in the prompt" do
    config = workflow
    config.agents.find { |agent| agent.name == :worker }.dependencies << :reviewer
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "done"))
    dispatcher = build_dispatcher(workflow: config, runner: runner)

    dispatcher.dispatch(
      agent: :worker, task: :delivery, task_goal: "Deliver a verified implementation",
      task_instructions: ["Use the repository as the source of truth"],
      context: ["Issue 42 is in scope"], success_criteria: ["The reviewer emits APPROVED"],
      prompt: "Fix it", input: "trace", metadata: { issue: 42 }
    ).await(timeout: 1)

    prompt = runner.prompts.fetch(0).fetch(:text)
    expect(prompt).to include(
      "Agent: worker", "Level: senior", "Dependencies: reviewer",
      "Goal: Implement the requested change", "Task: delivery",
      "Task goal: Deliver a verified implementation",
      "Use the repository as the source of truth", "Issue 42 is in scope",
      "The reviewer emits APPROVED", "Fix it", "trace"
    )
  end

  it "parses the complete runner log and returns an AgentResult with runner metadata" do
    parser = ->(log) { log[/RESULT=(.+)/, 1] }
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "thinking\nRESULT=finished\n", metadata: { "tokens" => 99 }))
    dispatcher = build_dispatcher(workflow: workflow(result_type: :string, parser: parser), runner: runner)

    result = dispatcher.dispatch(agent: :worker, prompt: "work").await(timeout: 1)

    expect(result).to have_attributes(
      value: "finished", raw_log: "thinking\nRESULT=finished\n", status: :succeeded,
      agent: :worker, runner: :desktop, metadata: include("tokens" => 99)
    )
    expect(result.session_id).not_to be_nil
    expect(result.turn_id).not_to be_nil
  end

  it "rejects the operation with a typed runner error when a turn fails" do
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "fatal output", status: :failed, metadata: { "exit_status" => 17 }))
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)

    expect { dispatcher.dispatch(agent: :worker, prompt: "work").await(timeout: 1) }
      .to raise_error(Overwatch::RunnerError, /worker.*desktop.*17/i) { |error|
        expect(error.log).to eq("fatal output")
      }
  end

  it "rejects blocked turns rather than treating them as successful completion" do
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "approval required", status: :blocked))
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)

    expect { dispatcher.dispatch(agent: :worker, prompt: "work").await(timeout: 1) }
      .to raise_error(Overwatch::RunnerBlockedError, /approval required/i)
  end

  it "converts parser failures into failed awaitables without losing the session for a later turn" do
    parser = ->(_log) { raise "missing marker" }
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "first"))
    runner.enqueue(runner_output(log: "second"))
    dispatcher = build_dispatcher(workflow: workflow(result_type: :string, parser: parser), runner: runner)

    expect { dispatcher.dispatch(agent: :worker, prompt: "one").await(timeout: 1) }
      .to raise_error(Overwatch::ResultParseError, /missing marker/)
    expect { dispatcher.dispatch(agent: :worker, prompt: "two").await(timeout: 1) }
      .to raise_error(Overwatch::ResultParseError, /missing marker/)
    expect(runner.launches.length).to eq(1)
  end

  it "stops and discards a timed-out session before launching the agent's next turn" do
    runner = ContractRunner.new
    runner.enqueue(Overwatch::TimeoutError.new("turn timed out"))
    runner.enqueue(runner_output(log: "recovered"))
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)

    expect { dispatcher.dispatch(agent: :worker, prompt: "one").await(timeout: 1) }
      .to raise_error(Overwatch::TimeoutError, /timed out/)
    result = dispatcher.dispatch(agent: :worker, prompt: "two").await(timeout: 1)

    expect(result.value).to eq("recovered")
    expect(runner.launches.length).to eq(2)
    expect(runner.stops.length).to eq(1)
  end

  it "returns an awaitable immediately while launch and wait happen asynchronously" do
    runner = ContractRunner.new
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)

    operation = dispatcher.dispatch(agent: :worker, prompt: "slow work")

    expect(operation).to be_a(Overwatch::Awaitable)
    expect(operation).to be_pending
    runner.enqueue(runner_output(log: "done"))
    expect(operation.await(timeout: 1)).to be_a(Overwatch::AgentResult)
  end

  it "subscribes to already-launched agent logs and resolves any on the first match" do
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "done"))
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)
    dispatcher.dispatch(agent: :worker, prompt: "work").await(timeout: 1)

    operation = dispatcher.keyword(agents: [:worker], pattern: /READY/, match: :any)
    subscription = runner.subscriptions.fetch(0)
    subscription.listener.call(text: "READY now", turn_id: "turn:1", timestamp: Time.now)

    expect(operation.await(timeout: 1)).to include(agent: :worker, text: "READY now", turn_id: "turn:1")
  end

  it "actively polls pull-based runner subscriptions until a keyword matches" do
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "done"))
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)
    dispatcher.dispatch(agent: :worker, prompt: "work").await(timeout: 1)

    operation = dispatcher.keyword(agents: [:worker], pattern: /READY/, match: :any)
    runner.emit_keyword(text: "not yet", turn_id: "turn:1", timestamp: Time.now)
    runner.emit_keyword(text: "READY now", turn_id: "turn:1", timestamp: Time.now)

    expect(operation.await(timeout: 1)).to include(agent: :worker, text: "READY now")
    expect(runner.poll_count).to be >= 2
    expect(runner.subscriptions.fetch(0).cancelled).to be(true)
  end

  it "requires every named agent to match for an all keyword subscription" do
    runner = ContractRunner.new
    2.times { runner.enqueue(runner_output(log: "done")) }
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)
    dispatcher.dispatch(agent: :worker, prompt: "work").await(timeout: 1)
    dispatcher.dispatch(agent: :reviewer, prompt: "review").await(timeout: 1)

    operation = dispatcher.keyword(agents: %i[worker reviewer], pattern: /READY/, match: :all)
    worker_subscription, reviewer_subscription = runner.subscriptions
    worker_subscription.listener.call(text: "READY", turn_id: "turn:1", timestamp: Time.now)
    expect(operation).to be_pending
    reviewer_subscription.listener.call(text: "READY", turn_id: "turn:2", timestamp: Time.now)

    expect(operation.await(timeout: 1).map { |event| event[:agent] }).to contain_exactly(:worker, :reviewer)
  end

  it "fails a keyword request when an agent has not been launched and has no log stream" do
    dispatcher = build_dispatcher(workflow: workflow, runner: ContractRunner.new)

    expect { dispatcher.keyword(agents: [:worker], pattern: /READY/, match: :any).await(timeout: 1) }
      .to raise_error(Overwatch::RunnerError, /worker.*not.*started/i)
  end

  it "stops every live session exactly once during shutdown and rejects new work" do
    runner = ContractRunner.new
    runner.enqueue(runner_output(log: "done"))
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)
    dispatcher.dispatch(agent: :worker, prompt: "work").await(timeout: 1)

    expect(dispatcher.shutdown).to be(true)
    expect(dispatcher.shutdown).to be(false)
    expect(runner.stops.length).to eq(1)
    expect { dispatcher.dispatch(agent: :worker, prompt: "late") }
      .to raise_error(Overwatch::ShutdownError)
  end

  it "attempts to stop every session even when an earlier stop raises" do
    runner = ContractRunner.new
    2.times { runner.enqueue(runner_output(log: "done")) }
    dispatcher = build_dispatcher(workflow: workflow, runner: runner)
    dispatcher.dispatch(agent: :worker, prompt: "work").await(timeout: 1)
    dispatcher.dispatch(agent: :reviewer, prompt: "review").await(timeout: 1)
    allow(runner).to receive(:stop).and_wrap_original do |original, session|
      original.call(session)
      raise "first stop failed" if runner.stops.length == 1
    end

    expect { dispatcher.shutdown }.not_to raise_error
    expect(runner.stops.length).to eq(2)
  end
end

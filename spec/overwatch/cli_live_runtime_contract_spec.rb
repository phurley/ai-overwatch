# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe "live CLI runtime contract" do
  let(:workflow_file) { File.expand_path("../fixtures/example_workflow.rb", __dir__) }

  it "constructs the production dispatcher with the workflow file directory as cwd" do
    result = Overwatch::AgentResult.new(
      value: "done", raw_log: "done", status: :succeeded,
      agent: :researcher, runner: :local_cmux, session_id: "w1", turn_id: "t1",
      started_at: Time.now, finished_at: Time.now, metadata: {}
    )
    runtime = instance_double("Overwatch::TaskRuntime", run_async: Overwatch::Awaitable.resolved(result), shutdown: true)
    dispatcher = instance_double("Overwatch::Dispatcher")

    dispatcher_class = class_double("Overwatch::Dispatcher").as_stubbed_const
    runtime_class = class_double("Overwatch::TaskRuntime").as_stubbed_const
    allow(dispatcher_class).to receive(:new).and_return(dispatcher)
    allow(runtime_class).to receive(:new).and_return(runtime)
    out = StringIO.new

    status = Overwatch::CLI.run(["run", workflow_file, "briefing"], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(dispatcher_class).to have_received(:new).with(
      an_instance_of(Overwatch::Workflow),
      cwd: File.dirname(workflow_file),
      shell: an_object_responding_to(:call)
    )
    expect(runtime_class).to have_received(:new).with(
      an_instance_of(Overwatch::Workflow), dispatcher: dispatcher, output: out
    )
  end

  it "prints a scalar semantic result rather than inspecting AgentResult metadata" do
    result = Overwatch::AgentResult.new(
      value: "final answer", raw_log: "thinking\nfinal answer", status: :succeeded,
      agent: :researcher, runner: :local_cmux, session_id: "w1", turn_id: "t1",
      started_at: Time.now, finished_at: Time.now, metadata: {}
    )
    runtime = instance_double("Overwatch::TaskRuntime", run_async: Overwatch::Awaitable.resolved(result), shutdown: true)
    out = StringIO.new

    Overwatch::CLI.run(
      ["run", workflow_file, "briefing"], out: out, err: StringIO.new,
      runtime_factory: ->(_workflow, **_options) { runtime }
    )

    expect(out.string).to eq("final answer\n")
  end

  it "prints JSON results as JSON rather than Ruby inspection syntax" do
    result = Overwatch::AgentResult.new(
      value: { "answer" => 42 }, raw_log: "", status: :succeeded,
      agent: :researcher, runner: :local_cmux, session_id: "w1", turn_id: "t1",
      started_at: Time.now, finished_at: Time.now, metadata: {}
    )
    runtime = instance_double("Overwatch::TaskRuntime", run_async: Overwatch::Awaitable.resolved(result), shutdown: true)
    out = StringIO.new

    Overwatch::CLI.run(
      ["run", workflow_file, "briefing"], out: out, err: StringIO.new,
      runtime_factory: ->(_workflow, **_options) { runtime }
    )

    expect(out.string).to eq("{\"answer\":42}\n")
  end

  it "prints nothing for a nil semantic result and still exits successfully" do
    result = Overwatch::AgentResult.new(
      value: nil, raw_log: "", status: :succeeded,
      agent: :researcher, runner: :local_cmux, session_id: "w1", turn_id: "t1",
      started_at: Time.now, finished_at: Time.now, metadata: {}
    )
    runtime = instance_double("Overwatch::TaskRuntime", run_async: Overwatch::Awaitable.resolved(result), shutdown: true)
    out = StringIO.new

    status = Overwatch::CLI.run(
      ["run", workflow_file, "briefing"], out: out, err: StringIO.new,
      runtime_factory: ->(_workflow, **_options) { runtime }
    )

    expect(status).to eq(0)
    expect(out.string).to be_empty
  end

  it "shuts the runtime down on Interrupt and returns the conventional 130 status" do
    execution = Overwatch::Awaitable.new
    runtime = instance_double("Overwatch::TaskRuntime", run_async: execution, shutdown: true)
    allow(execution).to receive(:await).and_raise(Interrupt)
    err = StringIO.new

    status = Overwatch::CLI.run(
      ["run", workflow_file, "briefing"], out: StringIO.new, err: err,
      runtime_factory: ->(_workflow, **_options) { runtime }
    )

    expect(status).to eq(130)
    expect(runtime).to have_received(:shutdown).with("interrupt")
    expect(err.string).to match(/interrupted/i)
    expect(err.string).not_to include("from ")
  end

  it "reports runner, parser, and validation failures without a backtrace" do
    error_types = [
      Overwatch::RunnerError.new("runner failed"),
      Overwatch::ResultParseError.new("parser failed"),
      ArgumentError.new("workflow invalid")
    ]

    error_types.each do |error|
      runtime = instance_double(
        "Overwatch::TaskRuntime", run_async: Overwatch::Awaitable.rejected(error), shutdown: true
      )
      err = StringIO.new

      status = Overwatch::CLI.run(
        ["run", workflow_file, "briefing"], out: StringIO.new, err: err,
        runtime_factory: ->(_workflow, **_options) { runtime }
      )

      expect(status).to eq(1)
      expect(err.string).to include(error.message)
      expect(err.string).not_to include("\n\tfrom ")
      expect(runtime).to have_received(:shutdown)
    end
  end
end

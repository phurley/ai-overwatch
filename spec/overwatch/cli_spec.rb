# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe Overwatch::CLI do
  let(:workflow_file) { File.expand_path("../fixtures/example_workflow.rb", __dir__) }

  it "validates a workflow" do
    out = StringIO.new
    err = StringIO.new

    status = described_class.run(["validate", workflow_file], out: out, err: err)

    expect(status).to eq(0)
    expect(out.string).to eq("valid\n")
    expect(err.string).to be_empty
  end

  it "inspects runners, models, agents, and tasks" do
    out = StringIO.new

    status = described_class.run(["inspect", workflow_file], out: out, err: StringIO.new)

    expect(status).to eq(0)
    expect(out.string).to include(
      "runner local_cmux (cmux, default)\n",
      "model deep_codex (codex:gpt-5 via local_cmux)\n",
      "agent researcher (deep_codex)\n",
      "task briefing: researcher, writer\n"
    )
  end

  it "runs a named task through an injected runtime" do
    execution = Overwatch::Awaitable.resolved("brief complete")
    runtime = instance_double("Overwatch::TaskRuntime", run_async: execution, shutdown: true)
    factory = ->(_workflow) { runtime }
    out = StringIO.new

    status = described_class.run(
      ["run", workflow_file, "briefing"], out: out, err: StringIO.new,
      runtime_factory: factory
    )

    expect(status).to eq(0)
    expect(out.string).to eq("brief complete\n")
    expect(runtime).to have_received(:run_async).with(:briefing)
    expect(runtime).to have_received(:shutdown)
  end

  it "returns a usage error for missing arguments and unknown commands" do
    [[], ["wat", workflow_file]].each do |arguments|
      err = StringIO.new
      status = described_class.run(arguments, out: StringIO.new, err: err)

      expect(status).to eq(2)
      expect(err.string).to include("Usage:")
    end
  end

  it "reports workflow and runtime failures without a backtrace" do
    err = StringIO.new
    missing = File.join(__dir__, "missing.rb")

    status = described_class.run(["validate", missing], out: StringIO.new, err: err)

    expect(status).to eq(1)
    expect(err.string).to match(/missing\.rb/)
    expect(err.string).not_to include("\n\tfrom ")
  end
end

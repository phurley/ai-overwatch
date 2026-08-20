# frozen_string_literal: true

require "spec_helper"

RSpec.describe Overwatch::Runners do
  class RecordingShell
    Result = Struct.new(:stdout, :stderr, :status, keyword_init: true)

    attr_reader :calls

    def initialize(*outputs)
      @outputs = outputs
      @calls = []
    end

    def call(command, env: {})
      @calls << { command: command, env: env }
      Result.new(stdout: @outputs.shift.to_s, stderr: "", status: 0)
    end
  end

  describe "cmux" do
    it "targets the configured socket, password source, and window" do
      config = Overwatch::Runner.new(
        name: :desktop, kind: :cmux, socket_path: "/tmp/cmux.sock",
        socket_password_env: "OVERWATCH_CMUX_PASSWORD", window: "window:2",
        environment: { "TEAM" => "ai" }, options: {}
      )
      shell = RecordingShell.new("workspace:3\n", "")
      adapter = described_class.build(
        config, shell: shell, environment: { "OVERWATCH_CMUX_PASSWORD" => "secret" }
      )

      session = adapter.launch(
        agent_name: :researcher, cli: :codex,
        command: ["codex", "--model", "gpt-5"], cwd: "/work"
      )
      adapter.prompt(session, "Find the cause")

      expect(shell.calls.first).to eq(
        command: ["cmux", "new-workspace", "--name", "researcher", "--cwd", "/work",
                  "--window", "window:2", "--command", "codex --model gpt-5"],
        env: {
          "TEAM" => "ai", "CMUX_SOCKET_PATH" => "/tmp/cmux.sock",
          "CMUX_SOCKET_PASSWORD" => "secret"
        }
      )
      expect(shell.calls.last[:command].take(4)).to eq(
        ["cmux", "send", "--workspace", "workspace:3"]
      )
      expect(shell.calls.last[:command].last).to include(
        "Find the cause", "Completion token: `OVERWATCH_TURN_COMPLETE turn:1 status=0`"
      )
    end

    it "fails clearly when the configured password source is absent" do
      config = Overwatch::Runner.new(
        name: :desktop, kind: :cmux, socket_password_env: "MISSING_SECRET",
        environment: {}, options: {}
      )

      expect do
        described_class.build(config, shell: RecordingShell.new, environment: {})
      end.to raise_error(ArgumentError, /MISSING_SECRET/)
    end
  end

  describe "herdr" do
    it "starts an agent in a local named session" do
      config = Overwatch::Runner.new(
        name: :local, kind: :herdr, session: "overwatch",
        environment: {}, options: {}
      )
      shell = RecordingShell.new(
        '{"result":{"pane":{"pane_id":"w1:p2"}}}', "",
        '{"result":{"state":"done","turn_id":"turn-1"}}'
      )
      adapter = described_class.build(config, shell: shell, environment: { "HERDR_ENV" => "1" })

      session = adapter.launch(
        agent_name: :reviewer, cli: :claude,
        command: ["claude", "--model", "opus"], cwd: "/work"
      )
      adapter.prompt(session, "Review this")

      expect(shell.calls[0][:command]).to eq(
        ["herdr", "--session", "overwatch", "pane", "split", "--current",
         "--direction", "right", "--cwd", "/work", "--no-focus"]
      )
      expect(shell.calls[1][:command]).to eq(
        ["herdr", "--session", "overwatch", "agent", "start", "reviewer",
         "--kind", "claude", "--pane", "w1:p2", "--", "--model", "opus"]
      )
      expect(shell.calls[2][:command]).to eq(
        ["herdr", "--session", "overwatch", "agent", "prompt", "reviewer", "Review this", "--wait"]
      )
    end

    it "prefixes remote Herdr control and sets its config path" do
      config = Overwatch::Runner.new(
        name: :cloud, kind: :herdr, remote: "agent@example.com", session: "ai",
        config_path: "/etc/herdr.toml", environment: {}, options: {}
      )
      shell = RecordingShell.new('{"result":{"pane":{"pane_id":"w2:p4"}}}', "")
      adapter = described_class.build(config, shell: shell, environment: {})

      adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/work")

      expect(shell.calls.first[:command].take(2)).to eq(["ssh", "agent@example.com"])
      expect(shell.calls.first[:command].fetch(2)).to include(
        "HERDR_CONFIG_PATH=/etc/herdr.toml", "herdr --session ai pane split"
      )
      expect(shell.calls.first[:env]).to eq({})
    end
  end

  it "rejects unknown runner kinds" do
    config = Overwatch::Runner.new(name: :bad, kind: :screen, environment: {}, options: {})

    expect do
      described_class.build(config, shell: RecordingShell.new, environment: {})
    end.to raise_error(ArgumentError, /screen/)
  end
end

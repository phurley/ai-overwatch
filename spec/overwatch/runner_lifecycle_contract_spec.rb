# frozen_string_literal: true

require "spec_helper"

RSpec.describe "runner lifecycle contract" do
  class LifecycleShell
    Result = Struct.new(:stdout, :stderr, :status, keyword_init: true)

    attr_reader :calls

    def initialize(*results)
      @results = results
      @calls = []
    end

    def call(command, env: {})
      @calls << { command: command, env: env }
      value = @results.shift
      return value if value.is_a?(Result)

      Result.new(stdout: value.to_s, stderr: "", status: 0)
    end
  end

  def result(stdout: "", stderr: "", status: 0)
    LifecycleShell::Result.new(stdout: stdout, stderr: stderr, status: status)
  end

  describe "shared behavior" do
    it "raises a command error containing argv, status, and stderr for any unsuccessful shell call" do
      config = Overwatch::Runner.new(name: :desktop, kind: :cmux, environment: {}, options: {})
      shell = LifecycleShell.new(result(stderr: "socket unavailable", status: 7))
      adapter = Overwatch::Runners.build(config, shell: shell, environment: {})

      expect do
        adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")
      end.to raise_error(Overwatch::RunnerCommandError, /cmux.*new-workspace.*7.*socket unavailable/m) { |error|
        expect(error.status).to eq(7)
        expect(error.command).to start_with("cmux", "new-workspace")
      }
    end

    it "does not include configured secrets in a command error message" do
      config = Overwatch::Runner.new(
        name: :desktop, kind: :cmux, socket_password_env: "CMUX_SECRET",
        environment: {}, options: {}
      )
      shell = LifecycleShell.new(result(stderr: "denied", status: 1))
      adapter = Overwatch::Runners.build(config, shell: shell, environment: { "CMUX_SECRET" => "top-secret" })

      expect do
        adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")
      end.to raise_error(Overwatch::RunnerCommandError) { |error|
        expect(error.message).not_to include("top-secret")
      }
    end
  end

  describe "cmux" do
    def config(options = {})
      Overwatch::Runner.new(
        name: :desktop, kind: :cmux, window: "window:2",
        environment: {}, options: { poll_interval: 0 }.merge(options)
      )
    end

    it "retains both workspace and surface identifiers returned by launch" do
      shell = LifecycleShell.new("workspace:3 surface:8\n")
      adapter = Overwatch::Runners.build(config, shell: shell, environment: {})

      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")

      expect(session).to have_attributes(
        id: "workspace:3", workspace: "workspace:3", surface: "surface:8", agent_name: :worker
      )
    end

    it "returns a stable turn handle and targets the launched surface when prompting" do
      shell = LifecycleShell.new("workspace:3 surface:8\n", "")
      adapter = Overwatch::Runners.build(config, shell: shell, environment: {})
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")

      turn = adapter.prompt(session, "Do the work", timeout: 7)

      expect(turn.id).not_to be_nil
      expect(turn.session).to equal(session)
      expect(shell.calls.last[:command].take(6)).to eq(
        ["cmux", "send", "--workspace", "workspace:3", "--surface", "surface:8"]
      )
      expect(shell.calls.last[:command].last).to include(
        "Do the work", "Completion token: `OVERWATCH_TURN_COMPLETE turn:1 status=0`"
      )
    end

    it "reads incremental scrollback and returns normalized successful output after completion" do
      shell = LifecycleShell.new(
        "workspace:3 surface:8\n", "",
        "working\n", "working\nOVERWATCH_TURN_COMPLETE turn:1 status=0\n"
      )
      adapter = Overwatch::Runners.build(config, shell: shell, environment: {})
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")
      turn = adapter.prompt(session, "Do the work")

      output = adapter.wait(turn, timeout: 1)

      expect(output).to have_attributes(status: :succeeded, log: include("working"))
      expect(output.log).not_to include("OVERWATCH_TURN_COMPLETE")
      expect(shell.calls.last[:command]).to include(
        "cmux", "read-screen", "--workspace", "workspace:3", "--surface", "surface:8", "--scrollback"
      )
    end

    it "reports a nonzero completion sentinel as failed while preserving the preceding log" do
      shell = LifecycleShell.new(
        "workspace:3 surface:8\n", "",
        "compile failed\nOVERWATCH_TURN_COMPLETE turn:1 status=2\n"
      )
      adapter = Overwatch::Runners.build(config, shell: shell, environment: {})
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")
      turn = adapter.prompt(session, "Do the work")

      expect(adapter.wait(turn, timeout: 1)).to have_attributes(
        status: :failed, log: include("compile failed"), metadata: include("exit_status" => 2)
      )
    end

    it "ignores an earlier turn's completion marker and returns only the current turn log" do
      first_screen = "first answer\nOVERWATCH_TURN_COMPLETE turn:1 status=0\n"
      second_working = "#{first_screen}second answer\n"
      second_done = "#{second_working}OVERWATCH_TURN_COMPLETE turn:2 status=0\n"
      shell = LifecycleShell.new(
        "workspace:3 surface:8\n", "", first_screen,
        "", second_working, second_done
      )
      adapter = Overwatch::Runners.build(config, shell: shell, environment: {})
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")

      first = adapter.wait(adapter.prompt(session, "first"), timeout: 1)
      second = adapter.wait(adapter.prompt(session, "second"), timeout: 1)

      expect(first.log).to eq("first answer\n")
      expect(second.log).to eq("second answer\n")
    end

    it "times out a wait without destroying the reusable session" do
      shell = LifecycleShell.new("workspace:3 surface:8\n", "", "still working\n")
      adapter = Overwatch::Runners.build(config(poll_interval: 0.01), shell: shell, environment: {})
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")
      turn = adapter.prompt(session, "Do the work")

      expect { adapter.wait(turn, timeout: 0) }.to raise_error(Overwatch::TimeoutError)
      expect(session).to be_active
    end

    it "emits only newly observed matching lines to a subscription" do
      shell = LifecycleShell.new(
        "workspace:3 surface:8\n", "old READY\n", "old READY\nnew READY\n"
      )
      adapter = Overwatch::Runners.build(config, shell: shell, environment: {})
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")
      events = []

      subscription = adapter.subscribe(session, pattern: /READY/) { |event| events << event }
      subscription.poll
      subscription.poll

      expect(events.map { |event| event[:text] }).to eq(["new READY"])
    end

    it "stops the workspace through the configured cmux instance" do
      shell = LifecycleShell.new("workspace:3 surface:8\n", "")
      adapter = Overwatch::Runners.build(config, shell: shell, environment: {})
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")

      expect(adapter.stop(session)).to be(true)
      expect(shell.calls.last[:command]).to eq(["cmux", "close-workspace", "--workspace", "workspace:3"])
    end
  end

  describe "Herdr" do
    def config(remote: nil, options: {})
      Overwatch::Runner.new(
        name: :cloud, kind: :herdr, remote: remote, session: "ai",
        environment: {}, options: options
      )
    end

    it "requires HERDR_ENV for local control but not for remote control" do
      local = config(remote: nil)

      expect do
        Overwatch::Runners.build(local, shell: LifecycleShell.new, environment: {})
      end.to raise_error(ArgumentError, /HERDR_ENV/)

      expect do
        Overwatch::Runners.build(config(remote: "agent@example.com"), shell: LifecycleShell.new, environment: {})
      end.not_to raise_error
    end

    it "executes remote control commands over SSH and applies config on the remote host" do
      remote = config(remote: "agent@example.com")
      remote.config_path = "/etc/herdr.toml"
      shell = LifecycleShell.new('{"result":{"pane":{"pane_id":"w1:p2"}}}', "")
      adapter = Overwatch::Runners.build(remote, shell: shell, environment: {})

      adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")

      expect(shell.calls.first[:command].take(2)).to eq(["ssh", "agent@example.com"])
      expect(shell.calls.first[:command].fetch(2)).to include(
        "HERDR_CONFIG_PATH=/etc/herdr.toml", "herdr --session ai pane split"
      )
      expect(shell.calls.first[:env]).to eq({})
    end

    it "prompts with wait and timeout, then reads the completed agent log" do
      shell = LifecycleShell.new(
        '{"result":{"pane":{"pane_id":"w1:p2"}}}', "",
        '{"result":{"state":"done","turn_id":"turn-7"}}',
        "analysis\nfinal answer\n"
      )
      adapter = Overwatch::Runners.build(
        config(options: { turn_timeout: 12.5 }), shell: shell, environment: { "HERDR_ENV" => "1" }
      )
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")
      turn = adapter.prompt(session, "Do the work", timeout: 7)
      output = adapter.wait(turn)

      expect(shell.calls[2][:command]).to include(
        "agent", "prompt", "worker", "Do the work", "--wait", "--timeout", "7000"
      )
      expect(shell.calls[3][:command]).to include(
        "agent", "read", "worker", "--source", "recent-unwrapped"
      )
      expect(output).to have_attributes(status: :succeeded, log: "analysis\nfinal answer\n")
    end

    it "normalizes idle and done as success and blocked as a distinct terminal state" do
      %w[idle done blocked].zip(%i[succeeded succeeded blocked]).each do |state, expected|
        shell = LifecycleShell.new(
          '{"result":{"pane":{"pane_id":"w1:p2"}}}', "",
          %({"result":{"state":"#{state}","turn_id":"t1"}}), "log"
        )
        adapter = Overwatch::Runners.build(config, shell: shell, environment: { "HERDR_ENV" => "1" })
        session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")

        expect(adapter.wait(adapter.prompt(session, "work"))).to have_attributes(status: expected)
      end
    end

    it "preserves opaque pane, session, and turn identifiers without parsing their shape" do
      shell = LifecycleShell.new(
        '{"result":{"pane":{"pane_id":"opaque/remote:pane@7"}}}', "",
        '{"result":{"state":"done","turn_id":"opaque-turn-token"}}', "done"
      )
      adapter = Overwatch::Runners.build(config, shell: shell, environment: { "HERDR_ENV" => "1" })
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")
      turn = adapter.prompt(session, "work")
      adapter.wait(turn)

      expect(session.pane_id).to eq("opaque/remote:pane@7")
      expect(turn.id).to eq("opaque-turn-token")
    end

    it "closes only the pane created for the agent and leaves the persistent Herdr session alive" do
      shell = LifecycleShell.new('{"result":{"pane":{"pane_id":"w1:p2"}}}', "", "")
      adapter = Overwatch::Runners.build(config, shell: shell, environment: { "HERDR_ENV" => "1" })
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")

      adapter.stop(session)

      expect(shell.calls.last[:command]).to eq(["herdr", "--session", "ai", "pane", "close", "w1:p2"])
      expect(shell.calls.last[:command]).not_to include("session", "delete")
    end


    it "returns only output added since the preceding turn" do
      first_log = "first answer\n"
      complete_log = "#{first_log}second answer\n"
      shell = LifecycleShell.new(
        '{"result":{"pane":{"pane_id":"w1:p2"}}}', "",
        '{"result":{"state":"done","turn_id":"turn-1"}}', first_log,
        '{"result":{"state":"done","turn_id":"turn-2"}}', complete_log
      )
      adapter = Overwatch::Runners.build(config, shell: shell, environment: { "HERDR_ENV" => "1" })
      session = adapter.launch(agent_name: :worker, cli: :codex, command: ["codex"], cwd: "/repo")

      first = adapter.wait(adapter.prompt(session, "first"))
      second = adapter.wait(adapter.prompt(session, "second"))

      expect(first.log).to eq(first_log)
      expect(second.log).to eq("second answer\n")
    end
  end
end

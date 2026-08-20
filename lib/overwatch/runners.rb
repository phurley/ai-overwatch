# frozen_string_literal: true

require "json"
require "shellwords"

module Overwatch
  # Base failure reported by a runner.  The output and metadata are retained so
  # callers can surface useful diagnostics without parsing the exception text.
  class RunnerError < StandardError
    attr_reader :log, :metadata, :agent, :runner

    def initialize(message, log: nil, metadata: {}, agent: nil, runner: nil, **)
      @log, @metadata, @agent, @runner = log, metadata || {}, agent, runner
      super(message)
    end
  end

  class RunnerBlockedError < RunnerError; end

  class RunnerCommandError < RunnerError
    attr_reader :command, :status, :stderr

    def initialize(command, status, stderr, **attributes)
      @command, @status, @stderr = command.freeze, status, stderr.to_s
      super("Runner command failed (#{Shellwords.join(command)}), status #{status}: #{@stderr}",
            log: @stderr, metadata: { "exit_status" => status }.merge(attributes.delete(:metadata) || {}), **attributes)
    end
  end

  module Runners
    Session = Struct.new(:id, :workspace, :surface, :agent_name, :pane_id, :active,
                         :screen_boundary, :log_boundary, keyword_init: true) do
      def active? = active != false
      def stop! = self.active = false
    end
    Turn = Struct.new(:id, :session, :state, :log, :observed_screen, :started_at, keyword_init: true)
    Output = Struct.new(:status, :log, :started_at, :finished_at, :metadata, keyword_init: true)

    class Subscription
      attr_reader :session, :pattern

      def initialize(session:, pattern:, listener:, read:)
        @session, @pattern, @listener, @read = session, pattern, listener, read
        @seen = @read.call.to_s
        @cancelled = false
      end
      def cancelled? = @cancelled
      def cancel = (@cancelled = true; self)
      def poll
        return self if cancelled?
        screen = @read.call.to_s
        text = screen.start_with?(@seen) ? screen.delete_prefix(@seen) : screen
        @seen = screen
        text.each_line { |line| @listener.call(text: line.chomp, session: @session) if @pattern.match?(line.chomp) }
        self
      end
    end

    module_function
    def build(config, shell:, environment: ENV)
      case config.kind.to_sym
      when :cmux then Cmux.new(config, shell: shell, environment: environment)
      when :herdr then Herdr.new(config, shell: shell, environment: environment)
      else raise ArgumentError, "Unknown runner kind: #{config.kind.inspect}"
      end
    end

    class Base
      def initialize(config, shell:, environment: nil)
        @config, @shell, @environment = config, shell, environment
      end

      private
      def run(command, env: {})
        result = @shell.call(command, env: env)
        status = result.status.respond_to?(:exitstatus) ? result.status.exitstatus : result.status.to_i
        raise RunnerCommandError.new(command, status, result.stderr) unless status.zero?
        result
      end
      def command_string(argv) = Shellwords.join(argv.map(&:to_s))
      def configured_timeout = (@config.options || {})[:turn_timeout]
      def deadline(timeout) = timeout && Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout.to_f
      def expired?(deadline) = deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    end

    class Cmux < Base
      def initialize(config, shell:, environment: ENV)
        super
        @env = (config.environment || {}).dup
        @env["CMUX_SOCKET_PATH"] = config.socket_path if config.socket_path
        if config.socket_password_env
          password = environment[config.socket_password_env]
          raise ArgumentError, "cmux password environment variable #{config.socket_password_env} is not set" if password.nil? || password.empty?
          @env["CMUX_SOCKET_PASSWORD"] = password
        end
        @turn_number = 0
      end

      def launch(agent_name:, cli:, command:, cwd:)
        argv = ["cmux", "new-workspace", "--name", agent_name.to_s, "--cwd", cwd.to_s]
        argv += ["--window", @config.window] if @config.window
        argv += ["--command", command_string(command)]
        tokens = run(argv, env: @env).stdout.to_s.scan(/(?:workspace|surface):[^\s]+/)
        workspace = tokens.find { |item| item.start_with?("workspace:") }
        raise ArgumentError, "cmux did not return a workspace identifier" unless workspace
        Session.new(id: workspace, workspace: workspace, surface: tokens.find { |item| item.start_with?("surface:") }, agent_name: agent_name, active: true)
      end

      def prompt(session, text, timeout: nil)
        @turn_number += 1
        turn_id = "turn:#{@turn_number}"
        argv = ["cmux", "send", "--workspace", session.workspace]
        argv += ["--surface", session.surface] if session.surface
        run(argv + [completion_prompt(text, turn_id)], env: @env)
        Turn.new(id: turn_id, session: session, log: String.new,
                 observed_screen: session.screen_boundary || String.new, started_at: Time.now)
      end

      def wait(turn, timeout: nil)
        until_at = deadline(timeout.nil? ? configured_timeout : timeout)
        loop do
          screen = read_screen(turn.session)
          increment = screen.start_with?(turn.observed_screen) ? screen.delete_prefix(turn.observed_screen) : screen
          turn.observed_screen = screen
          turn.session.screen_boundary = screen
          turn.log << increment
          if (match = turn.log.match(completion_marker(turn.id)))
            exit_status = match[1].to_i
            return Output.new(status: exit_status.zero? ? :succeeded : :failed, log: turn.log.gsub(completion_marker(turn.id), ""), started_at: turn.started_at, finished_at: Time.now, metadata: { "exit_status" => exit_status })
          end
          raise TimeoutError, "Timed out waiting for runner turn" if expired?(until_at)
          sleep poll_interval if poll_interval.positive?
        end
      end

      def subscribe(session, pattern:, &listener)
        raise ArgumentError, "a subscription listener is required" unless listener
        Subscription.new(session: session, pattern: pattern, listener: listener, read: -> { read_screen(session) })
      end

      def stop(session)
        run(["cmux", "close-workspace", "--workspace", session.workspace], env: @env)
        session.stop!
        true
      end

      private
      def read_screen(session)
        argv = ["cmux", "read-screen", "--workspace", session.workspace]
        argv += ["--surface", session.surface] if session.surface
        run(argv + ["--scrollback"], env: @env).stdout.to_s
      end
      def completion_marker(turn_id)
        /^OVERWATCH_TURN_COMPLETE[ \t]+#{Regexp.escape(turn_id)}[ \t]+status=(\d+)[ \t]*\r?\n?/
      end
      def completion_prompt(text, turn_id)
        <<~PROMPT
          #{text}

          When this turn is completely finished, print the completion token shown in backticks on its own line.
          Use status=1 instead of status=0 if you cannot complete the request.
          Completion token: `OVERWATCH_TURN_COMPLETE #{turn_id} status=0`
        PROMPT
      end
      def poll_interval = (@config.options || {}).fetch(:poll_interval, 0.25).to_f
    end

    class Herdr < Base
      def initialize(config, shell:, environment: ENV)
        super
        unless config.remote || environment["HERDR_ENV"] == "1"
          raise ArgumentError, "HERDR_ENV=1 is required for local Herdr control"
        end
        @env = (config.environment || {}).dup
        @env["HERDR_CONFIG_PATH"] = config.config_path if config.config_path && !config.remote
        @turn_number = 0
      end

      def launch(agent_name:, cli:, command:, cwd:)
        pane_id = JSON.parse(run(control_command("pane", "split", "--current", "--direction", "right", "--cwd", cwd.to_s, "--no-focus"), env: @env).stdout).dig("result", "pane", "pane_id")
        raise ArgumentError, "Herdr did not return a pane_id" if pane_id.nil? || pane_id.empty?
        run(control_command("agent", "start", agent_name.to_s, "--kind", cli.to_s, "--pane", pane_id, "--", *command.drop(1)), env: @env)
        Session.new(id: pane_id, agent_name: agent_name, pane_id: pane_id, active: true)
      rescue JSON::ParserError
        raise ArgumentError, "Herdr returned an invalid pane response"
      end

      def prompt(session, text, timeout: nil)
        arguments = ["agent", "prompt", session.agent_name.to_s, text.to_s, "--wait"]
        deadline = timeout.nil? ? configured_timeout : timeout
        arguments += ["--timeout", (deadline.to_f * 1000).round.to_s] if deadline
        response = run(control_command(*arguments), env: @env).stdout.to_s
        result = response.strip.empty? ? {} : JSON.parse(response).fetch("result", {})
        @turn_number += 1
        Turn.new(id: result["turn_id"] || "herdr-turn-#{@turn_number}", session: session, state: result["state"], started_at: Time.now)
      rescue JSON::ParserError
        raise ArgumentError, "Herdr returned an invalid prompt response"
      end

      def wait(turn, timeout: nil)
        complete_log = read_agent(turn.session)
        log = complete_log.start_with?(turn.session.log_boundary.to_s) ? complete_log.delete_prefix(turn.session.log_boundary.to_s) : complete_log
        turn.session.log_boundary = complete_log
        state = turn.state.to_s
        status = { "idle" => :succeeded, "done" => :succeeded, "blocked" => :blocked }.fetch(state, state.empty? ? :succeeded : :failed)
        Output.new(status: status, log: log, started_at: turn.started_at, finished_at: Time.now, metadata: { "state" => state, "turn_id" => turn.id })
      end

      def subscribe(session, pattern:, &listener)
        raise ArgumentError, "a subscription listener is required" unless listener
        Subscription.new(session: session, pattern: pattern, listener: listener, read: -> { read_agent(session) })
      end

      def stop(session)
        run(control_command("pane", "close", session.pane_id), env: @env)
        session.stop!
        true
      end

      private
      def local_base_command
        command = ["herdr"]
        command += ["--session", @config.session] if @config.session
        command
      end
      def control_command(*arguments)
        command = local_base_command + arguments
        return command unless @config.remote

        remote = command_string(command)
        remote = "HERDR_CONFIG_PATH=#{Shellwords.escape(@config.config_path.to_s)} #{remote}" if @config.config_path
        ["ssh", @config.remote.to_s, remote]
      end
      def read_agent(session) = run(control_command("agent", "read", session.agent_name.to_s, "--source", "recent-unwrapped"), env: @env).stdout.to_s
    end
  end
end

# frozen_string_literal: true

require "json"
require "shellwords"

module Overwatch
  # Adapters for terminal managers.  They receive a callable shell so execution
  # can be tested and controlled by the caller rather than being hard-wired.
  module Runners
    Session = Struct.new(:workspace, :agent_name, :pane_id, keyword_init: true)

    module_function

    def build(config, shell:, environment: ENV)
      case config.kind.to_sym
      when :cmux then Cmux.new(config, shell: shell, environment: environment)
      when :herdr then Herdr.new(config, shell: shell)
      else raise ArgumentError, "Unknown runner kind: #{config.kind.inspect}"
      end
    end

    class Base
      def initialize(config, shell:, environment: nil)
        @config = config
        @shell = shell
        @environment = environment
      end

      private

      def run(command, env: {})
        @shell.call(command, env: env)
      end

      def command_string(argv)
        Shellwords.join(argv.map(&:to_s))
      end
    end

    class Cmux < Base
      def initialize(config, shell:, environment: ENV)
        super
        @env = (config.environment || {}).dup
        @env["CMUX_SOCKET_PATH"] = config.socket_path if config.socket_path

        if config.socket_password_env
          password = environment[config.socket_password_env]
          if password.nil? || password.empty?
            raise ArgumentError, "cmux password environment variable #{config.socket_password_env} is not set"
          end
          @env["CMUX_SOCKET_PASSWORD"] = password
        end
      end

      def launch(agent_name:, cli:, command:, cwd:)
        argv = ["cmux", "new-workspace", "--name", agent_name.to_s, "--cwd", cwd.to_s]
        argv += ["--window", @config.window] if @config.window
        argv += ["--command", command_string(command)]
        result = run(argv, env: @env)
        Session.new(workspace: result.stdout.to_s.strip, agent_name: agent_name)
      end

      def prompt(session, text)
        run(["cmux", "send", "--workspace", session.workspace, "#{text}\n"], env: @env)
      end
    end

    class Herdr < Base
      def initialize(config, shell:, environment: nil)
        super
        @env = (config.environment || {}).dup
        @env["HERDR_CONFIG_PATH"] = config.config_path if config.config_path
      end

      def launch(agent_name:, cli:, command:, cwd:)
        split = base_command + ["pane", "split", "--current", "--direction", "right", "--cwd", cwd.to_s, "--no-focus"]
        result = run(split, env: @env)
        pane_id = JSON.parse(result.stdout).dig("result", "pane", "pane_id")
        raise ArgumentError, "Herdr did not return a pane_id" if pane_id.nil? || pane_id.empty?

        start = base_command + ["agent", "start", agent_name.to_s, "--kind", cli.to_s, "--pane", pane_id, "--"] + command.drop(1)
        run(start, env: @env)
        Session.new(agent_name: agent_name, pane_id: pane_id)
      rescue JSON::ParserError
        raise ArgumentError, "Herdr returned an invalid pane response"
      end

      def prompt(session, text)
        run(base_command + ["agent", "prompt", session.agent_name.to_s, text.to_s], env: @env)
      end

      private

      def base_command
        command = ["herdr"]
        command += ["--remote", @config.remote] if @config.remote
        command += ["--session", @config.session] if @config.session
        command
      end
    end
  end
end

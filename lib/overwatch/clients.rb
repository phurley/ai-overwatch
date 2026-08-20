# frozen_string_literal: true

module Overwatch
  # Translates the portable model settings in a workflow into native CLI argv.
  # Keeping this as argv (rather than a command string) means runner adapters
  # never need to interpolate model values into a shell command.
  module Clients
    PERMISSIONS = {
      claude: {
        read_only: "plan",
        workspace_write: "acceptEdits"
      },
      codex: {
        read_only: "read-only",
        workspace_write: "workspace-write"
      },
      cursor: {
        read_only: "ask",
        workspace_write: "agent"
      },
      omp: {
        read_only: "always-ask",
        workspace_write: "write"
      }
    }.freeze

    module_function

    def command(model)
      cli = model.cli.to_sym

      case cli
      when :claude
        permission = permission_for(cli, model.permissions)
        ["claude", "--model", model.model, "--effort", model.thinking.to_s,
         "--permission-mode", permission]
      when :codex
        permission = permission_for(cli, model.permissions)
        ["codex", "--model", model.model, "-c",
         "model_reasoning_effort=#{model.thinking.to_s.inspect}", "--sandbox", permission]
      when :cursor
        permission = permission_for(cli, model.permissions)
        ["cursor", "agent", "--model", model.model, "--sandbox", "enabled", "--mode", permission]
      when :omp
        permission = permission_for(cli, model.permissions)
        ["omp", "--model", model.model, "--thinking", model.thinking.to_s,
         "--approval-mode", permission]
      when :opencode
        reject_unsupported_permissions!(cli, model.permissions) unless model.permissions == :read_only
        ["opencode", "--model", model.model, "--variant", model.thinking.to_s]
      else
        raise ArgumentError, "Unsupported CLI: #{model.cli.inspect}"
      end
    end

    def prompt(agent, prompt:, input: nil)
      identity = ["Agent: #{agent.name}", "Goal: #{agent.goal}"]

      unless agent.instructions.nil? || agent.instructions.empty?
        identity << "Instructions:\n#{agent.instructions.map { |instruction| "- #{instruction}" }.join("\n")}" 
      end

      sections = [identity.join("\n"), "Task:\n#{prompt}"]
      sections << "Input:\n#{input}" unless input.nil?
      sections.join("\n\n")
    end

    def permission_for(cli, permission)
      mapping = PERMISSIONS[cli]
      raise ArgumentError, "Unsupported CLI: #{cli.inspect}" unless mapping

      mapping.fetch(permission.to_sym) { reject_unsupported_permissions!(cli, permission) }
    end
    private_class_method :permission_for

    def reject_unsupported_permissions!(cli, permission)
      raise ArgumentError, "Cannot map permissions #{permission.inspect} safely for #{cli}"
    end
    private_class_method :reject_unsupported_permissions!
  end
end

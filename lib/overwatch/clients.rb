# frozen_string_literal: true

require "json"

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

    def prompt(agent, prompt:, input: nil, task: nil, task_goal: nil, task_instructions: nil,
               context: nil, success_criteria: nil, level: nil, **_unused)
      identity = ["Agent: #{agent.name}"]
      identity << "Level: #{level}" if level
      identity << "Dependencies: #{agent.dependencies.join(', ')}" unless agent.dependencies.nil? || agent.dependencies.empty?
      identity << "Goal: #{agent.goal}" if agent.goal

      unless agent.instructions.nil? || agent.instructions.empty?
        identity << "Instructions:\n#{agent.instructions.map { |instruction| "- #{instruction}" }.join("\n")}"
      end

      task_sections = []
      task_sections << "Task: #{task}" if task
      task_sections << "Task goal: #{task_goal}" if task_goal
      task_sections << "Instructions:\n#{Array(task_instructions).map { |item| "- #{item}" }.join("\n")}" unless Array(task_instructions).empty?
      task_sections << "Context:\n#{Array(context).map { |item| "- #{item}" }.join("\n")}" unless Array(context).empty?
      task_sections << "Success criteria:\n#{Array(success_criteria).map { |item| "- #{item}" }.join("\n")}" unless Array(success_criteria).empty?
      task_sections << "Task:\n#{prompt}"
      sections = [identity.join("\n"), task_sections.join("\n\n")]
      input = input.value if defined?(AgentResult) && input.is_a?(AgentResult)
      unless input.nil?
        if input.is_a?(Hash) || input.is_a?(Array)
          # Keep structured hand-offs compact and unambiguous for a receiving
          # CLI while scalars retain the original, human-readable layout.
          sections << "Input:\n#{JSON.generate(input)}"
        else
          sections << "Input:\n#{input}"
        end
      end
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

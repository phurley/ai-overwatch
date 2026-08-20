# frozen_string_literal: true

module Overwatch
  class CLI
    USAGE = <<~TEXT.freeze
      Usage:
        overwatch validate WORKFLOW.rb
        overwatch inspect WORKFLOW.rb
        overwatch run WORKFLOW.rb TASK
    TEXT

    def self.run(arguments, out: $stdout, err: $stderr, runtime_factory: nil)
      command, workflow_path, task_name = arguments
      return usage(err) unless valid_arguments?(command, workflow_path, task_name)

      workflow = load_workflow(workflow_path)

      case command
      when "validate"
        out.puts "valid"
      when "inspect"
        inspect_workflow(workflow, out)
      when "run"
        runtime = (runtime_factory || default_runtime_factory).call(workflow)
        result = runtime.run_async(task_name.to_sym).await
        out.puts result unless result.nil?
      end

      0
    rescue StandardError => error
      err.puts "error: #{error.message}"
      1
    end

    def self.valid_arguments?(command, workflow_path, task_name)
      return false unless %w[validate inspect run].include?(command)
      return false unless workflow_path

      command == "run" ? !task_name.nil? : task_name.nil?
    end
    private_class_method :valid_arguments?

    def self.usage(err)
      err.write(USAGE)
      2
    end
    private_class_method :usage

    def self.load_workflow(path)
      workflow = TOPLEVEL_BINDING.eval(File.read(path), path)
      return workflow if workflow.is_a?(Workflow)

      raise ArgumentError, "#{path} must return an Overwatch workflow"
    end
    private_class_method :load_workflow

    def self.inspect_workflow(workflow, out)
      workflow.runners.each do |runner|
        default = runner.name == workflow.default_runner_name ? ", default" : ""
        out.puts "runner #{runner.name} (#{runner.kind}#{default})"
      end

      workflow.models.each do |model|
        model_id = model.model ? ":#{model.model}" : ""
        out.puts "model #{model.name} (#{model.cli}#{model_id} via #{workflow.runner_for(model).name})"
      end

      workflow.agents.each do |agent|
        dependencies = agent.dependencies.empty? ? "" : " <- #{agent.dependencies.join(', ')}"
        out.puts "agent #{agent.name} (#{agent.model})#{dependencies}"
      end

      workflow.tasks.each do |task|
        out.puts "task #{task.name}: #{task.agents.join(', ')}"
      end
    end
    private_class_method :inspect_workflow

    def self.default_runtime_factory
      lambda do |_workflow|
        raise NotImplementedError, "run requires a configured runtime dispatcher"
      end
    end
    private_class_method :default_runtime_factory
  end
end

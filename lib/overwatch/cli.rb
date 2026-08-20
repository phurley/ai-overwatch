# frozen_string_literal: true

require "json"
require "open3"

module Overwatch
  class CLI
    USAGE = <<~TEXT.freeze
      Usage:
        overwatch validate WORKFLOW.rb
        overwatch inspect WORKFLOW.rb
        overwatch run WORKFLOW.rb TASK
    TEXT

    def self.run(arguments, out: $stdout, err: $stderr, runtime_factory: nil)
      runtime = nil
      runtime_shutdown = false
      command, workflow_path, task_name = arguments
      return usage(err) unless valid_arguments?(command, workflow_path, task_name)

      workflow = load_workflow(workflow_path)

      case command
      when "validate"
        out.puts "valid"
      when "inspect"
        inspect_workflow(workflow, out)
      when "run"
        runtime = if runtime_factory
                    runtime_factory.call(workflow)
                  else
                    default_runtime_factory.call(
                      workflow, cwd: File.dirname(File.expand_path(workflow_path)), output: out
                    )
                  end
        result = runtime.run_async(task_name.to_sym).await
        print_result(result, out)
      end

      0
    rescue Interrupt
      best_effort_shutdown(runtime, "interrupt") if runtime.respond_to?(:shutdown)
      runtime_shutdown = true
      err.puts "interrupted"
      130
    rescue StandardError => error
      err.puts "error: #{error.message}"
      1
    ensure
      best_effort_shutdown(runtime) if runtime && !runtime_shutdown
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

    def self.print_result(result, out)
      value = result.is_a?(AgentResult) ? result.value : result
      return if value.nil?

      out.puts(value.is_a?(Hash) || value.is_a?(Array) ? JSON.generate(value) : value)
    end
    private_class_method :print_result

    def self.best_effort_shutdown(runtime, reason = nil)
      runtime.shutdown(reason)
    rescue StandardError
      nil
    end
    private_class_method :best_effort_shutdown

    def self.default_runtime_factory
      lambda do |workflow, cwd:, output:|
        shell = lambda do |argv, env: {}|
          stdout, stderr, status = Open3.capture3(env, *argv)
          Struct.new(:stdout, :stderr, :status, keyword_init: true).new(
            stdout: stdout, stderr: stderr, status: status.exitstatus
          )
        end
        dispatcher = Dispatcher.new(workflow, cwd: cwd, shell: shell)
        TaskRuntime.new(workflow, dispatcher: dispatcher, output: output)
      end
    end
    private_class_method :default_runtime_factory
  end
end

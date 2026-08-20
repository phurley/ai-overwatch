# frozen_string_literal: true

module Overwatch
  Runner = Struct.new(:name, :kind, :socket_path, :socket_password_env, :window,
                      :remote, :session, :config_path, :environment, :options,
                      keyword_init: true)
  Model = Struct.new(:name, :runner, :cli, :model, :thinking, :level,
                     :permissions, keyword_init: true)
  Agent = Struct.new(:name, :model, :goal, :instructions, :dependencies,
                     keyword_init: true)
  Task = Struct.new(:name, :goal, :agents, :instructions, :context,
                    :success_criteria, :body, keyword_init: true)

  class Workflow
    RUNNERS = %i[cmux herdr].freeze
    CLIENTS = %i[claude codex cursor omp opencode].freeze

    attr_reader :runners, :default_runner_name, :models, :agents, :tasks

    def self.build(&block)
      new.tap { |workflow| workflow.instance_eval(&block) }.validate!
    end

    def initialize
      @runners = []
      @models = []
      @agents = []
      @tasks = []
    end

    def runner(name, &block)
      builder = RunnerBuilder.new(name)
      builder.instance_eval(&block) if block
      @runners << builder.to_runner
      @default_runner_name ||= name
    end

    def default_runner(name)
      @default_runner_name = name
    end

    def model(name, &block)
      builder = ModelBuilder.new(name)
      builder.instance_eval(&block) if block
      @models << builder.to_model
    end

    def agent(name, &block)
      builder = AgentBuilder.new(name)
      builder.instance_eval(&block) if block
      @agents << builder.to_agent
    end

    def task(name, &block)
      builder = TaskBuilder.new(name)
      builder.instance_eval(&block) if block
      @tasks << builder.to_task
    end

    def validate!
      validate_unique_names!(runners, "runner")
      validate_unique_names!(models, "model")
      validate_unique_names!(agents, "agent")
      validate_unique_names!(tasks, "task")

      runners.each do |runner|
        validate_option!(runner.kind, RUNNERS, "runner kind")
      end

      unless runners.map(&:name).include?(default_runner_name)
        raise ArgumentError, "Undefined default runner: #{default_runner_name.inspect}"
      end

      models.each do |model|
        validate_option!(model.cli, CLIENTS, "CLI")
      end

      unknown_runners = models.filter_map(&:runner).uniq - runners.map(&:name)
      unless unknown_runners.empty?
        raise ArgumentError, "Models reference undefined runners: #{unknown_runners.join(', ')}"
      end

      unknown_models = agents.map(&:model).uniq - models.map(&:name)
      unless unknown_models.empty?
        raise ArgumentError, "Agents reference undefined models: #{unknown_models.join(', ')}"
      end

      unknown_dependencies = agents.flat_map(&:dependencies).uniq - agents.map(&:name)
      unless unknown_dependencies.empty?
        raise ArgumentError, "Agents depend on undefined agents: #{unknown_dependencies.join(', ')}"
      end

      unknown_agents = tasks.flat_map(&:agents).uniq - agents.map(&:name)
      return self if unknown_agents.empty?

      raise ArgumentError, "Tasks reference undefined agents: #{unknown_agents.join(', ')}"
    end

    def runner_for(model)
      model_definition = model.is_a?(Model) ? model : models.find { |item| item.name == model }
      runner_name = model_definition&.runner || default_runner_name
      runners.find { |item| item.name == runner_name }
    end

    private

    def validate_unique_names!(definitions, type)
      duplicates = definitions.map(&:name).tally.select { |_name, count| count > 1 }.keys
      return if duplicates.empty?

      raise ArgumentError, "Duplicate #{type} names: #{duplicates.join(', ')}"
    end

    def validate_option!(value, options, attribute)
      return if value.respond_to?(:to_sym) && options.include?(value.to_sym)

      raise ArgumentError, "Unknown #{attribute} #{value.inspect}; expected one of: #{options.join(', ')}"
    end

    class RunnerBuilder
      def initialize(name)
        @name = name
        @environment = {}
        @options = {}
      end

      def kind(value) = @kind = value
      def socket_path(value) = @socket_path = value
      def socket_password_env(value) = @socket_password_env = value
      def window(value) = @window = value
      def remote(value) = @remote = value
      def session(value) = @session = value
      def config_path(value) = @config_path = value
      def env(name, value) = @environment[name.to_s] = value
      def option(name, value) = @options[name.to_sym] = value

      def to_runner
        Runner.new(name: @name, kind: @kind, socket_path: @socket_path,
                   socket_password_env: @socket_password_env, window: @window,
                   remote: @remote, session: @session, config_path: @config_path,
                   environment: @environment, options: @options)
      end
    end

    class ModelBuilder
      def initialize(name)
        @name = name
      end

      def runner(value) = @runner = value
      def cli(value) = @cli = value
      def model(value) = @model = value
      def thinking(value) = @thinking = value
      def level(value) = @level = value
      def permissions(value) = @permissions = value

      def to_model
        Model.new(name: @name, runner: @runner, cli: @cli, model: @model,
                  thinking: @thinking, level: @level, permissions: @permissions)
      end
    end

    class AgentBuilder
      def initialize(name)
        @name = name
        @dependencies = []
        @instructions = []
      end

      def model(value) = @model = value
      def goal(value) = @goal = value
      def instructions(*values) = @instructions.concat(values)
      alias instruction instructions
      def depends_on(*names) = @dependencies.concat(names)

      def to_agent
        Agent.new(name: @name, model: @model, goal: @goal,
                  instructions: @instructions, dependencies: @dependencies)
      end
    end

    class TaskBuilder
      def initialize(name)
        @name = name
        @agents = []
        @instructions = []
        @context = []
        @success_criteria = []
      end

      def goal(value) = @goal = value
      def assign(*agent_names) = @agents.concat(agent_names)
      alias agents assign
      def instructions(*values) = @instructions.concat(values)
      alias instruction instructions
      def context(*values) = @context.concat(values)
      def success_when(*values) = @success_criteria.concat(values)
      def run(&block) = @body = block

      def to_task
        Task.new(name: @name, goal: @goal, agents: @agents, instructions: @instructions,
                 context: @context, success_criteria: @success_criteria, body: @body)
      end
    end
  end
end

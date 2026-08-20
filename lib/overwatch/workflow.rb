# frozen_string_literal: true

module Overwatch
  Runner = Struct.new(:name, :kind, :cwd, :socket_path, :socket_password_env, :window,
                      :remote, :session, :config_path, :environment, :options,
                      keyword_init: true)
  Model = Struct.new(:name, :runner, :cli, :model, :thinking, :level,
                     :permissions, keyword_init: true)
  Agent = Struct.new(:name, :model, :goal, :instructions, :dependencies,
                     :result_type, :result_parser,
                     keyword_init: true)
  Task = Struct.new(:name, :goal, :agents, :instructions, :context,
                    :success_criteria, :body, keyword_init: true)

  class Workflow
    RUNNERS = %i[cmux herdr].freeze
    CLIENTS = %i[claude codex cursor omp opencode].freeze
    REQUIRED_MODEL_ATTRIBUTES = %i[cli model thinking level permissions].freeze
    REQUIRED_AGENT_ATTRIBUTES = %i[model goal].freeze
    REQUIRED_TASK_ATTRIBUTES = %i[goal agents run].freeze
    THINKING_LEVELS_BY_CLIENT = {
      claude: %i[low medium high xhigh max],
      codex: %i[none minimal low medium high xhigh],
      cursor: %i[none minimal low medium high xhigh max],
      omp: %i[off minimal low medium high xhigh max auto],
      opencode: %i[none minimal low medium high xhigh max]
    }.freeze
    PERMISSIONS_BY_CLIENT = {
      claude: %i[read_only workspace_write],
      codex: %i[read_only workspace_write],
      cursor: %i[read_only workspace_write],
      omp: %i[read_only workspace_write],
      opencode: %i[read_only]
    }.freeze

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
        validate_required_attributes!(runner, [:kind], "runner")
        validate_option!(runner.kind, RUNNERS, "runner kind")
        validate_runner_options!(runner)
      end

      unless runners.map(&:name).include?(default_runner_name)
        raise ArgumentError, "Undefined default runner: #{default_runner_name.inspect}"
      end

      models.each do |model|
        validate_required_attributes!(model, REQUIRED_MODEL_ATTRIBUTES, "model")
        validate_option!(model.cli, CLIENTS, "CLI")
        validate_model_capabilities!(model)
      end

      unknown_runners = models.filter_map(&:runner).uniq - runners.map(&:name)
      unless unknown_runners.empty?
        raise ArgumentError, "Models reference undefined runners: #{unknown_runners.join(', ')}"
      end

      unknown_models = agents.map(&:model).compact.uniq - models.map(&:name)
      unless unknown_models.empty?
        raise ArgumentError, "Agents reference undefined models: #{unknown_models.join(', ')}"
      end

      unknown_dependencies = agents.flat_map(&:dependencies).compact.uniq - agents.map(&:name)
      unless unknown_dependencies.empty?
        raise ArgumentError, "Agents depend on undefined agents: #{unknown_dependencies.join(', ')}"
      end

      agents.each { |agent| validate_required_attributes!(agent, REQUIRED_AGENT_ATTRIBUTES, "agent") }
      validate_dependency_cycles!

      tasks.each { |task| validate_task!(task) }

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

    def validate_required_attributes!(definition, attributes, kind)
      attributes.each do |attribute|
        value = definition.public_send(attribute)
        next unless value.nil? || (value.respond_to?(:empty?) && value.empty?)

        raise ArgumentError, "#{kind.capitalize} #{definition.name} #{attribute} is required"
      end
    end

    def validate_runner_options!(runner)
      %i[poll_interval turn_timeout].each do |option|
        next unless runner.options.key?(option)

        value = runner.options.fetch(option)
        unless value.is_a?(Numeric) && value >= 0
          raise ArgumentError, "Runner #{runner.name} option #{option} must be non-negative"
        end
      end
    end

    def validate_model_capabilities!(model)
      cli = model.cli.to_sym
      unless THINKING_LEVELS_BY_CLIENT.fetch(cli).include?(model.thinking.to_sym)
        raise ArgumentError, "Model #{model.name} for #{cli} has unsupported thinking #{model.thinking.inspect}"
      end

      return if PERMISSIONS_BY_CLIENT.fetch(cli).include?(model.permissions.to_sym)

      raise ArgumentError, "Model #{model.name} for #{cli} has unsupported permissions #{model.permissions.inspect}"
    end

    def validate_task!(task)
      validate_required_attributes!(task, [:goal], "task")
      raise ArgumentError, "Task #{task.name} agents is required" if task.agents.empty?
      raise ArgumentError, "Task #{task.name} run is required" unless task.body
    end

    def validate_dependency_cycles!
      agents_by_name = agents.to_h { |agent| [agent.name, agent] }
      visited = {}
      active = []

      visit = lambda do |name|
        if (cycle_start = active.index(name))
          cycle = active[cycle_start..] + [name]
          raise ArgumentError, "Dependency cycle: #{cycle.join(' -> ')}"
        end
        return if visited[name]

        active << name
        agents_by_name.fetch(name).dependencies.each { |dependency| visit.call(dependency) }
        active.pop
        visited[name] = true
      end

      agents.each { |agent| visit.call(agent.name) }
    end

    class RunnerBuilder
      def initialize(name)
        @name = name
        @environment = {}
        @options = {}
      end

      def kind(value) = @kind = value
      def cwd(value) = @cwd = value
      def socket_path(value) = @socket_path = value
      def socket_password_env(value) = @socket_password_env = value
      def window(value) = @window = value
      def remote(value) = @remote = value
      def session(value) = @session = value
      def config_path(value) = @config_path = value
      def env(name, value) = @environment[name.to_s] = value
      def option(name, value) = @options[name.to_sym] = value

      def to_runner
        Runner.new(name: @name, kind: @kind, cwd: @cwd, socket_path: @socket_path,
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

      def result(type, &parser)
        @result_type = type.to_sym
        unless ResultParser::TYPES.include?(@result_type)
          raise ArgumentError, "Unknown result type #{type.inspect}; expected one of: #{ResultParser::TYPES.join(', ')}"
        end
        if %i[boolean json].include?(@result_type) && !parser
          raise ArgumentError, "Result type #{@result_type} requires a block"
        end
        if @result_type == :none && parser
          raise ArgumentError, "Result type none does not accept a block"
        end

        @result_parser = parser || (->(log) { log } if @result_type == :string)
      end

      def to_agent
        result_type = @result_type || :string
        parser = @result_parser
        parser ||= ->(log) { log } if result_type == :string

        Agent.new(name: @name, model: @model, goal: @goal,
                  instructions: @instructions, dependencies: @dependencies,
                  result_type: result_type, result_parser: parser)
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

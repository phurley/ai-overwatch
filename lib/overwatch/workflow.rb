# frozen_string_literal: true

module Overwatch
  Agent = Struct.new(:name, :runner, :model, :thinking, :level, :permissions,
                     :goal, :instructions, :dependencies, keyword_init: true)
  Task = Struct.new(:name, :goal, :agents, :instructions, :context,
                    :success_criteria, keyword_init: true)

  class Workflow
    RUNNERS = %i[cmux herdr].freeze
    MODELS = %i[claude codex cursor omp opencode].freeze

    attr_reader :agents, :tasks

    def self.build(&block)
      new.tap { |workflow| workflow.instance_eval(&block) }.validate!
    end

    def initialize
      @agents = []
      @tasks = []
    end

    def agent(name, runner: :cmux, model:, thinking: nil, level: nil, permissions: nil, &block)
      builder = AgentBuilder.new(name, runner, model, thinking, level, permissions)
      builder.instance_eval(&block) if block
      @agents << builder.to_agent
    end

    def task(name, &block)
      builder = TaskBuilder.new(name)
      builder.instance_eval(&block) if block
      @tasks << builder.to_task
    end

    def validate!
      duplicate_names = agents.map(&:name).tally.select { |_name, count| count > 1 }.keys
      raise ArgumentError, "Duplicate agent names: #{duplicate_names.join(', ')}" unless duplicate_names.empty?

      agents.each do |agent|
        validate_option!(agent.runner, RUNNERS, "runner")
        validate_option!(agent.model, MODELS, "model")
      end

      unknown_agents = tasks.flat_map(&:agents).uniq - agents.map(&:name)
      return self if unknown_agents.empty?

      raise ArgumentError, "Tasks reference undefined agents: #{unknown_agents.join(', ')}"
    end

    private

    def validate_option!(value, options, attribute)
      return if options.include?(value.to_sym)

      raise ArgumentError, "Unknown #{attribute} #{value.inspect}; expected one of: #{options.join(', ')}"
    end

    class AgentBuilder
      def initialize(name, runner, model, thinking, level, permissions)
        @name, @runner, @model = name, runner, model
        @thinking, @level, @permissions = thinking, level, permissions
        @dependencies = []
        @instructions = []
      end

      def goal(value) = @goal = value
      def instructions(*values) = @instructions.concat(values)
      alias instruction instructions
      def depends_on(*names) = @dependencies.concat(names)

      def to_agent
        Agent.new(name: @name, runner: @runner, model: @model, thinking: @thinking,
                  level: @level, permissions: @permissions, goal: @goal,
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
      def instructions(*values) = @instructions.concat(values)
      alias instruction instructions
      def context(*values) = @context.concat(values)
      def success_when(*values) = @success_criteria.concat(values)

      def to_task
        Task.new(name: @name, goal: @goal, agents: @agents, instructions: @instructions,
                 context: @context, success_criteria: @success_criteria)
      end
    end
  end
end

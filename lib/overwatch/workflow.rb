# frozen_string_literal: true

module Overwatch
  Agent = Data.define(:name, :model, :goal, :dependencies)

  class Workflow
    attr_reader :agents

    def self.build(&block)
      new.tap { |workflow| workflow.instance_eval(&block) }
    end

    def initialize
      @agents = []
    end

    def agent(name, model:, &block)
      builder = AgentBuilder.new(name, model)
      builder.instance_eval(&block) if block
      @agents << builder.to_agent
    end

    class AgentBuilder
      def initialize(name, model)
        @name = name
        @model = model
        @dependencies = []
      end

      def goal(value)
        @goal = value
      end

      def depends_on(*names)
        @dependencies.concat(names)
      end

      def to_agent
        Agent.new(@name, @model, @goal, @dependencies)
      end
    end
  end
end

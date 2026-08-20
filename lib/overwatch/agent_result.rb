# frozen_string_literal: true

module Overwatch
  # The successfully parsed semantic value together with the immutable details
  # needed to trace it back to a particular runner turn.
  class AgentResult
    attr_reader :value, :raw_log, :status, :agent, :runner, :session_id, :turn_id,
                :started_at, :finished_at, :metadata

    def initialize(value:, raw_log:, status:, agent:, runner:, session_id:, turn_id:,
                   started_at:, finished_at:, metadata:)
      @value = value
      @raw_log = raw_log
      @status = status
      @agent = agent
      @runner = runner
      @session_id = session_id
      @turn_id = turn_id
      @started_at = started_at
      @finished_at = finished_at
      @metadata = immutable_copy(metadata)
      freeze
    end

    def duration
      finished_at - started_at
    end

    private

    def immutable_copy(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, item), copy|
          copy[immutable_copy(key)] = immutable_copy(item)
        end.freeze
      when Array
        value.map { |item| immutable_copy(item) }.freeze
      when String
        value.dup.freeze
      else
        value.freeze
      end
    end
  end
end

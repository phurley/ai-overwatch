# frozen_string_literal: true

require "json"

module Overwatch
  # Raised when an agent completed successfully but its declared semantic result
  # could not be derived from the captured output.
  class ResultParseError < StandardError; end

  # Converts a complete runner log into the value declared by an agent's result
  # contract.  This deliberately has no knowledge of runners: callers hand it
  # the exact, unmodified text they captured.
  class ResultParser
    TYPES = %i[boolean json string none].freeze

    def initialize(type:, parser:, agent:)
      @type = type.to_sym
      @parser = parser
      @agent = agent
    end

    def call(log)
      return nil if @type == :none

      value = invoke_parser(log)
      coerce(value)
    rescue ResultParseError
      raise
    rescue StandardError => error
      raise ResultParseError, "Could not parse result for agent #{@agent} as #{@type}: #{error.message}"
    end

    private

    def invoke_parser(log)
      return log if @parser.nil? && @type == :string

      @parser.call(log)
    end

    def coerce(value)
      case @type
      when :boolean
        return value if value == true || value == false || value.nil?

        invalid_value!("expected true, false, or nil")
      when :json
        return nil if value.nil?
        return JSON.parse(value) if value.is_a?(String)
        return value if json_compatible?(value)

        invalid_value!("expected a JSON string or JSON-compatible Ruby value")
      when :string
        return value if value.is_a?(String) || value.nil?

        invalid_value!("expected a String or nil")
      else
        invalid_value!("unknown result type")
      end
    rescue JSON::ParserError => error
      raise ResultParseError, "Could not parse result for agent #{@agent} as json: #{error.message}"
    end

    def json_compatible?(value)
      case value
      when nil, true, false, String, Integer
        true
      when Float
        value.finite?
      when Array
        value.all? { |entry| json_compatible?(entry) }
      when Hash
        value.all? { |key, entry| key.is_a?(String) && json_compatible?(entry) }
      else
        false
      end
    end

    def invalid_value!(detail)
      raise ResultParseError, "Could not parse result for agent #{@agent} as #{@type}: #{detail}"
    end
  end
end

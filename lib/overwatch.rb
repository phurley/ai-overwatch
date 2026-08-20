# frozen_string_literal: true

require_relative "overwatch/version"
require_relative "overwatch/workflow"

module Overwatch
  def self.define(&block)
    Workflow.build(&block)
  end
end

# frozen_string_literal: true

require_relative "overwatch/version"
require_relative "overwatch/result_parser"
require_relative "overwatch/agent_result"
require_relative "overwatch/workflow"
require_relative "overwatch/clients"
require_relative "overwatch/runners"
require_relative "overwatch/async"
require_relative "overwatch/dispatcher"
require_relative "overwatch/task_runtime"
require_relative "overwatch/cli"

module Overwatch
  def self.define(&block)
    Workflow.build(&block)
  end
end

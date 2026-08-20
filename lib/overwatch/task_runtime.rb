# frozen_string_literal: true

module Overwatch
  # Raised when a verifier returns something other than an exact boolean value.
  class VerificationError < StandardError; end unless const_defined?(:VerificationError)

  # Runs the procedural portion of a task.  The task itself has its own thread;
  # agent turns are delegated to the supplied dispatcher and are serialised only
  # per agent (not per task).
  class TaskRuntime
    def initialize(workflow, dispatcher:, output: $stdout)
      @workflow = workflow
      @dispatcher = dispatcher
      @output = output
      @queues = Hash.new { |hash, agent| hash[agent] = [] }
      @running = {}
      @queue_lock = Mutex.new
      @shutdown = false
      @executions = []
    end

    def run(name)
      run_async(name).await
    end

    def run_async(name)
      raise ShutdownError, "Task runtime has been shut down" if shut_down?
      task = @workflow.tasks.find { |candidate| candidate.name == name }
      raise ArgumentError, "Unknown task: #{name}" unless task

      execution = Awaitable.new
      @queue_lock.synchronize { @executions << execution }
      execution.on_complete { @queue_lock.synchronize { @executions.delete(execution) } }
      ready = Queue.new
      context = TaskContext.new(self, task, ready)

      Thread.new do
        begin
          execution.resolve(context.instance_exec(&task.body))
        rescue StandardError => error
          execution.reject(error)
        ensure
          context.ready!
        end
      end

      # A task that starts an eager operation has created it before run_async
      # returns. This makes callers able to retain and inspect that operation
      # without a scheduling race, while an await still happens off-thread.
      ready.pop
      execution
    end

    def shutdown(reason = nil)
      executions, queued = @queue_lock.synchronize do
        return false if @shutdown

        @shutdown = true
        queued_operations = @queues.values.flat_map do |items|
          items.map { |_payload, operation| operation }
        end
        @queues.clear
        [@executions.dup, queued_operations]
      end
      begin
        @dispatcher.shutdown if @dispatcher.respond_to?(:shutdown)
      rescue StandardError
        # Runtime-owned operations still need to settle even when one runner
        # cannot be shut down cleanly.
        nil
      end
      queued.each { |operation| operation.cancel(reason || "shutdown") if operation.pending? }
      executions.each { |execution| execution.cancel(reason || "shutdown") if execution.pending? }
      true
    end

    def dispatch(task, agent_name, request)
      agent = agent_for(task, agent_name)
      operation = Awaitable.new
      if shut_down?
        operation.cancel("shutdown")
        return operation
      end
      payload = {
        agent: agent.name, goal: agent.goal, instructions: agent.instructions,
        task: task.name, task_goal: task.goal, task_instructions: task.instructions,
        context: task.context, success_criteria: task.success_criteria
      }.merge(request)

      @queue_lock.synchronize do
        if @shutdown
          operation.cancel("shutdown")
          return operation
        end
        @queues[agent.name] << [payload, operation]
        start_next_locked(agent.name) unless @running[agent.name]
      end
      operation
    end

    def keyword(task, agents, request)
      agents.each { |agent_name| agent_for(task, agent_name) }
      @dispatcher.keyword(**request.merge(agents: agents))
    end

    def log(message)
      @output.puts(message)
    end

    private

    def shut_down?
      @queue_lock.synchronize { @shutdown }
    end

    def agent_for(task, name)
      agent = @workflow.agents.find { |candidate| candidate.name == name }
      unless agent && task.agents.include?(name)
        raise ArgumentError, "Agent not assigned to task: #{name}"
      end

      agent
    end

    def start_next_locked(agent_name)
      return if @shutdown

      item = @queues[agent_name].shift
      return unless item

      @running[agent_name] = true
      payload, result = item
      begin
        source = @dispatcher.dispatch(**payload)
        source.on_complete do |completion|
          settle(result, completion)
          @queue_lock.synchronize do
            @running.delete(agent_name)
            start_next_locked(agent_name)
          end
        end
      rescue StandardError => error
        result.reject(error)
        @running.delete(agent_name)
        start_next_locked(agent_name)
      end
    end

    def settle(result, completion)
      case completion.status
      when :succeeded then result.resolve(completion.value)
      when :failed then result.reject(completion.error)
      when :cancelled then result.cancel(completion.error || "cancelled")
      else result.reject(RuntimeError.new("Unknown completion status: #{completion.status.inspect}"))
      end
      # Give the task waiting on the completion an opportunity to issue its
      # next eager operation before the dispatcher caller continues.
      Thread.pass
    end
  end

  class TaskContext
    def initialize(runtime, task, ready)
      @runtime = runtime
      @task = task
      @ready = ready
      @ready_sent = false
    end

    def dispatch(agent, **request)
      operation = @runtime.send(:dispatch, @task, agent, request)
      ready!
      operation
    end

    def verify(agent, **request)
      dispatch(agent, **request.merge(response: :boolean)).map do |value|
        boolean!(value.is_a?(AgentResult) ? value.value : value)
      end
    end

    def keyword(*agents, pattern:, match: :any)
      unless %i[any all].include?(match)
        raise ArgumentError, "Unknown keyword match mode: #{match.inspect}"
      end

      operation = @runtime.send(:keyword, @task, agents, pattern: pattern, match: match)
      ready!
      operation
    end

    def await(operation, timeout: nil)
      ready!
      operation.await(timeout: timeout)
    end

    def all(*operations)
      ready!
      Async.all(*operations)
    end

    def any(*operations)
      ready!
      Async.any(*operations)
    end

    def settled(*operations)
      ready!
      Async.settled(*operations)
    end

    def after(seconds)
      ready!
      Async.after(seconds)
    end

    def at(time)
      ready!
      Async.at(time)
    end

    def on_complete(operation, &block)
      raise ArgumentError, "on_complete requires a block" unless block

      ready!
      operation.on_complete(&block)
      operation
    end

    def log(message)
      @runtime.log(message)
      nil
    end

    def ready!
      return if @ready_sent

      @ready_sent = true
      @ready << true
    end

    private

    def boolean!(value)
      return value if value == true || value == false
      return true if value.is_a?(String) && value.strip == "true"
      return false if value.is_a?(String) && value.strip == "false"

      raise VerificationError, "Verification response must be an exact boolean"
    end
  end
end

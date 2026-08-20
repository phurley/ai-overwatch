# frozen_string_literal: true

module Overwatch
  class ShutdownError < StandardError; end unless const_defined?(:ShutdownError)
  # Owns the long-lived runner session for each agent and translates a turn
  # into the typed result exposed to task code.
  class Dispatcher
    def initialize(workflow, runner_factory: nil, cwd: Dir.pwd, shell: nil)
      @workflow = workflow
      @cwd = cwd
      @shell = shell
      @runner_factory = runner_factory || ->(config) { Runners.build(config, shell: @shell) }
      @sessions = {}
      @mutex = Mutex.new
      @agent_locks = Hash.new { |locks, name| locks[name] = Mutex.new }
      @shutdown = false
      @keyword_controls = []
    end

    def dispatch(agent:, prompt:, input: nil, response: nil, timeout: nil, **task_details)
      raise ShutdownError, "Dispatcher has been shut down" if shut_down?
      if timeout && (!timeout.is_a?(Numeric) || timeout.negative?)
        raise ArgumentError, "dispatch timeout must be a non-negative number"
      end

      definition = agent_definition(agent)
      operation = Awaitable.new
      Thread.new do
        begin
          agent_lock(definition.name).synchronize do
            state = session_for(definition)
            begin
              text = Clients.prompt(definition, prompt: prompt, input: input, level: state[:model].level, **task_details)
              deadline = timeout.nil? ? turn_timeout(state.fetch(:config)) : timeout
              turn = state.fetch(:runner).prompt(state.fetch(:session), text, timeout: deadline)
              output = state.fetch(:runner).wait(turn, timeout: deadline)
            rescue TimeoutError, RunnerError
              discard_session(definition.name, state)
              raise
            end
            settle_turn(operation, definition, state, turn, output, response)
          end
        rescue StandardError => error
          operation.reject(error)
        end
      end
      operation
    end

    def keyword(agents:, pattern:, match: :any)
      raise ShutdownError, "Dispatcher has been shut down" if shut_down?
      raise ArgumentError, "Unknown keyword match mode: #{match.inspect}" unless %i[any all].include?(match)

      states = agents.map { |name| [name, existing_session_for(name)] }
      missing = states.find { |_name, state| state.nil? }
      return Awaitable.rejected(RunnerError.new("Agent #{missing.first} has not been started")) if missing

      operation = Awaitable.new
      lock = Mutex.new
      events = {}
      subscriptions = []
      workers = []
      ready = false
      resolved = false
      deferred_completion = nil
      control = { operation: operation, subscriptions: subscriptions, workers: workers }
      states.each do |name, state|
        subscription = state.fetch(:runner).subscribe(state.fetch(:session), pattern: pattern) do |event = nil, **attributes|
          event = attributes if event.nil?
          normalized = event.respond_to?(:to_h) ? event.to_h : event
          normalized = normalized.merge(agent: name) unless normalized.key?(:agent)
          completion = lock.synchronize do
            next if resolved
            if match == :any
              candidate = normalized
            else
              events[name] = normalized
              candidate = events.length == states.length ? events.values : nil
            end
            next unless candidate

            if ready
              resolved = true
              candidate
            else
              deferred_completion ||= candidate
              nil
            end
          end
          finish_keyword(operation, subscriptions, workers, completion) if completion
        end
        subscriptions << subscription
      end
      register_keyword_control(control)
      completion = lock.synchronize do
        ready = true
        if deferred_completion
          resolved = true
          deferred_completion
        end
      end
      finish_keyword(operation, subscriptions, workers, completion) if completion
      unless operation.completion
        states.zip(subscriptions).each do |(_name, state), subscription|
          break if operation.completion
          next unless subscription.respond_to?(:poll)

          worker = Thread.new do
            begin
              until operation.completion || shut_down?
                subscription.poll
                sleep keyword_poll_interval(state[:config])
              end
            rescue StandardError => error
              operation.reject(error)
            end
          end
          workers << worker
        end
      end
      operation.on_complete do
        subscriptions.each { |subscription| cancel_subscription(subscription) }
        workers.each { |worker| worker.wakeup if worker.alive? }
        unregister_keyword_control(control)
      end
      operation
    rescue StandardError => error
      Awaitable.rejected(error)
    end

    def shutdown
      states, controls = @mutex.synchronize do
        return false if @shutdown

        @shutdown = true
        [@sessions.values, @keyword_controls.dup]
      end
      controls.each do |control|
        control[:subscriptions].each { |subscription| cancel_subscription(subscription) }
        control[:operation].cancel("dispatcher shutdown") if control[:operation].pending?
        control[:workers].each { |worker| worker.wakeup if worker.alive? }
      end
      states.each do |state|
        begin
          state[:runner].stop(state[:session])
        rescue StandardError
          # Shutdown is a best-effort fan-out: one broken runner must not
          # prevent the other live sessions from being stopped.
          nil
        end
      end
      true
    end

    private

    def shut_down?
      @mutex.synchronize { @shutdown }
    end

    def agent_definition(name)
      @workflow.agents.find { |candidate| candidate.name == name } ||
        raise(ArgumentError, "Unknown agent: #{name}")
    end

    def existing_session_for(name)
      @mutex.synchronize { @sessions[name] }
    end

    def agent_lock(name)
      @mutex.synchronize { @agent_locks[name] }
    end

    def session_for(agent)
      @mutex.synchronize do
        raise ShutdownError, "Dispatcher has been shut down" if @shutdown
        return @sessions[agent.name] if @sessions.key?(agent.name)

        model = @workflow.models.find { |candidate| candidate.name == agent.model } ||
          raise(ArgumentError, "Unknown model for agent #{agent.name}: #{agent.model}")
        config = @workflow.runner_for(model) || raise(ArgumentError, "No runner for agent #{agent.name}")
        runner = @runner_factory.call(config)
        session = runner.launch(
          agent_name: agent.name, cli: model.cli, command: Clients.command(model),
          cwd: config.cwd || @cwd
        )
        @sessions[agent.name] = { runner: runner, session: session, config: config, model: model }
      end
    end

    def turn_timeout(config)
      config.options && config.options[:turn_timeout]
    end

    # A timeout or runner-level command failure leaves the terminal's state
    # ambiguous. Remove it before attempting cleanup so a later turn gets a
    # fresh session even if stopping this one also fails.
    def discard_session(name, state)
      removed = @mutex.synchronize do
        next unless @sessions[name].equal?(state)

        @sessions.delete(name)
      end
      return unless removed

      begin
        state[:runner].stop(state[:session])
      rescue StandardError
        nil
      end
    end

    def keyword_poll_interval(config)
      interval = config.options && config.options[:poll_interval]
      interval = 0.05 if interval.nil?
      [[interval.to_f, 0.001].max, 0.25].min
    end

    def register_keyword_control(control)
      @mutex.synchronize { @keyword_controls << control }
    end

    def unregister_keyword_control(control)
      @mutex.synchronize { @keyword_controls.delete(control) }
    end

    def cancel_subscription(subscription)
      if subscription.respond_to?(:cancel)
        subscription.cancel
      elsif subscription.respond_to?(:cancelled=)
        subscription.cancelled = true
      end
    end

    def finish_keyword(operation, subscriptions, workers, completion)
      subscriptions.each { |subscription| cancel_subscription(subscription) }
      workers.each { |worker| worker.wakeup if worker.alive? }
      operation.resolve(completion)
    end

    def settle_turn(operation, agent, state, turn, output, response)
      case output.status.to_sym
      when :succeeded
        parser = if response
                   ResultParser.new(
                     type: response,
                     parser: (response == :boolean ? ->(log) { log.strip == "true" ? true : (log.strip == "false" ? false : log) } : nil),
                     agent: agent.name
                   )
                 else
                   ResultParser.new(type: agent.result_type, parser: agent.result_parser, agent: agent.name)
                 end
        value = parser.call(output.log)
        operation.resolve(AgentResult.new(
          value: value, raw_log: output.log, status: :succeeded, agent: agent.name,
          runner: state[:config].name, session_id: session_id(state[:session]), turn_id: turn.id,
          started_at: output.started_at, finished_at: output.finished_at, metadata: output.metadata || {}
        ))
      when :blocked
        operation.reject(runner_failure(RunnerBlockedError, agent, state, output))
      else
        operation.reject(runner_failure(RunnerError, agent, state, output))
      end
    rescue StandardError => error
      operation.reject(error)
    end

    def session_id(session)
      return session.id if session.respond_to?(:id) && session.id
      return session.workspace if session.respond_to?(:workspace) && session.workspace

      session.pane_id
    end

    def runner_failure(klass, agent, state, output)
      metadata = output.metadata || {}
      status = metadata["exit_status"] || metadata[:exit_status] || output.status
      message = "Agent #{agent.name} on runner #{state[:config].name} failed (#{status}): #{output.log}"
      begin
        klass.new(message, log: output.log, agent: agent.name, runner: state[:config].name, metadata: metadata)
      rescue ArgumentError
        error = klass.new(message)
        error.instance_variable_set(:@log, output.log)
        error
      end
    end
  end
end

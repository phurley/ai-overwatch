# frozen_string_literal: true

module Overwatch
  # Raised by a waiter whose deadline expires.  It deliberately does not change
  # the state of the operation being awaited.
  class TimeoutError < StandardError; end

  class CancelledError < StandardError
    attr_reader :reason

    def initialize(reason = nil)
      @reason = reason
      super(reason.nil? ? "Operation cancelled" : "Operation cancelled: #{reason}")
    end
  end

  # The immutable description passed to completion observers and returned from
  # Async.any.
  Completion = Struct.new(:source, :status, :value, :error, keyword_init: true)

  # A small, thread-safe promise used by dispatchers and task execution alike.
  class Awaitable
    @id_mutex = Mutex.new
    @next_id = 0

    class << self
      def resolved(value = nil)
        new.tap { |operation| operation.resolve(value) }
      end

      def rejected(error)
        new.tap { |operation| operation.reject(error) }
      end

      def cancelled(reason = nil)
        new.tap { |operation| operation.cancel(reason) }
      end

      private

      def next_id
        @id_mutex.synchronize { @next_id += 1 }
      end
    end

    attr_reader :id, :completion

    def initialize
      @id = self.class.send(:next_id)
      @mutex = Mutex.new
      @condition = ConditionVariable.new
      @observers = []
    end

    def resolve(value = nil)
      complete(:succeeded, value: value)
    end

    def reject(error)
      raise ArgumentError, "rejection must be an exception" unless error.is_a?(Exception)

      complete(:failed, error: error)
    end

    def cancel(reason = nil)
      complete(:cancelled, error: CancelledError.new(reason))
    end

    def pending? = status.nil?
    def succeeded? = status == :succeeded
    def failed? = status == :failed
    def cancelled? = status == :cancelled

    def status
      @mutex.synchronize { @completion&.status }
    end

    # Blocks the calling thread until the operation completes.  A timeout only
    # expires this wait; the operation remains usable by other waiters.
    def await(timeout: nil)
      raise ArgumentError, "timeout must be non-negative" if timeout && timeout.negative?

      completion = @mutex.synchronize do
        if @completion.nil?
          deadline = timeout && monotonic_time + timeout
          while @completion.nil?
            remaining = deadline && deadline - monotonic_time
            break if remaining && remaining <= 0

            @condition.wait(@mutex, remaining)
          end
        end
        @completion
      end

      raise TimeoutError, "Timed out waiting for operation" unless completion

      case completion.status
      when :succeeded then completion.value
      when :failed, :cancelled then raise completion.error
      else raise "Unknown completion status: #{completion.status.inspect}"
      end
    end

    # Registers a once-only observer.  It returns self to make the operation
    # convenient to pass through APIs that install instrumentation.
    def on_complete(&observer)
      raise ArgumentError, "an observer block is required" unless observer

      completion = @mutex.synchronize do
        if @completion
          @completion
        else
          @observers << observer
          nil
        end
      end
      schedule_observer(observer, completion) if completion
      self
    end

    def map(&block)
      raise ArgumentError, "a mapping block is required" unless block

      mapped = self.class.new
      on_complete do |source_completion|
        case source_completion.status
        when :succeeded
          begin
            mapped.resolve(block.call(source_completion.value))
          rescue Exception => error # preserve errors raised by task code
            mapped.reject(error)
          end
        when :failed
          mapped.reject(source_completion.error)
        when :cancelled
          mapped.cancel(source_completion.error.reason)
        end
      end
      mapped
    end

    private

    def complete(status, value: nil, error: nil)
      observers = @mutex.synchronize do
        return false if @completion

        @completion = Completion.new(source: self, status: status, value: value, error: error).freeze
        queued = @observers
        @observers = []
        @condition.broadcast
        queued
      end
      observers.each { |observer| schedule_observer(observer, @completion) }
      true
    end

    # Completion is observable immediately, but observers run in a separate
    # scheduler thread so a producer is never held up by callback work.
    def schedule_observer(observer, completion)
      Thread.new { invoke_observer(observer, completion) }
    end

    # Callback failures must not rewrite the source operation's completion.
    def invoke_observer(observer, completion)
      observer.call(completion)
    rescue Exception
      nil
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end

  module Async
    module_function

    def all(*operations)
      return Awaitable.resolved([]) if operations.empty?

      result = Awaitable.new
      values = Array.new(operations.length)
      remaining = operations.length
      lock = Mutex.new
      finished = false

      operations.each_with_index do |operation, index|
        operation.on_complete do |completion|
          outcome = lock.synchronize do
            next if finished

            case completion.status
            when :succeeded
              values[index] = completion.value
              remaining -= 1
              if remaining.zero?
                finished = true
                [:resolve, values]
              end
            when :failed
              finished = true
              [:reject, completion.error]
            when :cancelled
              finished = true
              [:cancel, completion.error.reason]
            end
          end
          next unless outcome

          method, argument = outcome
          result.public_send(method, argument)
        end
      end
      result
    end

    def any(*operations)
      return Awaitable.rejected(ArgumentError.new("any requires at least one operation")) if operations.empty?

      result = Awaitable.new
      operations.each do |operation|
        operation.on_complete { |completion| result.resolve(completion) }
      end
      result
    end

    # Waits for every input to reach any terminal state. Unlike `all`, failures
    # and cancellations are collected as Completion values rather than causing
    # the combined operation to fail fast.
    def settled(*operations)
      return Awaitable.resolved([]) if operations.empty?

      result = Awaitable.new
      completions = Array.new(operations.length)
      remaining = operations.length
      lock = Mutex.new

      operations.each_with_index do |operation, index|
        operation.on_complete do |completion|
          values = lock.synchronize do
            completions[index] = completion
            remaining -= 1
            completions.dup if remaining.zero?
          end
          result.resolve(values) if values
        end
      end
      result
    end

    def after(seconds)
      raise ArgumentError, "duration must be non-negative" if seconds.negative?

      operation = Awaitable.new
      Thread.new do
        sleep seconds
        operation.resolve(Time.now)
      end
      operation
    end

    def at(time)
      raise ArgumentError, "time must be a Time" unless time.is_a?(Time)

      delay = [time - Time.now, 0].max
      operation = after(delay)
      operation.map { time }
    end
  end
end

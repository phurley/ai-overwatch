# frozen_string_literal: true

require "spec_helper"

RSpec.describe Overwatch::Awaitable do
  describe "terminal state" do
    it "resolves once and exposes a successful completion" do
      operation = described_class.new

      expect(operation.resolve("answer")).to be(true)
      expect(operation.resolve("ignored")).to be(false)
      expect(operation).to be_succeeded
      expect(operation.await).to eq("answer")
      expect(operation.completion).to have_attributes(
        source: operation, status: :succeeded, value: "answer", error: nil
      )
    end

    it "re-raises a rejection at the await point" do
      operation = described_class.new
      failure = ArgumentError.new("bad result")

      operation.reject(failure)

      expect { operation.await }.to raise_error(failure)
      expect(operation).to be_failed
    end

    it "raises a cancellation carrying its reason" do
      operation = described_class.new
      operation.cancel("workflow stopped")

      expect { operation.await }.to raise_error(Overwatch::CancelledError, /workflow stopped/)
      expect(operation).to be_cancelled
    end

    it "times out a waiter without completing the underlying operation" do
      operation = described_class.new

      expect { operation.await(timeout: 0.01) }.to raise_error(Overwatch::TimeoutError)
      expect(operation).to be_pending
    end
  end

  describe "completion observers" do
    it "calls each observer once when the operation completes" do
      operation = described_class.new
      completions = Queue.new

      operation.on_complete { |completion| completions << completion }
      operation.resolve(42)

      expect(completions.pop).to have_attributes(status: :succeeded, value: 42)
      expect(completions).to be_empty
    end

    it "calls observers registered after completion" do
      operation = described_class.resolved(42)
      completions = Queue.new

      operation.on_complete { |completion| completions << completion }

      expect(completions.pop).to have_attributes(status: :succeeded, value: 42)
    end

    it "schedules observers instead of invoking them inline" do
      operation = described_class.new
      callback_threads = Queue.new
      resolving_thread = Thread.current

      operation.on_complete { callback_threads << Thread.current }
      operation.resolve(42)

      expect(callback_threads.pop).not_to equal(resolving_thread)
    end
  end

  describe "transformation" do
    it "maps a successful value without changing the source" do
      source = described_class.new
      mapped = source.map { |value| value * 2 }

      source.resolve(21)

      expect(mapped.await).to eq(42)
      expect(source.await).to eq(21)
    end

    it "propagates source and transformation failures" do
      source_failure = described_class.rejected(ArgumentError.new("source"))
      mapped_source = source_failure.map(&:to_s)
      mapped_block = described_class.resolved(1).map { raise "mapping" }

      expect { mapped_source.await }.to raise_error(ArgumentError, "source")
      expect { mapped_block.await }.to raise_error(RuntimeError, "mapping")
    end
  end
end

RSpec.describe Overwatch::Async do
  it "all preserves input order even when operations finish out of order" do
    first = Overwatch::Awaitable.new
    second = Overwatch::Awaitable.new
    combined = described_class.all(first, second)

    second.resolve(2)
    first.resolve(1)

    expect(combined.await).to eq([1, 2])
  end

  it "all fails fast without cancelling unfinished inputs" do
    unfinished = Overwatch::Awaitable.new
    failed = Overwatch::Awaitable.rejected(ArgumentError.new("nope"))

    expect { described_class.all(unfinished, failed).await }.to raise_error(ArgumentError, "nope")
    expect(unfinished).to be_pending
  end

  it "all resolves an empty input to an empty array" do
    expect(described_class.all.await).to eq([])
  end

  it "any identifies the first terminal source without cancelling losers" do
    winner = Overwatch::Awaitable.new
    loser = Overwatch::Awaitable.new
    race = described_class.any(winner, loser)

    winner.resolve("ready")

    expect(race.await).to have_attributes(
      source: winner, status: :succeeded, value: "ready", error: nil
    )
    expect(loser).to be_pending
  end

  it "rejects an empty any composition" do
    expect { described_class.any.await }.to raise_error(ArgumentError, /at least one/)
  end

  it "settled waits for every terminal state and preserves input order without failing fast" do
    succeeded = Overwatch::Awaitable.new
    failed = Overwatch::Awaitable.new
    cancelled = Overwatch::Awaitable.new
    combined = described_class.settled(succeeded, failed, cancelled)

    failed.reject(ArgumentError.new("bad"))
    succeeded.resolve("good")
    expect(combined).to be_pending
    cancelled.cancel("stopped")

    expect(combined.await.map(&:status)).to eq(%i[succeeded failed cancelled])
    expect(combined.await.fetch(0).value).to eq("good")
    expect(combined.await.fetch(1).error).to be_a(ArgumentError)
  end

  it "settled resolves an empty input to an empty array" do
    expect(described_class.settled.await).to eq([])
  end

  it "creates duration and wall-clock awaitables" do
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    described_class.after(0.01).await
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start

    expect(elapsed).to be >= 0.005
    expect(described_class.at(Time.now - 1).await).to be_a(Time)
  end
end

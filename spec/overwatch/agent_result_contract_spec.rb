# frozen_string_literal: true

require "spec_helper"

RSpec.describe "agent result parsing contract" do
  def build_agent(type = :string, &parser)
    workflow = Overwatch.define do
      runner :local do
        kind :cmux
      end

      model :standard do
        cli :codex
        model "gpt-5"
        thinking :high
        level :senior
        permissions :read_only
      end

      agent :worker do
        model :standard
        goal "Complete the assigned turn"
        result(type, &parser)
      end
    end

    workflow.agents.fetch(0)
  end

  describe "the agent DSL" do
    it "stores the declared result type and parser on the agent" do
      parser = ->(log) { log.include?("APPROVED") }
      agent = build_agent(:boolean, &parser)

      expect(agent.result_type).to eq(:boolean)
      expect(agent.result_parser).to equal(parser)
    end

    it "defaults an agent without a result declaration to the complete log as a string" do
      workflow = Overwatch.define do
        runner(:local) { kind :cmux }
        model(:standard) do
          cli :codex
          model "gpt-5"
          thinking :high
          level :senior
          permissions :read_only
        end
        agent(:worker) do
          model :standard
          goal "Work"
        end
      end

      agent = workflow.agents.fetch(0)
      expect(agent.result_type).to eq(:string)
      expect(agent.result_parser.call("complete log\n")).to eq("complete log\n")
    end

    it "accepts boolean, json, string, and none result declarations" do
      %i[boolean json string].each do |type|
        expect { build_agent(type) { |log| log } }.not_to raise_error
      end
      expect { build_agent(:none) }.not_to raise_error
    end

    it "requires a parser for boolean and json but permits string to use the identity parser" do
      expect { build_agent(:boolean) }.to raise_error(ArgumentError, /boolean.*block/i)
      expect { build_agent(:json) }.to raise_error(ArgumentError, /json.*block/i)

      expect { build_agent(:string) }.not_to raise_error
    end

    it "rejects an unknown result type while loading the workflow" do
      expect { build_agent(:xml) { |log| log } }
        .to raise_error(ArgumentError, /result type.*xml.*boolean.*json.*string.*none/i)
    end

    it "rejects a parser block for none because its return value is intentionally discarded" do
      expect { build_agent(:none) { |_log| "accidental value" } }
        .to raise_error(ArgumentError, /none.*block/i)
    end
  end

  describe "Overwatch::ResultParser" do
    def parse(type, log, parser = nil)
      Overwatch::ResultParser.new(type: type, parser: parser, agent: :worker).call(log)
    end

    it "passes the complete, unmodified captured log to the parser exactly once" do
      calls = []
      parser = lambda do |log|
        calls << log
        log.include?("APPROVED")
      end
      raw_log = "booting\nanalysis\nAPPROVED\n"

      expect(parse(:boolean, raw_log, parser)).to be(true)
      expect(calls).to eq([raw_log])
    end

    it "accepts only true, false, or nil from a boolean parser" do
      expect(parse(:boolean, "yes", ->(_log) { true })).to be(true)
      expect(parse(:boolean, "no", ->(_log) { false })).to be(false)
      expect(parse(:boolean, "blocked", ->(_log) {})).to be_nil

      expect { parse(:boolean, "yes", ->(_log) { "true" }) }
        .to raise_error(Overwatch::ResultParseError, /worker.*boolean/i)
    end

    it "parses a JSON string into Ruby hashes and arrays with string keys" do
      value = parse(:json, "RESULT={...}", ->(_log) { '{"answer":42,"items":[1,2]}' })

      expect(value).to eq("answer" => 42, "items" => [1, 2])
    end

    it "accepts an already parsed JSON-compatible Ruby object" do
      object = { "answer" => true, "nested" => [1, nil, "two"] }

      expect(parse(:json, "ignored", ->(_log) { object })).to equal(object)
    end

    it "allows nil from a JSON parser to represent no semantic result" do
      expect(parse(:json, "BLOCKED", ->(_log) {})).to be_nil
    end

    it "rejects malformed JSON and Ruby objects that cannot be represented as JSON" do
      expect { parse(:json, "bad", ->(_log) { "{not-json" }) }
        .to raise_error(Overwatch::ResultParseError, /worker.*json/i)
      expect { parse(:json, "bad", ->(_log) { Object.new }) }
        .to raise_error(Overwatch::ResultParseError, /worker.*json/i)
    end

    it "accepts only a String or nil from a string parser without stripping it" do
      expect(parse(:string, "log", ->(_log) { " final answer \n" })).to eq(" final answer \n")
      expect(parse(:string, "log", ->(_log) {})).to be_nil
      expect { parse(:string, "log", ->(_log) { 42 }) }
        .to raise_error(Overwatch::ResultParseError, /worker.*string/i)
    end

    it "always returns nil for none without requiring a parser" do
      expect(parse(:none, "arbitrary output", nil)).to be_nil
    end

    it "wraps parser exceptions with the agent identity and preserves the cause" do
      parser = ->(_log) { raise KeyError, "missing RESULT marker" }

      expect { parse(:string, "sensitive log", parser) }
        .to raise_error(Overwatch::ResultParseError, /worker.*missing RESULT marker/) { |error|
          expect(error.cause).to be_a(KeyError)
          expect(error.message).not_to include("sensitive log")
        }
    end
  end

  describe "Overwatch::AgentResult" do
    it "exposes the typed value and immutable execution metadata" do
      started_at = Time.utc(2026, 8, 20, 12, 0, 0)
      finished_at = started_at + 2.5
      result = Overwatch::AgentResult.new(
        value: { "answer" => 42 }, raw_log: "RESULT={\"answer\":42}\n",
        status: :succeeded, agent: :worker, runner: :desktop,
        session_id: "workspace:3", turn_id: "turn:7",
        started_at: started_at, finished_at: finished_at,
        metadata: { "client" => "codex" }
      )

      expect(result).to have_attributes(
        value: { "answer" => 42 }, status: :succeeded, agent: :worker,
        runner: :desktop, session_id: "workspace:3", turn_id: "turn:7",
        duration: 2.5
      )
      expect(result).to be_frozen
      expect(result.metadata).to be_frozen
    end

    it "permits nil as the semantic value without confusing it with infrastructure failure" do
      result = Overwatch::AgentResult.new(
        value: nil, raw_log: "No semantic result\n", status: :succeeded,
        agent: :worker, runner: :desktop, session_id: "w:1", turn_id: "t:1",
        started_at: Time.now, finished_at: Time.now, metadata: {}
      )

      expect(result.value).to be_nil
      expect(result.status).to eq(:succeeded)
    end
  end
end

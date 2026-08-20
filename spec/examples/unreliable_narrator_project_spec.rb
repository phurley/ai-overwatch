# frozen_string_literal: true

require "spec_helper"
require_relative "../../examples/unreliable_narrator_project"

RSpec.describe UnreliableNarratorExample::GitHubProject do
  CommandStatus = Struct.new(:ok) do
    def success? = ok
  end

  it "collects and filters the project queue with exactly one gh call" do
    calls = []
    raw = JSON.generate(
      "items" => [
        {
          "id" => "item-1", "status" => "Backlog", "labels" => ["bug"],
          "content" => {
            "type" => "Issue", "title" => "Fix it", "number" => 42,
            "url" => "https://github.com/phurley/narrator-app/issues/42",
            "repository" => "phurley/narrator-app", "body" => "details"
          }
        },
        {
          "id" => "item-2", "status" => "Done",
          "content" => {
            "type" => "Issue", "title" => "Finished", "number" => 1,
            "url" => "https://github.com/phurley/narrator-app/issues/1"
          }
        }
      ]
    )
    command = lambda do |*arguments|
      calls << arguments
      [raw, "", CommandStatus.new(true)]
    end
    project = described_class.new(owner: "phurley", project_number: 1, command_runner: command)

    expect(project.open_work_items).to contain_exactly(
      include(
        "project_item_id" => "item-1", "status" => "Backlog", "number" => 42,
        "repository" => "phurley/narrator-app", "labels" => ["bug"]
      )
    )
    expect(calls.length).to eq(1)
    expect(calls.fetch(0)).to include(
      "gh", "project", "item-list", "1", "--owner", "phurley",
      "--query", "is:issue is:open", "--jq"
    )
    expect(calls.fetch(0)).not_to include("--field")
  end

  it "moves an issue through the named Status field using its URL" do
    calls = []
    command = lambda do |*arguments|
      calls << arguments
      ["", "", CommandStatus.new(true)]
    end
    project = described_class.new(owner: "phurley", project_number: 1, command_runner: command)
    ticket = { "url" => "https://github.com/phurley/narrator-app/issues/42" }

    expect(project.move_to(ticket, "In progress")).to eq("In progress")
    expect(calls.fetch(0)).to eq(
      ["gh", "project", "item-edit", "1", "--owner", "phurley",
       "--url", ticket.fetch("url"), "--field", "Status", "--value", "In progress"]
    )
  end
end

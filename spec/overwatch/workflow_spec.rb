# frozen_string_literal: true

require "spec_helper"

RSpec.describe Overwatch::Workflow do
  it "builds agents and their dependencies from the DSL" do
    workflow = Overwatch.define do
      agent :researcher, model: "gpt-5" do
        goal "Find useful facts"
      end

      agent :writer, model: "gpt-5" do
        goal "Write the brief"
        depends_on :researcher
      end
    end

    expect(workflow.agents.map(&:name)).to eq(%i[researcher writer])
    expect(workflow.agents.last).to have_attributes(
      model: "gpt-5", goal: "Write the brief", dependencies: [:researcher]
    )
  end
end

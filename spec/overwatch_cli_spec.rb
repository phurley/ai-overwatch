# frozen_string_literal: true

require "open3"

RSpec.describe "overwatch" do
  it "prints a declared workflow" do
    workflow = File.expand_path("fixtures/example_workflow.rb", __dir__)
    output, status = Open3.capture2e(File.expand_path("../exe/overwatch", __dir__), workflow)

    expect(status).to be_success
    expect(output).to eq("researcher (gpt-5)\nwriter (gpt-5) <- researcher\n")
  end
end

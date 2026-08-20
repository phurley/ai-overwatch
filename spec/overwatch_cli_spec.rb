# frozen_string_literal: true

require "open3"

RSpec.describe "overwatch" do
  it "prints a declared workflow" do
    workflow = File.expand_path("fixtures/example_workflow.rb", __dir__)
    output, status = Open3.capture2e(
      File.expand_path("../exe/overwatch", __dir__), "inspect", workflow
    )

    expect(status).to be_success
    expect(output).to eq(<<~OUTPUT)
      runner local_cmux (cmux, default)
      runner cloud_herdr (herdr)
      model deep_codex (codex:gpt-5 via local_cmux)
      model editor_claude (claude:opus via cloud_herdr)
      agent researcher (deep_codex)
      agent writer (editor_claude) <- researcher
      task briefing: researcher, writer
    OUTPUT
  end
end

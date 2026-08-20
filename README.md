# ai-overwatch

A small Ruby DSL for declaring AI-agent workflows.

```ruby
# workflow.rb
Overwatch.define do
  agent :researcher, model: "gpt-5" do
    goal "Find the key facts."
  end

  agent :writer, model: "gpt-5" do
    goal "Turn the research into a concise brief."
    depends_on :researcher
  end
end
```

Inspect a workflow with:

```sh
bundle exec overwatch workflow.rb
```

This starter only describes and validates a workflow; provider execution comes next.

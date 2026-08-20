Overwatch.define do
  agent :researcher, model: "gpt-5" do
    goal "Research the topic"
  end

  agent :writer, model: "gpt-5" do
    goal "Write the answer"
    depends_on :researcher
  end
end

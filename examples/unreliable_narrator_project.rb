# frozen_string_literal: true

require "json"
require "open3"
require "overwatch"

module UnreliableNarratorExample
  PROJECT_OWNER = "phurley"
  PROJECT_NUMBER = 1
  ACTIVE_STATUSES = ["backlog", "ready", "in progress", "in review"].freeze
  WORK_TIMEOUT = 15 * 60
  CHECK_TIMEOUT = 15 * 60
  ORCHESTRATOR_TIMEOUT = 5 * 60
  MAX_CYCLES_PER_TICKET = 8

  class GitHubProject
    def initialize(owner:, project_number:, command_runner: Open3.method(:capture3))
      @owner = owner
      @project_number = project_number
      @command_runner = command_runner
    end

    # This is deliberately one gh invocation. GitHub filters to open issues;
    # Ruby filters the four project statuses from the returned JSON.
    def open_work_items
      raw = gh(
        "project", "item-list", project_number, "--owner", @owner,
        "--limit", "1000", "--format", "json", "--query", "is:issue is:open",
        "--jq", <<~JQ.strip
          {items: [.items[] | select(
            (.content.type == "Issue") and
            (.status == "Backlog" or .status == "Ready" or
             .status == "In progress" or .status == "In review")
          )]}
        JQ
      )

      JSON.parse(raw).fetch("items", []).filter_map do |item|
        status = item["status"].to_s
        content = item["content"] || {}
        next unless ACTIVE_STATUSES.include?(status.downcase)
        next unless content["type"].to_s.casecmp?("issue")

        {
          "project_item_id" => item["id"],
          "status" => status,
          "title" => content["title"] || item["title"],
          "number" => content["number"],
          "url" => content.fetch("url"),
          "repository" => repository_name(content["repository"]),
          "body" => content["body"].to_s,
          "labels" => Array(item["labels"]).map { |label| label.is_a?(Hash) ? label["name"] : label }
        }
      end
    end

    def move_to(ticket, status)
      gh(
        "project", "item-edit", project_number, "--owner", @owner,
        "--url", ticket.fetch("url"), "--field", "Status", "--value", status
      )
      status
    end

    private

    def project_number
      value = @project_number.to_s
      raise ArgumentError, "Set UNRELIABLE_NARRATOR_PROJECT_NUMBER" if value.empty?

      Integer(value).to_s
    rescue ArgumentError
      raise ArgumentError, "UNRELIABLE_NARRATOR_PROJECT_NUMBER must be an integer"
    end

    def repository_name(repository)
      repository.is_a?(Hash) ? repository["nameWithOwner"] || repository["name"] : repository
    end

    def gh(*arguments)
      stdout, stderr, status = @command_runner.call("gh", *arguments)
      return stdout if status.success?

      raise "gh #{arguments.take(3).join(' ')} failed: #{stderr.strip}"
    end
  end

  module_function

  def tagged(log, name)
    log.to_s.scan(%r{<#{name}>\s*(.*?)\s*</#{name}>}m).last&.first
  end

  def completion_summary(completion)
    value = completion.value
    value = value.value if value.is_a?(Overwatch::AgentResult)
    {
      "status" => completion.status.to_s,
      "value" => value,
      "error_class" => completion.error&.class&.name,
      "error" => completion.error&.message
    }
  end

  def succeeded_value(completion)
    return unless completion.status == :succeeded

    result = completion.value
    result.is_a?(Overwatch::AgentResult) ? result.value : result
  end

  def timeout?(completion)
    completion.status == :failed && completion.error.is_a?(Overwatch::TimeoutError)
  end
end

project = UnreliableNarratorExample::GitHubProject.new(
  owner: ENV.fetch("UNRELIABLE_NARRATOR_PROJECT_OWNER", UnreliableNarratorExample::PROJECT_OWNER),
  project_number: ENV.fetch(
    "UNRELIABLE_NARRATOR_PROJECT_NUMBER", UnreliableNarratorExample::PROJECT_NUMBER
  )
)

Overwatch.define do
  runner :desktop_cmux do
    kind :cmux
    cwd ENV.fetch("UNRELIABLE_NARRATOR_WORKDIR", Dir.pwd)
    socket_path ENV["CMUX_SOCKET_PATH"] if ENV["CMUX_SOCKET_PATH"]
    socket_password_env "CMUX_SOCKET_PASSWORD" if ENV["CMUX_SOCKET_PASSWORD"]
    window ENV["CMUX_WINDOW"] if ENV["CMUX_WINDOW"]
    option :poll_interval, 0.25
  end

  model :sol_medium do
    cli :codex
    model "gpt-5.6-sol"
    thinking :medium
    level :orchestrator
    permissions :read_only
  end

  model :terra_medium do
    cli :codex
    model "gpt-5.6-terra"
    thinking :medium
    level :worker
    permissions :workspace_write
  end

  model :glm_5_2_medium do
    cli :opencode
    model "openrouter/z-ai/glm-5.2"
    thinking :medium
    level :verifier
    permissions :read_only
  end

  model :sonnet_medium do
    cli :claude
    model "sonnet"
    thinking :medium
    level :reviewer
    permissions :read_only
  end

  agent :orchestrator do
    model :sol_medium
    goal "Select valuable work and route failures to the agent most likely to unblock it."
    instructions "Never edit files or GitHub project state. Ruby owns all status transitions."
    instructions "Return only one <overwatch_json>...</overwatch_json> result envelope."

    result :json do |log|
      UnreliableNarratorExample.tagged(log, "overwatch_json")
    end
  end

  agent :worker do
    model :terra_medium
    goal "Implement one GitHub issue completely in the checked-out repository."
    instructions "Inspect the issue and repository, make focused changes, and run relevant tests."
    instructions "Do not change GitHub Project status; Ruby owns workflow state."
    instructions "Finish with <overwatch_result>concise implementation and test summary</overwatch_result>."

    result :string do |log|
      UnreliableNarratorExample.tagged(log, "overwatch_result")&.strip
    end
  end

  agent :verify do
    model :glm_5_2_medium
    goal "Verify independently that the implementation satisfies the issue and passes appropriate tests."
    instructions "Do not edit files. End with <overwatch_boolean>true</overwatch_boolean> only when verified."

    result :boolean do |log|
      case UnreliableNarratorExample.tagged(log, "overwatch_boolean")&.strip&.downcase
      when "true" then true
      when "false" then false
      end
    end
  end

  agent :review do
    model :sonnet_medium
    goal "Review correctness, maintainability, scope, and regression risk independently."
    instructions "Do not edit files. End with <overwatch_boolean>true</overwatch_boolean> only when approved."

    result :boolean do |log|
      case UnreliableNarratorExample.tagged(log, "overwatch_boolean")&.strip&.downcase
      when "true" then true
      when "false" then false
      end
    end
  end

  task :work_project_queue do
    goal "Complete up to three open project tickets with independent verification and review."
    agents :orchestrator, :worker, :verify, :review
    context "GitHub Project status changes are performed only by the surrounding Ruby program."
    success_when "Every selected ticket reaches Done only after both verify and review return true."

    run do
      settle_one = lambda do |operation, timeout|
        await(settled(operation), timeout: timeout).fetch(0)
      end

      ask_orchestrator = lambda do |prompt:, input:|
        completion = settle_one.call(
          dispatch(:orchestrator, prompt: prompt, input: JSON.generate(input),
                                  timeout: UnreliableNarratorExample::ORCHESTRATOR_TIMEOUT),
          UnreliableNarratorExample::ORCHESTRATOR_TIMEOUT + 30
        )
        value = UnreliableNarratorExample.succeeded_value(completion)
        raise "Orchestrator failed: #{UnreliableNarratorExample.completion_summary(completion)}" unless value.is_a?(Hash)

        value
      end

      tickets = project.open_work_items
      selection = ask_orchestrator.call(
        prompt: <<~PROMPT,
          Select zero to three tickets that are feasible and valuable to implement now.
          Use only URLs present in the input. Avoid tickets that overlap or depend on unfinished work.
          Return: <overwatch_json>{"ticket_urls":["..."]}</overwatch_json>
        PROMPT
        input: { "tickets" => tickets }
      )

      tickets_by_url = tickets.to_h { |ticket| [ticket.fetch("url"), ticket] }
      selected = Array(selection["ticket_urls"]).uniq.first(3).filter_map { |url| tickets_by_url[url] }
      outcomes = []

      selected.each do |ticket|
        guidance = nil
        candidate = nil
        approvals = { verify: nil, review: nil }
        check_agents = %i[verify review]
        completed = false

        begin
          project.move_to(ticket, "In progress")

          UnreliableNarratorExample::MAX_CYCLES_PER_TICKET.times do |cycle|
            if candidate.nil?
              work = settle_one.call(
                dispatch(
                  :worker,
                  prompt: "Implement this ticket. This is work cycle #{cycle + 1}.",
                  input: JSON.generate("ticket" => ticket, "orchestrator_guidance" => guidance),
                  timeout: UnreliableNarratorExample::WORK_TIMEOUT
                ),
                UnreliableNarratorExample::WORK_TIMEOUT + 30
              )
              candidate = UnreliableNarratorExample.succeeded_value(work)

              unless candidate.is_a?(String) && !candidate.empty?
                advice = ask_orchestrator.call(
                  prompt: <<~PROMPT,
                    The worker turn timed out, failed, or returned no result.
                    Diagnose the failure and give concrete rework guidance to the worker.
                    Return: <overwatch_json>{"guidance":"...","reason":"..."}</overwatch_json>
                  PROMPT
                  input: {
                    "ticket" => ticket,
                    "worker_outcome" => UnreliableNarratorExample.completion_summary(work)
                  }
                )
                guidance = advice["guidance"] || advice["reason"]
                candidate = nil
                next
              end

              project.move_to(ticket, "In review")
              approvals = { verify: nil, review: nil }
              check_agents = %i[verify review]
            end

            operations = check_agents.map do |agent|
              dispatch(
                agent,
                prompt: "Evaluate the current implementation for this ticket independently.",
                input: JSON.generate("ticket" => ticket, "worker_summary" => candidate, "guidance" => guidance),
                timeout: UnreliableNarratorExample::CHECK_TIMEOUT
              )
            end
            completions = await(
              settled(*operations),
              timeout: UnreliableNarratorExample::CHECK_TIMEOUT + 30
            )
            check_agents.zip(completions).each do |agent, completion|
              approvals[agent] = {
                completion: completion,
                approved: UnreliableNarratorExample.succeeded_value(completion) == true
              }
            end

            if approvals.values.all? { |state| state && state[:approved] }
              project.move_to(ticket, "Done")
              outcomes << { "url" => ticket.fetch("url"), "status" => "Done", "cycles" => cycle + 1 }
              completed = true
              break
            end

            failing = approvals.transform_values do |state|
              state && UnreliableNarratorExample.completion_summary(state[:completion])
            end
            only_timeouts = approvals.values.compact.reject { |state| state[:approved] }.all? do |state|
              UnreliableNarratorExample.timeout?(state[:completion])
            end

            decision = ask_orchestrator.call(
              prompt: if only_timeouts
                        <<~PROMPT
                          Verification or review timed out. Decide whether the implementation is likely wrong
                          or simply needs more time. Route the next turn to worker, verify, review, or both checks.
                          Return: <overwatch_json>{"route":"worker|verify|review|verify_and_review","guidance":"...","reason":"..."}</overwatch_json>
                        PROMPT
                      else
                        <<~PROMPT
                          Verification or review failed or rejected the implementation.
                          Give concrete rework guidance for the worker.
                          Return: <overwatch_json>{"route":"worker","guidance":"...","reason":"..."}</overwatch_json>
                        PROMPT
                      end,
              input: { "ticket" => ticket, "worker_summary" => candidate, "checks" => failing }
            )
            guidance = decision["guidance"] || decision["reason"]
            route = only_timeouts ? decision["route"] : "worker"

            case route
            when "verify"
              check_agents = [:verify]
            when "review"
              check_agents = [:review]
            when "verify_and_review"
              check_agents = %i[verify review]
            else
              project.move_to(ticket, "In progress")
              candidate = nil
              approvals = { verify: nil, review: nil }
              check_agents = %i[verify review]
            end
          end

          next if completed

          project.move_to(ticket, "Ready")
          outcomes << {
            "url" => ticket.fetch("url"), "status" => "Ready",
            "error" => "maximum work/review cycles exhausted"
          }
        rescue StandardError => error
          begin
            project.move_to(ticket, "Ready")
          rescue StandardError => status_error
            log "Could not return #{ticket.fetch('url')} to Ready: #{status_error.message}"
          end
          outcomes << { "url" => ticket.fetch("url"), "status" => "Ready", "error" => error.message }
        end
      end

      { "selected" => selected.map { |ticket| ticket.fetch("url") }, "outcomes" => outcomes }
    end
  end
end

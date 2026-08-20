# Task execution model

A task definition has two phases. Its outer block is evaluated when the
workflow file loads and records metadata. Its `run` block is retained as a Ruby
`Proc` and evaluated later inside a task execution context.

```ruby
task :brief do
  agents :researcher, :writer
  goal "Produce a decision-ready brief."

  run do
    research = dispatch :researcher, prompt: "Research the decision."

    on_complete research do |completion|
      log "research: #{completion.status}"
    end

    facts = await research, timeout: 600
    draft = await dispatch(:writer, prompt: "Write from these facts", input: facts)
    draft
  end
end
```

## Awaitables

Every operation that can finish later returns an awaitable. Creating an
awaitable starts or subscribes to its operation immediately. This eager rule is
important: several dispatches created before the first `await` run concurrently.

An awaitable has a stable ID and one terminal state:

- `succeeded`, with a value
- `failed`, with an error
- `cancelled`, with a cancellation reason

`await operation, timeout: 300` suspends only the current task thread. It returns
the success value or raises the failure/cancellation at that procedural point.
A timeout raises `Overwatch::TimeoutError` for the waiter but leaves the
underlying operation running. Explicit cancellation will be a separate API.

Awaiting an already-completed operation returns or raises immediately. The same
operation can be awaited more than once.

## Dispatch

```ruby
turn = dispatch :researcher,
                prompt: "Find the root cause",
                input: prior_result,
                timeout: 900,
                metadata: { issue: 42 }
result = await turn
```

`dispatch` starts one turn on one named agent and returns
`Awaitable<AgentResult>`. `AgentResult` includes the parsed value, raw log,
agent, runner, session/turn identifiers, timing, and raw client metadata. An agent name
must not stand in for a turn handle: the handle removes ambiguity when an agent
has several turns.

## Agent result parsers

An agent optionally converts its complete captured terminal log into a typed
semantic value:

```ruby
agent :reviewer do
  model :review_model
  goal "Review independently"

  result :boolean do |log|
    log.lines.last&.strip == "APPROVED"
  end
end
```

The supported declarations are `:boolean`, `:json`, `:string`, and `:none`.
Boolean and JSON declarations require a parser block. String declarations may
omit the block to return the complete log unchanged. `:none` takes no block and
always produces `nil`. A parser for any value-producing type may return `nil`
to represent a completed turn with no semantic result. Malformed or incorrectly
typed values raise `Overwatch::ResultParseError` without embedding the complete,
possibly-sensitive log in the error message.

Task code reads the Ruby value with `result.value`. JSON objects become hashes
with string keys and JSON arrays become Ruby arrays. `input: result` is shorthand
for passing `result.value` to the next agent; structured values are encoded as
JSON in that agent's prompt.

The runtime uses a per-agent FIFO queue: one agent processes one turn at a time,
while different agents may run concurrently.

`timeout:` is a runner-enforced turn deadline. On timeout the dispatch fails
with `Overwatch::TimeoutError`, the uncertain runner session is stopped, and a
later turn launches a fresh session. This differs from `await(..., timeout:)`,
which limits only that Ruby waiter and deliberately leaves the operation alive.

## Composition

```ruby
one = dispatch :researcher, prompt: "Approach one"
two = dispatch :researcher, prompt: "Approach two"

results = await all(one, two), timeout: 600
winner = await any(one, two, after(60))
completions = await settled(one, two), timeout: 600
```

`all` succeeds with an ordered array after every input succeeds and fails fast
when an input fails. It does not cancel remaining inputs. `any` completes when
the first input reaches any terminal state and returns a race result containing
`source`, `status`, `value`, and `error`, so a timer cannot be confused with an
agent result.

`settled` waits for every input to reach any terminal state, preserves input
order, and always succeeds with `Completion` objects. It is useful when parallel
reviewers must both be observed even when one fails or times out.

## Completion callbacks

```ruby
on_complete turn do |completion|
  case completion.status
  when :succeeded then record completion.value
  when :failed    then warn completion.error.message
  when :cancelled then log "cancelled"
  end
end
```

`on_complete` registers a once-only observer and returns the original awaitable.
It fires for every terminal status, including a status reached before callback
registration. The callback is scheduled asynchronously and should do brief work;
it may dispatch more operations, but long procedural work belongs after an
`await` in a task body. Callback errors do not change the observed operation's
result.

## Boolean verification

```ruby
check = verify :reviewer,
               prompt: "Is this implementation correct?",
               input: implementation

if await(check, timeout: 300)
  publish implementation
else
  raise "Review rejected the implementation"
end
```

`verify` is an LLM dispatch whose output schema is exactly one boolean. It
returns `Awaitable<Boolean>`, not a Ruby boolean immediately. Adapters should
use native structured-output flags when available. A client that returns prose,
an empty answer, or anything other than an unambiguous boolean fails the
verification operation.

## Output and time signals

```ruby
ready = keyword :builder, :reviewer, pattern: /READY/, match: :all
deadline = after 300
event = await any(ready, deadline)

await at(Time.utc(2026, 9, 1, 14, 0, 0))
```

`keyword` subscribes to output from one or more agents as soon as it is called.
`match: :all` requires every named agent to emit a match; `:any` completes with
the first match. Results identify the matching agent, text, turn, and timestamp.
`after(seconds)` uses a monotonic duration. `at(time)` represents a wall-clock
deadline.

## Ordinary Ruby control flow

Task authors use Ruby loops and conditionals directly:

```ruby
attempt = 0

until await(verify(:reviewer, input: candidate, prompt: "Is this correct?"))
  raise "too many attempts" if (attempt += 1) >= 3
  candidate = await dispatch(:builder, prompt: "Address review attempt #{attempt}")
end
```

There is intentionally no custom `repeat`, `branch`, or `retry` DSL. The task
runtime supplies asynchronous primitives; Ruby supplies procedural composition.

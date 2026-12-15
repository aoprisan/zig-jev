# jev.zig: design

The wire format is documented in [`wire.md`](wire.md), checked against TypeSafe's OpenAPI
schema, docs and SDKs. This file is the design of the Zig client on top of it.

## 1. API surface

- `POST {base_url}/v1/systemone`, `Authorization: Bearer <key>`, JSON body.
- Body: `model` (default `jev-latest`), `state` (string, object or array), `questions`
  (object: name -> question).
- Question kinds on the wire: `noul` (yes/no), `choice`, `score`. Each has optional
  `instructions`; `choice` and `score` have required `criteria`. (`box` and images are
  out of scope for v0.1.)
- Response: `model` (versioned id), `answers` (one per question name), `usage`.
- Limits: 64k tokens per request, 32k per question; 255 choice options; 10 score levels.

## 2. Comptime mapping

```zig
pub const Yes = struct { probability: f32 };

pub fn Choice(comptime E: type) type {
    return struct {
        value: E,
        confidence: f32,
        probabilities: std.enums.EnumArray(E, f32),
    };
}

pub const Score = struct {
    value: f32,        // weighted level, 0 .. level_count - 1
    confidence: f32,
    // probabilities(): []const f32, one per level; mostLikelyLevel(): u8
};
```

A rubric is a struct whose fields are `Yes`, `Choice(E)` or `Score`. An optional
`pub const jev_meta` gives each field its `instructions` and `criteria`, using the wire's
names:

```zig
const Triage = struct {
    urgent: jev.Yes,
    category: jev.Choice(enum { billing, technical, other }),
    severity: jev.Score,

    pub const jev_meta = .{
        .urgent = .{
            .instructions = "The customer needs action within 24 hours",
            .criteria = .{ .yes = "A deadline or a threat to leave", .no = "Routine" },
        },
        .category = .{
            .instructions = "What is the ticket about?",
            .criteria = .{ .billing = "payments, refunds, invoices" },
        },
        .severity = .{
            .instructions = "How much harm the issue causes the customer",
            .criteria = .{ "None", "Some", "Severe" },
        },
    };
};
```

Rules, all enforced at compile time with an error that names the field:

1. Each field type must be `Yes`, `Choice(E)` or `Score`.
2. `jev_meta` keys must be fields of the struct; under a field only `instructions` and
   `criteria` are allowed; every text must be a string. (Structured JSON instructions
   are left to raw mode.)
3. `Yes`: needs `instructions` or a `yes`/`no` criterion, as the official SDK requires.
   `yes`/`no` are sent as `criteria.true`/`criteria.false`.
4. `Choice(E)`: enum tag names are the option names. `criteria` may describe any subset
   of them; the rest are sent as `null` (known by name alone). No `jev_meta` entry is
   needed.
5. `Score`: `criteria` is required: a tuple of 1 to 10 level descriptions, lowest first.

The `questions` JSON object is built as a string at compile time
(`jev.rubric.questionsJson(T)`), in field order.

Decoding (`jev.decodeResponse`) fills `T` from the response. A missing answer, a
missing or mistyped field, an answer of another kind, or a choice the enum does not
have is `error.UnexpectedResponse`; `jev.Diagnostics` holds the reason and a dotted path
such as `answers.category.confidence`. Unknown fields and extra answers are ignored.
The decoded `Response(T)` holds no pointers: `answers: T`, `usage`, and `model()`.

`State` is a union: `.text: []const u8`, `.json: []const u8` (already encoded, sent as
is), `.value: std.json.Value`. `jev.stateJson(gpa, value)` encodes any Zig value for
`.json`.

## 3. Client

```zig
pub const Options = struct {
    api_key: ?[]const u8 = null,     // null -> TYPESAFE_API_KEY
    base_url: ?[]const u8 = null,    // null -> TYPESAFE_BASE_URL or https://api.typesafe.ai
    model: ?[]const u8 = null,       // null -> TYPESAFE_DEFAULT_MODEL or jev-latest
    environ: ?*const std.process.Environ.Map = null, // init.environ_map; null -> no env lookup
    extra_headers: []const std.http.Header = &.{},
    timeout: ?std.Io.Duration = .fromSeconds(10),  // per attempt; null -> none
    retry: RetryPolicy = .{},   // max_retries, initial_delay, max_delay, jitter,
                                // respect_retry_after, budget; `.none` to send once
};

pub const Client = struct {
    last_error: ErrorInfo,   // status, message, request id, retry-after, transport error
    pub fn init(gpa: std.mem.Allocator, io: std.Io, opts: Options) InitError!Client;
    pub fn deinit(c: *Client) void;
    pub fn ask(c: *Client, comptime T: type, req: Request) AskError!T;
    pub fn askResponse(c: *Client, comptime T: type, req: Request) AskError!Response(T);
    pub fn askRaw(c: *Client, req: RawRequest) AskRawError!std.json.Parsed(std.json.Value);
};
```

- `io` is given to `init`, not to each call: `std.http.Client` in 0.16 holds its `Io`, so a
  per-call `io` could not be honoured. The client stays in place after `init` (it is used
  through a pointer) and is not safe to share between concurrent tasks, because
  `last_error` belongs to the most recent call.
- Env lookup: 0.16 has no global environment; `main` receives it in `std.process.Init`.
  The caller passes `init.environ_map` as `environ`. Explicit options win; an empty or
  blank variable counts as unset.
- Errors: `InitError` is `MissingApiKey`, `InvalidApiKey`, `InvalidBaseUrl`,
  `InvalidHeader`, `OutOfMemory`. `AskError` is `InvalidState`, `BadRequest` (400),
  `Unauthorized` (401), `PermissionDenied` (403), `NotFound` (404), `UnprocessableEntity`
  (422), `RateLimited` (429), `ServerError` (5xx), `UnexpectedStatus`,
  `UnexpectedResponse`, `ConnectionFailed`, `Canceled`, `OutOfMemory`. Zig errors carry no
  payload, so the detail is in `client.last_error`.
- Proxies: `HTTPS_PROXY`-style variables are deliberately not read. In 0.16
  `std.http.Client.connectProxied` returns the CONNECT tunnel with the proxy's own
  protocol, so an `https://` request through an `http://` proxy is written to the tunnel
  without TLS. Revisit when std fixes this.
- Retries follow the reference SDKs (`wire.md` section 10): 2 retries; 408, 429, every
  5xx (529 is TypeSafe's overload status), connection errors and timeouts; never
  400/401/403/404/413/415/422. Backoff 0.5 s doubling to 5 s with 25% subtractive
  jitter; `retry-after-ms` then `Retry-After` replace it; 30 s total budget. Retries send
  `X-TypeSafe-Retry-Count`.
- All waiting goes through `io` (sleep, timeouts), never real time: this is what lets
  norn test it in virtual time. The backoff wait is `io.sleep`, the budget is measured with
  `Io.Timestamp.now(io, .awake)`, and jitter comes from `io.random`.
- Timeout: `std.http.Client` in 0.16 has no timeout of its own. Each attempt runs as a
  task in an `Io.Select` next to an `io.sleep` task; whichever finishes first wins and the
  other is canceled. No threads of our own: the tasks are `io`'s. If `io` cannot run tasks
  concurrently (`error.ConcurrencyUnavailable`) the attempt runs without a limit.
  `error.Timeout` is its own error; `last_error.attempts` counts the sends.
- The arithmetic (`src/retry.zig`) takes the elapsed time and the random number as
  arguments, so it is tested without a clock.
- No logging of the API key. Error type does not contain the key.
- Errors carry the status, a message extracted as in `wire.md` section 4, and the
  `x-typesafe-request-id`.
- Gateways need only `base_url`, the key, the gateway's model id and, for some,
  `extra_headers`.

## 4. Tests

- Unit: comptime mapping, JSON encode/decode against the `wire.md` examples kept as
  fixtures in `src/testdata/`.
- Compile errors: each rubric in `test/compile_errors/` must fail to compile with the
  message listed in `build.zig`; they run as part of `zig build test`.
- Mock server test: a local `std.http.Server` returning fixture responses, 429s, 500s,
  slow responses.
- Live test: only when `TYPESAFE_API_KEY` is set, `zig build live`. Uses a tiny prompt.
- Later (when norn M3 exists): retry/timeout behaviour under simulated network faults,
  1000 seeds, virtual time.

## 5. Milestones

| M  | Content | Done when | Status |
|----|---------|-----------|--------|
| M0 | Read docs + reference SDKs; write `docs/wire.md` | Real examples for all three question kinds and errors | Done 2026-12-15; checked live in M2 |
| M1 | Types + comptime mapping incl. `jev_meta` + JSON encode/decode | Fixture tests pass | Done 2026-12-15 |
| M2 | Client: HTTP, auth, env config, errors | `examples/triage.zig` works live | Done 2026-12-15 over plain HTTP to a local forwarder; direct `https://` from Zig still to be run on a machine without a mandatory proxy |
| M3 | Retries, backoff, timeouts, mock-server tests | 429/5xx/timeout tests pass | Done 2026-12-15 |
| M4 | `askRaw`, docs, examples, package release (`zig fetch` works) | Tagged v0.1.0 | Code, docs and examples done 2026-12-15; version is 0.1.0 and `zig fetch` works from a tarball of the tree. Not tagged yet: needs a LICENSE file and a merge to `main` |
| M5 | norn tests + blog post "Typed AI decisions with Zig comptime" | After norn M3 | |

## 6. Examples to ship

- `examples/triage.zig`: support ticket triage (the README example).
- `examples/gate.zig`: approve/deny a log line or a JSON event (`Yes` + threshold).
- `examples/battery.zig`: score a battery dispatch plan for plausibility (energy flavour,
  links to Andrei's battery-trader work).

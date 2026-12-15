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
    timeout: std.Io.Duration = .fromSeconds(10),   // per attempt
    max_retries: u8 = 2,
    extra_headers: []const std.http.Header = &.{},
};

pub const Client = struct {
    pub fn init(gpa: std.mem.Allocator, opts: Options) !Client;
    pub fn deinit(c: *Client) void;
    pub fn ask(c: *Client, comptime T: type, io: std.Io, req: Request) !T;
    pub fn askRaw(c: *Client, io: std.Io, req: RawRequest) !std.json.Parsed(std.json.Value);
};
```

- Env lookup: take the environment from `std.process.Init` (0.16 "juicy main") if
  available; check how 0.16 exposes env vars before writing this.
- Retries follow the reference SDKs (`wire.md` section 10): 2 retries; 408, 429, every
  5xx (529 is TypeSafe's overload status), connection errors and timeouts; never
  400/401/403/404/413/415/422. Backoff 0.5 s doubling to 5 s with 25% subtractive
  jitter; `retry-after-ms` then `Retry-After` replace it; 30 s total budget. Retries send
  `X-TypeSafe-Retry-Count`.
- All waiting goes through `io` (sleep, timeouts), never real time: this is what lets
  norn test it in virtual time.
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
| M0 | Read docs + reference SDKs; write `docs/wire.md` | Real examples for all three question kinds and errors | Done 2026-12-15 (not yet checked against the live API) |
| M1 | Types + comptime mapping incl. `jev_meta` + JSON encode/decode | Fixture tests pass | Done 2026-12-15 |
| M2 | Client: HTTP, auth, env config, errors | `examples/triage.zig` works live | |
| M3 | Retries, backoff, timeouts, mock-server tests | 429/5xx/timeout tests pass | |
| M4 | `askRaw`, docs, examples, package release (`zig fetch` works) | Tagged v0.1.0 | |
| M5 | norn tests + blog post "Typed AI decisions with Zig comptime" | After norn M3 | |

## 6. Examples to ship

- `examples/triage.zig`: support ticket triage (the README example).
- `examples/gate.zig`: approve/deny a log line or a JSON event (`Yes` + threshold).
- `examples/battery.zig`: score a battery dispatch plan for plausibility (energy flavour,
  links to Andrei's battery-trader work).

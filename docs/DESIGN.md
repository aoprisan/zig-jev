# jev.zig: design

The wire format below must be checked against TypeSafe's official docs and the
official TypeScript/Python SDKs before coding. Andrei's Rust SDK (typesafe-rs) and
Scala SDK (typesafe-scala) are also reference implementations: ask him for the path.

## 1. API surface (to verify)

- `POST {base_url}/v1/systemone`, `Authorization: Bearer <key>`, JSON body.
- Body: `model` (default `jev-latest`), `state` (string or JSON object), `questions`
  (object: name -> question).
- Question kinds: yes/no (named `noul` in the native API; `boolean` in some gateways),
  `choice` (fixed set of options), `score`. Each may carry a description / criteria.
- Response: one answer per question name: probability for yes/no, chosen option
  (and probabilities per option, if returned) for choice, value for score.
- Check: error format, rate-limit headers, request id header, max context (32K tokens),
  pinned model ids (e.g. `jev-1.13.0`), `jev-preview`.

Write `docs/wire.md` with real request/response examples copied from the docs before M1.

## 2. Comptime mapping

```zig
pub const Yes = struct { probability: f32 };
pub fn Choice(comptime E: type) type {
    return struct {
        value: E,
        probabilities: ?std.enums.EnumArray(E, f32) = null,
    };
}
pub const Score = struct { value: f32 };
```

`client.ask(T, io, req)`:

1. At comptime, walk `@typeInfo(T).@"struct".fields`. Each field type must be `Yes`,
   `Choice(E)` or `Score`; anything else is a `@compileError` naming the field.
2. Optional `pub const jev_meta` on `T` gives descriptions and criteria per field:

   ```zig
   const Triage = struct {
       urgent: jev.Yes,
       category: jev.Choice(enum { billing, technical, other }),
       pub const jev_meta = .{
           .urgent = .{ .description = "Customer needs action within 24 hours" },
           .category = .{ .criteria = .{ .billing = "payments, refunds, invoices" } },
       };
   };
   ```

   `jev_meta` keys that do not match a field are a compile error.
3. Serialize questions with field names as keys, enum tag names as choice options.
4. Parse the response into `T`. An unknown choice value or a missing answer is
   `error.UnexpectedResponse`, with details in `client.last_error`.

`State` is a union: `.text: []const u8`, `.json: anytype-serialized value`, `.raw: std.json.Value`.
Helper: `jev.state(value)` serializes any Zig value with `std.json.stringify`.

## 3. Client

```zig
pub const Options = struct {
    api_key: ?[]const u8 = null,     // null -> TYPESAFE_API_KEY
    base_url: ?[]const u8 = null,    // null -> TYPESAFE_BASE_URL or https://api.typesafe.ai
    model: ?[]const u8 = null,       // null -> TYPESAFE_DEFAULT_MODEL or jev-latest
    timeout: std.Io.Duration = .fromSeconds(10),
    max_retries: u8 = 3,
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
- Retries: 429, 500, 502, 503, 504 and connection errors. Exponential backoff with full
  jitter, base 250 ms, cap 8 s, honour `Retry-After`. Never retry 400/401/403/422.
- All waiting goes through `io` (sleep, timeouts), never real time: this is what lets
  norn test it in virtual time.
- No logging of the API key. Error type does not contain the key.

## 4. Tests

- Unit: comptime mapping (good structs, and compile-error cases via a test that
  documents them), JSON encode/decode against `docs/wire.md` fixtures.
- Mock server test: a local `std.http.Server` returning fixture responses, 429s, 500s,
  slow responses.
- Live test: only when `TYPESAFE_API_KEY` is set, `zig build live`. Uses a tiny prompt.
- Later (when norn M3 exists): retry/timeout behaviour under simulated network faults,
  1000 seeds, virtual time.

## 5. Milestones

| M  | Content | Done when | Status |
|----|---------|-----------|--------|
| M0 | Read docs + reference SDKs; write `docs/wire.md` | Real examples for all three question kinds and errors | Written 2026-12-15, awaiting review; open points in `docs/wire.md` §11 |
| M1 | Types + comptime mapping + JSON encode/decode | Fixture tests pass | |
| M2 | Client: HTTP, auth, env config, errors | `examples/triage.zig` works live | |
| M3 | Retries, backoff, timeouts, mock-server tests | 429/5xx/timeout tests pass | |
| M4 | `askRaw`, `jev_meta`, docs, examples, package release (`zig fetch` works) | Tagged v0.1.0 | |
| M5 | norn tests + blog post "Typed AI decisions with Zig comptime" | After norn M3 | |

## 6. Examples to ship

- `examples/triage.zig`: support ticket triage (the README example).
- `examples/gate.zig`: approve/deny a log line or a JSON event (`Yes` + threshold).
- `examples/battery.zig`: score a battery dispatch plan for plausibility (energy flavour,
  links to Andrei's battery-trader work).

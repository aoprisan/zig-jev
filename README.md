# jev.zig

**A Zig 0.16 client for Jev, TypeSafe AI's System One decision model, with questions defined as Zig types.**

Jev does not write prose. You give it a state (text or JSON) and typed questions; it returns
typed answers: a yes/no with a probability, a choice from a fixed set, or a score.
`jev.zig` lets you write those questions as a Zig struct. The request is built at compile
time from the struct, and the answer is parsed straight back into it.

```zig
const std = @import("std");
const jev = @import("jev");

const Triage = struct {
    urgent: jev.Yes,                                          // .probability
    category: jev.Choice(enum { billing, technical, other }),  // .value, .confidence, .probabilities
    severity: jev.Score,                                      // .value, .confidence, .probabilities()

    pub const jev_meta = .{
        .urgent = .{ .instructions = "The customer needs action within 24 hours" },
        .severity = .{
            .instructions = "How much harm the issue causes the customer",
            .criteria = .{ "No real harm", "An inconvenience", "Money or access lost" },
        },
    };
};

pub fn main(init: std.process.Init) !void {
    // Reads TYPESAFE_API_KEY from the environment.
    var client = try jev.Client.init(init.gpa, init.io, .{ .environ = init.environ_map });
    defer client.deinit();

    const d = try client.ask(Triage, .{
        .state = .{ .text = "I was charged twice for one order. Please fix this today." },
    });

    if (d.urgent.probability > 0.8 and d.category.value == .billing) {
        // route to billing on-call
    }
}
```

More in [examples/](examples): `triage.zig` (the code above), `gate.zig` (hold or approve a
JSON event) and `battery.zig` (review a battery dispatch plan). Run one with
`just example gate`. The design is in [docs/DESIGN.md](docs/DESIGN.md) and the wire format
in [docs/wire.md](docs/wire.md).

## Install

```bash
zig fetch --save git+https://github.com/aoprisan/zig-jev#v0.1.0
```

Then in `build.zig`:

```zig
const jev = b.dependency("jev", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("jev", jev.module("jev"));
```

## Features

- Questions as Zig types, checked at compile time. A typo in a choice is a compile error.
- Per-field instructions and criteria via a `pub const jev_meta` declaration on the struct.
  A score's levels are required; a mistake in `jev_meta` is a compile error naming the field.
- Built on `std.Io`, `std.http.Client` and `std.json`. No dependencies.
- Works with any gateway that speaks the TypeSafe API: TypeSafe directly, OpenRouter,
  Vercel AI Gateway, Pydantic AI Gateway (set `base_url`, the key and the gateway's model id).
- Retries with backoff and jitter on 408 / 429 / 5xx, honouring `Retry-After`. Per-attempt timeout.
- Raw mode: send and receive `std.json.Value` when questions are only known at run time.
- Planned: tests under [norn](https://github.com/aoprisan/norn) simulated network faults.

## Questions

| Field type | Question | Answer |
|------------|----------|--------|
| `jev.Yes` | yes/no (`noul` on the wire) | `probability`, `isYes(threshold)` |
| `jev.Choice(enum {...})` | one of the enum's tags | `value`, `confidence`, `probabilities` per tag |
| `jev.Score` | a scale of 2 to 10 described levels | `value` from 0 to levels-1, `confidence`, `probabilities()`, `mostLikelyLevel()` |

`jev_meta` gives each field its `instructions` and `criteria`. A `Yes` takes
`.criteria = .{ .yes = "...", .no = "..." }`, a `Choice` one string per tag, and a `Score`
its levels in order, lowest first (required). The state is `.{ .text = "..." }`, or JSON:
`jev.stateJson(gpa, any_zig_value)` and `.{ .json = bytes }`.

`client.askResponse(T, request)` returns the answers with the model id and token usage.

## Errors

`ask` returns a Zig error: `BadRequest`, `Unauthorized`, `PermissionDenied`, `NotFound`,
`UnprocessableEntity`, `RateLimited`, `ServerError`, `UnexpectedStatus`,
`UnexpectedResponse`, `ConnectionFailed`, `Timeout`, `InvalidState`, `Canceled`,
`OutOfMemory`. The detail is in `client.last_error`:

```zig
const d = client.ask(Triage, request) catch |err| {
    const e = &client.last_error;
    std.log.err("{t}: status={?d} {s} request={s} attempts={d}", .{
        err, e.status, e.message(), e.requestId(), e.attempts,
    });
    return err;
};
```

The API key is never part of an error, a log line or `{f}` output of the client.

## Raw mode

When the questions are only known at run time, send them as JSON and get the parsed
response body back:

```zig
const questions = try std.json.parseFromSlice(std.json.Value, gpa,
    \\{"greeting": {"type": "noul", "instructions": "Is this a greeting?"}}
, .{});
defer questions.deinit();

const parsed = try client.askRaw(.{
    .state = .{ .text = "Good morning!" },
    .questions = questions.value,
});
defer parsed.deinit();
const p = parsed.value.object.get("answers").?.object.get("greeting").?.object.get("noul").?;
```

Raw mode is also the way to send images and `box` questions (`RawRequest.assets`, plus
the `TypeSafe-Danger-Zone-Images: true` header in `extra_headers`). That path is written
from TypeSafe's documentation and has not been run against the API.

## Configuration

| Option          | Env variable             | Default                     |
|-----------------|--------------------------|-----------------------------|
| `api_key`       | `TYPESAFE_API_KEY`       | required                    |
| `base_url`      | `TYPESAFE_BASE_URL`      | `https://api.typesafe.ai`   |
| `model`         | `TYPESAFE_DEFAULT_MODEL` | `jev-latest`                |
| `environ`       |                          | none: pass `init.environ_map` to read the variables |
| `extra_headers` |                          | none                        |
| `timeout`       |                          | 10 s per attempt; `null` for none |
| `retry`         |                          | 2 retries, 0.5 s doubling to 5 s, 25% jitter, 30 s per call |

Retried: 408, 429, every 5xx, connection errors and timeouts. `retry-after-ms` and
`Retry-After` replace the backoff wait. `.retry = .none` sends once. The timeout needs an
`Io` that can run tasks concurrently (the default one can).

Proxy variables (`HTTPS_PROXY` and friends) are ignored. Zig 0.16's `std.http.Client` does
not start TLS inside a proxy tunnel, so honouring them would send the request, key included,
in plain text to the proxy.

## Requirements

Zig 0.16.x, standard library only. Developed and tested on Linux; CI also runs macOS.
Windows is untried.

## Development

```bash
just ci
```

runs the format check and the tests (no API key needed). `just live` runs the tests
against the real API and needs `TYPESAFE_API_KEY`. Changes are listed in
[CHANGELOG.md](CHANGELOG.md).

## License

MIT, see [LICENSE](LICENSE). Not affiliated with TypeSafe AI.

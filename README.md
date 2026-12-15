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

> Status: in progress. `jev.Client` sends the request, retries with backoff, times out slow
> attempts and maps HTTP errors to Zig errors (details in `client.last_error`). Raw mode is
> not written yet.
> See [docs/DESIGN.md](docs/DESIGN.md) and [docs/wire.md](docs/wire.md).

## Features (planned)

- Questions as Zig types, checked at compile time. A typo in a choice is a compile error.
- Per-field instructions and criteria via a `pub const jev_meta` declaration on the struct.
  A score's levels are required; a mistake in `jev_meta` is a compile error naming the field.
- Built on `std.Io`, `std.http.Client` and `std.json`. No dependencies.
- Works with any gateway that speaks the TypeSafe API: TypeSafe directly, OpenRouter,
  Vercel AI Gateway, Pydantic AI Gateway (set `base_url`, the key and the gateway's model id).
- Retries with backoff and jitter on 408 / 429 / 5xx, honouring `Retry-After`. Per-attempt timeout.
- Raw mode: send and receive `std.json.Value` when questions are only known at run time.
- Tested under [norn](https://github.com/aoprisan/norn) simulated network faults.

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

Zig 0.16.x.

## License

MIT. Not affiliated with TypeSafe AI.

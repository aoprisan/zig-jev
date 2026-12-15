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
    category: jev.Choice(enum { billing, technical, other }),  // .value, .probabilities
    severity: jev.Score,                                      // .value
};

pub fn main(init: std.process.Init) !void {
    var client = try jev.Client.init(init.gpa, .{}); // reads TYPESAFE_API_KEY
    defer client.deinit();

    const d = try client.ask(Triage, init.io, .{
        .state = .{ .text = "I was charged twice for one order. Please fix this today." },
    });

    if (d.urgent.probability > 0.8 and d.category.value == .billing) {
        // route to billing on-call
    }
}
```

> Status: design stage. See [docs/DESIGN.md](docs/DESIGN.md).

## Features (planned)

- Questions as Zig types, checked at compile time. A typo in a choice is a compile error.
- Per-field descriptions and thresholds via a `pub const jev_meta` declaration on the struct.
- Built on `std.Io`, `std.http.Client` and `std.json`. No dependencies.
- Works with any gateway that speaks the TypeSafe API: TypeSafe directly, OpenRouter,
  Vercel AI Gateway, Runware, Cloudflare AI Gateway (set `base_url` and the key).
- Retries with backoff and jitter on 429 / 5xx, honouring `Retry-After`. Per-call timeout.
- Raw mode: send and receive `std.json.Value` when questions are only known at run time.
- Tested under [norn](https://github.com/aoprisan/norn) simulated network faults.

## Configuration

| Option          | Env variable             | Default                     |
|-----------------|--------------------------|-----------------------------|
| `api_key`       | `TYPESAFE_API_KEY`       | required                    |
| `base_url`      | `TYPESAFE_BASE_URL`      | `https://api.typesafe.ai`   |
| `model`         | `TYPESAFE_DEFAULT_MODEL` | `jev-latest`                |
| `timeout`       |                          | 10 s                        |
| `max_retries`   |                          | 3                           |

## Requirements

Zig 0.16.x.

## License

MIT. Not affiliated with TypeSafe AI.

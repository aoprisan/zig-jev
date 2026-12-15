# Log

## 2026-12-15: bootstrap

- Imported the skeleton (README, CLAUDE.md, DESIGN.md, justfile, triage example).
- Scaffolded `build.zig` / `build.zig.zon`: module `jev`, steps `test`, `live`,
  `example`, `docs`. `src/root.zig` and `src/live.zig` are placeholders.
- `just ci` passes on Zig 0.16.0. `examples/triage.zig` is the target shape and does
  not compile yet (expected until M2).
- Next: M0, write `docs/wire.md` from TypeSafe's docs and the reference SDKs.

## 2026-12-15: M0 wire format

- Wrote `docs/wire.md` from TypeSafe's OpenAPI schema and docs, the official Python
  SDK 0.7.6 (PyPI), and the typesafe-ai-rust-sdk / typesafe-ai-scala-sdk repos.
- Nothing was sent to the live API (no key in the session).
- The draft types in DESIGN.md do not match the wire in several places (score levels,
  answer fields, retry defaults); listed in `docs/wire.md` section 11. To settle before M1.

## 2026-12-15: M1 types, comptime mapping, JSON

- `docs/DESIGN.md` brought in line with `docs/wire.md`: wire names in `jev_meta`
  (`instructions`, `criteria`), required score levels, richer answer types, the reference
  SDKs' retry defaults, 64k/32k context. `jev_meta` moved from M4 to M1 because a score
  cannot be sent without its levels.
- `src/types.zig`, `src/rubric.zig`, `src/wire.zig`: `Yes`, `Choice(E)`, `Score`, `State`,
  `questionsJson` (built at compile time), `encodeRequest`, `decodeResponse`, `Diagnostics`.
- Tests: fixtures in `src/testdata/` from the API reference examples; 11 rubrics in
  `test/compile_errors/` that must fail with a given message. `just ci` passes.
- README: gateway list now names the documented ones (OpenRouter, Vercel, Pydantic);
  Runware and Cloudflare were dropped because TypeSafe's docs do not mention them.
- Decisions made here that are open to change: `f32` for all numbers; typed rubrics take
  string instructions only; a choice answer must carry a probability for every option.

## 2026-12-15: M2 client

- `src/Client.zig`, `src/errors.zig`: `Client.init(gpa, io, options)`, `ask`, `askResponse`,
  `last_error` (status, server message, request id, retry-after, transport error). One
  request per call; retries and timeouts are M3.
- API differs from the first design: `io` goes to `init` because `std.http.Client` holds
  it, and the environment is passed in as `options.environ` because 0.16 has no global one.
- Proxy variables are not read. `std.http.Client` in 0.16 does not start TLS inside a
  CONNECT tunnel; a request to `https://api.github.com` through this container's proxy
  was reset, and reading `connectProxied` shows why.
- Live check: this container reaches the internet only through such a proxy, so
  `examples/triage.zig` and `zig build live` (2 tests) were run with `TYPESAFE_BASE_URL`
  pointing at a local plain-HTTP forwarder to `api.typesafe.ai`. Answers, usage, request
  id, 400 and 404 mapping all worked. Not exercised: Zig's own TLS connection to
  `api.typesafe.ai`. Run `just live` on a machine with direct access to close that.
- `docs/wire.md`: `/v1/models` returns `release_date` as a timestamp, not a date.
- `zig build live` now has real tests; they skip unless `TYPESAFE_API_KEY` is set.

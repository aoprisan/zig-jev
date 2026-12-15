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

## 2026-12-15: M3 retries and timeouts

- `src/retry.zig`: `RetryPolicy` (2 retries, 0.5 s doubling to 5 s, 25% subtractive jitter,
  server hint, 30 s budget) as pure arithmetic with its own tests.
- `src/Client.zig`: retry loop around one attempt; waits with `io.sleep`, measures the
  budget on the `.awake` clock, jitter from `io.random`. Per-attempt timeout by racing the
  attempt against a sleep in `Io.Select`. New `error.Timeout`, `last_error.attempts`,
  `X-TypeSafe-Retry-Count` on retries only. `Options.timeout` and `Options.retry`.
- `src/mock_test.zig`: a scripted loopback `std.http.Server` (respond, hang, drop). 11
  tests: 429/529/200, 500 until giving up, 400/401/422 not retried, `retry-after-ms`,
  budget, `.none`, dropped connection, timeout then success, timeout to the end, caller
  cancel. They use the real clock with waits of 20 to 150 ms; 40 runs in a row passed.
- Not done here: retries against the live API (a real 429 or 529 cannot be provoked on
  demand), and a run under a simulated `Io` (M5, norn).

## 2026-12-15: M4 raw mode, examples, packaging

- `Client.askRaw(RawRequest)`: questions (and optional `assets`) as `std.json.Value`,
  the whole response body back as `std.json.Parsed(std.json.Value)`. Only checks that
  `questions` is a non-empty object; same retries, timeouts and errors as `ask`.
- `examples/gate.zig`, `examples/battery.zig`. All three examples and `zig build live`
  (3 tests, one for raw mode) ran against the live API through the local forwarder, as
  in M2. Images and `box` questions were not sent.
- Version 0.1.0 in `build.zig.zon` and the User-Agent. Packaging check: `git archive` of
  the tree, `zig fetch --save` of that tarball into a scratch project, which built and
  ran against `jev.module("jev")`. Fetching by git URL and tag was not tried.
- README: install, question types, errors, raw mode.
- Open before tagging v0.1.0: the README says MIT but there is no LICENSE file (it needs
  the copyright holder's name), and the work is on a branch, not on `main`.

## 2026-12-15: v0.1.0 tagged

- Merged to `main` (pull request 1) and tagged `v0.1.0` on the merge commit.
- Check: downloaded the tag's archive from GitHub, `zig fetch --save` into a scratch
  project, built and ran against `jev.module("jev")`. The `git+https` form of the URL was
  not tried from the development container (its proxy blocks Zig's own HTTPS).
- CI on `main` for the tagged commit passed on Linux and macOS.
- Still open: `just live` with direct HTTPS access.

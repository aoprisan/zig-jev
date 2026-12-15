# CLAUDE.md: jev.zig

Zig 0.16 client for TypeSafe's Jev model. Read `README.md` and `docs/DESIGN.md` first.
The milestone table in DESIGN.md is the plan.

## Ground rules

- Zig 0.16.x only (`zig version`). Do not write I/O, HTTP or JSON code from memory: your
  training data mostly predates 0.16. Find `lib_dir` in `zig env` and read the real
  `std/Io.zig`, `std/http/Client.zig` and `std/json` sources first.
- Do not guess the Jev wire format. M0 is reading TypeSafe's docs and the official SDKs
  and writing `docs/wire.md` with real examples. Stop and show it before writing M1 code.
  Ask Andrei for the path to his typesafe-rs / typesafe-scala SDKs as references.
- All waiting (sleep, backoff, timeouts) goes through the `std.Io` passed in. No real
  clock calls, no threads of our own. This keeps the client testable under norn.
- Never log, print or put the API key in an error message.
- No dependencies outside the Zig standard library.
- Live API tests run only when `TYPESAFE_API_KEY` is set; CI never needs a key.

## Workflow

- Use the justfile: `just` lists recipes; `just ci` must pass before a commit.
- After each milestone: update the table in `docs/DESIGN.md`, add a note to `docs/log.md`.

## Style

- `zig fmt` always. Allocator and `Io` explicit. Precise error sets on public functions.
- Compile errors from the comptime mapping must name the offending field and say what
  types are allowed.

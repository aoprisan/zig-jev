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

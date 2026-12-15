# Log

## 2026-12-15: bootstrap

- Imported the skeleton (README, CLAUDE.md, DESIGN.md, justfile, triage example).
- Scaffolded `build.zig` / `build.zig.zon`: module `jev`, steps `test`, `live`,
  `example`, `docs`. `src/root.zig` and `src/live.zig` are placeholders.
- `just ci` passes on Zig 0.16.0. `examples/triage.zig` is the target shape and does
  not compile yet (expected until M2).
- Next: M0, write `docs/wire.md` from TypeSafe's docs and the reference SDKs.

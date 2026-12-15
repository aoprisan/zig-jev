# jev.zig: Zig 0.16 client for TypeSafe Jev

zig_version := "0.16"

# list recipes
default:
    @just --list

check-zig:
    @zig version | grep -q '^{{zig_version}}\.' || (echo "need Zig {{zig_version}}.x, have $(zig version)"; exit 1)

# one-time: scaffold build.zig / build.zig.zon
init: check-zig
    @test -f build.zig || zig init --minimal
    @echo "now edit build.zig: module 'jev', steps 'test', 'live', 'example'"

build: check-zig
    zig build

# unit + fixture + mock-server tests (no API key needed)
test: check-zig
    zig build test --summary all

# live tests against the real API (needs TYPESAFE_API_KEY)
live: check-zig
    @test -n "$TYPESAFE_API_KEY" || (echo "set TYPESAFE_API_KEY"; exit 1)
    zig build live

# run an example: just example triage
example name="triage": check-zig
    zig build example -Dname={{name}}

fmt:
    zig fmt src examples test build.zig

fmt-check:
    zig fmt --check src examples test build.zig

docs: check-zig
    zig build docs

ci: fmt-check test

clean:
    rm -rf .zig-cache zig-out

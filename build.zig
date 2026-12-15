const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The public module: `@import("jev")` for dependents.
    const jev = b.addModule("jev", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // `zig build test`: unit, fixture and mock-server tests. Never needs an API key.
    const unit_tests = b.addTest(.{ .root_module = jev });
    const test_step = b.step("test", "Run unit tests (no API key needed)");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);

    // `zig build live`: tests against the real API. Skipped unless TYPESAFE_API_KEY is set.
    const live_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/live.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "jev", .module = jev }},
        }),
    });
    const live_step = b.step("live", "Run live API tests (needs TYPESAFE_API_KEY)");
    live_step.dependOn(&b.addRunArtifact(live_tests).step);

    // `zig build example -Dname=triage`: build and run examples/<name>.zig.
    const example_name = b.option([]const u8, "name", "Example to run (default: triage)") orelse "triage";
    const example = b.addExecutable(.{
        .name = example_name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("examples/{s}.zig", .{example_name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "jev", .module = jev }},
        }),
    });
    const run_example = b.addRunArtifact(example);
    if (b.args) |args| run_example.addArgs(args);
    const example_step = b.step("example", "Run an example: -Dname=<file in examples/>");
    example_step.dependOn(&run_example.step);

    // `zig build docs`: API docs into zig-out/docs.
    const docs_lib = b.addLibrary(.{ .name = "jev", .root_module = jev });
    const install_docs = b.addInstallDirectory(.{
        .source_dir = docs_lib.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });
    const docs_step = b.step("docs", "Generate API docs into zig-out/docs");
    docs_step.dependOn(&install_docs.step);
}

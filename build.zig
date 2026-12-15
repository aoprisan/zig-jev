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

    // Rubrics that must not compile, each with the message it must produce.
    const compile_errors = [_]struct { file: []const u8, message: []const u8 }{
        .{ .file = "bad_field_type", .message = "field 'count' of bad_field_type.R has type u32; allowed types are jev.Yes, jev.Choice(E) or jev.Score" },
        .{ .file = "empty_rubric", .message = "rubric empty_rubric.R has no fields; add at least one jev.Yes, jev.Choice(E) or jev.Score field" },
        .{ .file = "meta_unknown_field", .message = "jev_meta has key 'urgnt' but meta_unknown_field.R has no field of that name" },
        .{ .file = "meta_unknown_key", .message = "jev_meta.urgent has key 'description'; allowed keys are 'instructions' and 'criteria'" },
        .{ .file = "instructions_not_string", .message = "jev_meta.urgent.instructions must be a string, found comptime_int" },
        .{ .file = "yes_without_text", .message = "field 'urgent' of yes_without_text.R (jev.Yes) needs yes_without_text.R.jev_meta.urgent.instructions, or a .criteria with .yes or .no" },
        .{ .file = "yes_bad_criterion", .message = "jev_meta.urgent.criteria has key 'maybe'; a jev.Yes field allows 'yes' and 'no'" },
        .{ .file = "choice_unknown_option", .message = "describes option 'biling' but field 'category' has no such option" },
        .{ .file = "score_without_levels", .message = "field 'severity' of score_without_levels.R (jev.Score) needs score_without_levels.R.jev_meta.severity.criteria: a tuple of 1 to 10 level descriptions, lowest first, such as .{ \"Low\", \"High\" }" },
        .{ .file = "score_too_many_levels", .message = "of jev.Score field 'severity' has 11 levels; it must be a tuple of 1 to 10 level descriptions, lowest first, such as .{ \"Low\", \"High\" }" },
        .{ .file = "choice_not_enum", .message = "jev.Choice expects an enum type, found u8" },
    };
    for (compile_errors) |case| {
        const object = b.addObject(.{
            .name = case.file,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("test/compile_errors/{s}.zig", .{case.file})),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "jev", .module = jev }},
            }),
        });
        object.expect_errors = .{ .contains = case.message };
        test_step.dependOn(&object.step);
    }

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

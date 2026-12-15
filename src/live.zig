//! Live tests against the real TypeSafe API. Run with `just live`.
//! Every test skips unless `TYPESAFE_API_KEY` is set, so CI never needs a key.
//! `TYPESAFE_BASE_URL` and `TYPESAFE_DEFAULT_MODEL` are honoured as usual.

const std = @import("std");
const jev = @import("jev");
const testing = std.testing;

const Live = struct {
    environ: std.process.Environ.Map,
    client: jev.Client,

    /// Skips the calling test when no key is configured.
    fn init(live: *Live) !void {
        live.environ = try testing.environ.createMap(testing.allocator);
        errdefer live.environ.deinit();
        live.client = jev.Client.init(testing.allocator, testing.io, .{ .environ = &live.environ }) catch |err| switch (err) {
            error.MissingApiKey => return error.SkipZigTest,
            else => return err,
        };
    }

    fn deinit(live: *Live) void {
        live.client.deinit();
        live.environ.deinit();
    }
};

const Triage = struct {
    urgent: jev.Yes,
    category: jev.Choice(enum { billing, bug, other }),
    severity: jev.Score,

    pub const jev_meta = .{
        .urgent = .{ .instructions = "Does the customer need a reply today?" },
        .category = .{ .instructions = "What is the message about?" },
        .severity = .{
            .instructions = "How much harm the issue causes the customer",
            .criteria = .{ "No real harm", "An inconvenience", "Money or access lost" },
        },
    };
};

test "live: one of each question type" {
    var live: Live = undefined;
    try live.init();
    defer live.deinit();

    const r = live.client.askResponse(Triage, .{
        .state = .{ .text = "I was charged twice for one order. Please fix this today." },
    }) catch |err| {
        const e = &live.client.last_error;
        std.debug.print("{t}: status={?d} message={s} request_id={s}\n", .{ err, e.status, e.message(), e.requestId() });
        return err;
    };

    try testing.expect(r.answers.urgent.probability >= 0 and r.answers.urgent.probability <= 1);
    try testing.expectEqual(.billing, r.answers.category.value);
    try testing.expectEqual(3, r.answers.severity.level_count);
    try testing.expect(r.answers.severity.value >= 0 and r.answers.severity.value <= 2);
    try testing.expect(std.mem.startsWith(u8, r.model(), "jev-"));
    try testing.expect(r.usage.input_tokens.? > 0);
    try testing.expect(live.client.last_error.requestId().len > 0);
}

test "live: an unknown model is a BadRequest with the server's message" {
    var live: Live = undefined;
    try live.init();
    defer live.deinit();

    try testing.expectError(error.BadRequest, live.client.ask(Triage, .{
        .state = .{ .text = "hello" },
        .model = "jev-does-not-exist",
    }));
    try testing.expectEqual(400, live.client.last_error.status.?);
    try testing.expect(std.mem.indexOf(u8, live.client.last_error.message(), "Unknown model") != null);
}

test "live: askRaw with a question built at run time" {
    var live: Live = undefined;
    try live.init();
    defer live.deinit();

    const questions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"greeting":{"type":"noul","instructions":"Is this a greeting?"}}
    , .{});
    defer questions.deinit();

    const parsed = try live.client.askRaw(.{ .state = .{ .text = "Good morning!" }, .questions = questions.value });
    defer parsed.deinit();
    const answer = parsed.value.object.get("answers").?.object.get("greeting").?.object;
    try testing.expectEqualStrings("noul", answer.get("type").?.string);
    try testing.expect(answer.get("noul").? == .float or answer.get("noul").? == .integer);
}

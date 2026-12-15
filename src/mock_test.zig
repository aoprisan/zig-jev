//! Client tests against a scripted local HTTP server: retries, backoff waits and timeouts.
//! Loopback only; no key and no network needed.

const std = @import("std");
const Io = std.Io;
const net = std.Io.net;
const http = std.http;
const testing = std.testing;

const Client = @import("Client.zig");
const types = @import("types.zig");

const Rubric = struct {
    q: types.Yes,
    pub const jev_meta = .{ .q = .{ .instructions = "Is this a greeting?" } };
};

const ok_body =
    \\{"model":"jev-1.14.0","answers":{"q":{"type":"noul","noul":0.98}},"usage":{"input_tokens":272,"output_tokens":20}}
;
const overloaded_body =
    \\{"detail":{"error_type":"overloaded_error","message":"Overloaded"}}
;

const Step = union(enum) {
    respond: struct {
        status: http.Status = .ok,
        body: []const u8 = ok_body,
        headers: []const http.Header = &.{},
    },
    /// Read the request, then say nothing until the client goes away.
    hang,
    /// Read the request, then close the connection.
    drop,
};

const Seen = struct {
    authorized: bool = false,
    /// The `X-TypeSafe-Retry-Count` header; null when absent.
    retry_count: ?u8 = null,
    body_len: usize = 0,
    at: Io.Timestamp = .zero,
};

/// Serves one connection per step, in order, then stops accepting.
const Mock = struct {
    io: Io,
    server: net.Server,
    steps: []const Step,
    seen: [8]Seen = @splat(.{}),
    count: usize = 0,
    future: Io.Future(void),
    url_buffer: [64]u8 = undefined,

    fn start(mock: *Mock, steps: []const Step) !void {
        const io = testing.io;
        const address: net.IpAddress = .{ .ip4 = .loopback(0) };
        mock.* = .{
            .io = io,
            .server = try address.listen(io, .{ .reuse_address = true }),
            .steps = steps,
            .future = undefined,
        };
        errdefer mock.server.deinit(io);
        mock.future = try io.concurrent(run, .{mock});
    }

    fn stop(mock: *Mock) void {
        mock.future.cancel(mock.io);
        mock.server.deinit(mock.io);
    }

    fn url(mock: *Mock) []const u8 {
        const port = mock.server.socket.address.getPort();
        return std.fmt.bufPrint(&mock.url_buffer, "http://127.0.0.1:{d}", .{port}) catch unreachable;
    }

    fn client(mock: *Mock, options: Client.Options) !Client {
        var o = options;
        o.api_key = "test-key";
        o.base_url = mock.url();
        return Client.init(testing.allocator, mock.io, o);
    }

    fn run(mock: *Mock) void {
        for (mock.steps) |step| {
            const stream = mock.server.accept(mock.io) catch return;
            defer stream.close(mock.io);
            mock.serve(stream, step) catch {};
        }
    }

    fn serve(mock: *Mock, stream: net.Stream, step: Step) !void {
        const io = mock.io;
        var in_buffer: [8192]u8 = undefined;
        var out_buffer: [8192]u8 = undefined;
        var in = stream.reader(io, &in_buffer);
        var out = stream.writer(io, &out_buffer);
        var server: http.Server = .init(&in.interface, &out.interface);
        var request = try server.receiveHead();

        var seen: Seen = .{ .at = Io.Timestamp.now(io, .awake) };
        var it = request.iterateHeaders();
        while (it.next()) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "authorization")) {
                seen.authorized = std.mem.eql(u8, header.value, "Bearer test-key");
            } else if (std.ascii.eqlIgnoreCase(header.name, "x-typesafe-retry-count")) {
                seen.retry_count = std.fmt.parseInt(u8, header.value, 10) catch 255;
            }
        }
        var body_buffer: [1024]u8 = undefined;
        seen.body_len = try request.readerExpectNone(&body_buffer).discardRemaining();
        mock.seen[mock.count] = seen;
        mock.count += 1;

        switch (step) {
            .respond => |r| try request.respond(r.body, .{
                .status = r.status,
                .keep_alive = false,
                .extra_headers = r.headers,
            }),
            .hang => _ = try in.interface.discardRemaining(),
            .drop => {},
        }
    }

    fn gapMs(mock: *const Mock, first: usize, second: usize) i64 {
        return mock.seen[first].at.durationTo(mock.seen[second].at).toMilliseconds();
    }
};

/// Short waits so the suite stays fast; the arithmetic has its own tests in retry.zig.
const quick: Client.Options = .{
    .retry = .{ .initial_delay = .fromMilliseconds(20), .max_delay = .fromMilliseconds(40), .jitter = 0 },
};

test "a 200 is answered in one attempt, with no retry header" {
    var mock: Mock = undefined;
    try mock.start(&.{.{ .respond = .{} }});
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    const answers = try c.ask(Rubric, .{ .state = .{ .text = "hello" } });
    try testing.expectApproxEqAbs(0.98, answers.q.probability, 1e-6);
    try testing.expectEqual(1, c.last_error.attempts);
    try testing.expectEqual(1, mock.count);
    try testing.expect(mock.seen[0].authorized);
    try testing.expect(mock.seen[0].body_len > 0);
    try testing.expectEqual(null, mock.seen[0].retry_count);
}

test "429 then 529 then 200: two retries with growing waits and a retry count" {
    var mock: Mock = undefined;
    try mock.start(&.{
        .{ .respond = .{ .status = .too_many_requests, .body = "{\"detail\":\"slow down\"}" } },
        .{ .respond = .{ .status = @enumFromInt(529), .body = overloaded_body } },
        .{ .respond = .{} },
    });
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    _ = try c.ask(Rubric, .{ .state = .{ .text = "hello" } });
    try testing.expectEqual(3, c.last_error.attempts);
    try testing.expectEqual(3, mock.count);
    try testing.expectEqual(null, mock.seen[0].retry_count);
    try testing.expectEqual(1, mock.seen[1].retry_count);
    try testing.expectEqual(2, mock.seen[2].retry_count);
    try testing.expect(mock.gapMs(0, 1) >= 20);
    try testing.expect(mock.gapMs(1, 2) >= 40);
}

test "500 on every attempt: gives up after max_retries with the last error" {
    const failure: Step = .{ .respond = .{ .status = .internal_server_error, .body = "{\"detail\":\"boom\"}" } };
    var mock: Mock = undefined;
    try mock.start(&.{ failure, failure, failure, failure });
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    try testing.expectError(error.ServerError, c.ask(Rubric, .{ .state = .{ .text = "hello" } }));
    try testing.expectEqual(3, c.last_error.attempts);
    try testing.expectEqual(3, mock.count);
    try testing.expectEqual(500, c.last_error.status.?);
    try testing.expectEqualStrings("boom", c.last_error.message());
}

test "400, 401 and 422 are not retried" {
    const cases = [_]struct { http.Status, anyerror }{
        .{ .bad_request, error.BadRequest },
        .{ .unauthorized, error.Unauthorized },
        .{ .unprocessable_entity, error.UnprocessableEntity },
    };
    for (cases) |case| {
        var mock: Mock = undefined;
        try mock.start(&.{ .{ .respond = .{ .status = case[0], .body = "{\"detail\":\"no\"}" } }, .{ .respond = .{} } });
        defer mock.stop();
        var c = try mock.client(quick);
        defer c.deinit();

        try testing.expectError(case[1], c.ask(Rubric, .{ .state = .{ .text = "hello" } }));
        try testing.expectEqual(1, c.last_error.attempts);
        try testing.expectEqual(1, mock.count);
    }
}

test "retry-after-ms replaces the backoff wait" {
    var mock: Mock = undefined;
    try mock.start(&.{
        .{ .respond = .{
            .status = .too_many_requests,
            .body = "{}",
            .headers = &.{ .{ .name = "retry-after-ms", .value = "150" }, .{ .name = "retry-after", .value = "9" } },
        } },
        .{ .respond = .{} },
    });
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    _ = try c.ask(Rubric, .{ .state = .{ .text = "hello" } });
    try testing.expectEqual(2, mock.count);
    try testing.expect(mock.gapMs(0, 1) >= 150);
}

test "a wait that would pass the budget is not started" {
    var mock: Mock = undefined;
    try mock.start(&.{
        .{ .respond = .{
            .status = .service_unavailable,
            .body = "{}",
            .headers = &.{.{ .name = "retry-after", .value = "60" }},
        } },
        .{ .respond = .{} },
    });
    defer mock.stop();
    var c = try mock.client(.{});
    defer c.deinit();

    const start = Io.Timestamp.now(testing.io, .awake);
    try testing.expectError(error.ServerError, c.ask(Rubric, .{ .state = .{ .text = "hello" } }));
    try testing.expect(start.untilNow(testing.io, .awake).toMilliseconds() < 5000);
    try testing.expectEqual(1, c.last_error.attempts);
    try testing.expectEqual(60_000, c.last_error.retry_after_ms.?);
}

test "max_retries 0 sends once" {
    var mock: Mock = undefined;
    try mock.start(&.{ .{ .respond = .{ .status = .bad_gateway, .body = "" } }, .{ .respond = .{} } });
    defer mock.stop();
    var c = try mock.client(.{ .retry = .none });
    defer c.deinit();

    try testing.expectError(error.ServerError, c.ask(Rubric, .{ .state = .{ .text = "hello" } }));
    try testing.expectEqual(1, mock.count);
}

test "a dropped connection is retried" {
    var mock: Mock = undefined;
    try mock.start(&.{ .drop, .{ .respond = .{} } });
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    _ = try c.ask(Rubric, .{ .state = .{ .text = "hello" } });
    try testing.expectEqual(2, c.last_error.attempts);
    try testing.expectEqual(1, mock.seen[1].retry_count);
}

test "a silent server times out and the next attempt succeeds" {
    var mock: Mock = undefined;
    try mock.start(&.{ .hang, .{ .respond = .{} } });
    defer mock.stop();
    var options = quick;
    options.timeout = .fromMilliseconds(100);
    var c = try mock.client(options);
    defer c.deinit();

    _ = try c.ask(Rubric, .{ .state = .{ .text = "hello" } });
    try testing.expectEqual(2, c.last_error.attempts);
    try testing.expect(mock.gapMs(0, 1) >= 100);
}

test "a server that never answers ends in error.Timeout" {
    var mock: Mock = undefined;
    try mock.start(&.{ .hang, .hang });
    defer mock.stop();
    var options = quick;
    options.timeout = .fromMilliseconds(60);
    options.retry.max_retries = 1;
    var c = try mock.client(options);
    defer c.deinit();

    try testing.expectError(error.Timeout, c.ask(Rubric, .{ .state = .{ .text = "hello" } }));
    try testing.expectEqual(2, c.last_error.attempts);
    try testing.expectEqual(null, c.last_error.status);
    try testing.expectEqual(2, mock.count);
}

test "canceling the caller stops a pending request" {
    var mock: Mock = undefined;
    try mock.start(&.{.hang});
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    const Caller = struct {
        fn call(client: *Client) Client.AskError!Rubric {
            return client.ask(Rubric, .{ .state = .{ .text = "hello" } });
        }
    };
    var future = try testing.io.concurrent(Caller.call, .{&c});
    while (mock.count == 0) try testing.io.sleep(.fromMilliseconds(5), .awake);
    try testing.expectError(error.Canceled, future.cancel(testing.io));
}

test "askRaw sends run-time questions and returns the parsed body" {
    var mock: Mock = undefined;
    try mock.start(&.{ .{ .respond = .{ .status = .service_unavailable, .body = "" } }, .{ .respond = .{} } });
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    const questions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"q":{"type":"noul","instructions":"Is this a greeting?"}}
    , .{});
    defer questions.deinit();

    const parsed = try c.askRaw(.{ .state = .{ .text = "hello" }, .questions = questions.value });
    defer parsed.deinit();
    const answer = parsed.value.object.get("answers").?.object.get("q").?.object;
    try testing.expectEqualStrings("noul", answer.get("type").?.string);
    try testing.expectApproxEqAbs(0.98, answer.get("noul").?.float, 1e-9);
    try testing.expectEqual(2, c.last_error.attempts); // retried like `ask`
}

test "askRaw refuses questions that are not a non-empty object, before sending" {
    var mock: Mock = undefined;
    try mock.start(&.{.{ .respond = .{} }});
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    const empty: std.json.Value = .{ .object = .empty };
    try testing.expectError(error.InvalidQuestions, c.askRaw(.{ .state = .{ .text = "x" }, .questions = empty }));
    try testing.expectError(error.InvalidQuestions, c.askRaw(.{ .state = .{ .text = "x" }, .questions = .{ .string = "q" } }));
    try testing.expectEqual(0, mock.count);
}

test "askRaw: a 200 that is not JSON is UnexpectedResponse" {
    var mock: Mock = undefined;
    try mock.start(&.{.{ .respond = .{ .body = "<html>" } }});
    defer mock.stop();
    var c = try mock.client(quick);
    defer c.deinit();

    const questions = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"q\":{\"type\":\"noul\"}}", .{});
    defer questions.deinit();
    try testing.expectError(error.UnexpectedResponse, c.askRaw(.{ .state = .{ .text = "x" }, .questions = questions.value }));
    try testing.expectEqual(.invalid_json, c.last_error.diagnostics.reason);
}

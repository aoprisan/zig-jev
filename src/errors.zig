//! What went wrong in the last call: status, the server's message, request id.

const std = @import("std");
const Writer = std.Io.Writer;
const Value = std.json.Value;
const wire = @import("wire.zig");

/// Details of the last call. Filled by `Client.ask`; never contains the API key.
pub const ErrorInfo = struct {
    /// HTTP status of the last response, if there was one.
    status: ?u16 = null,
    /// The wait the server asked for through `retry-after-ms` or `Retry-After`.
    retry_after_ms: ?u64 = null,
    /// How many times the request was sent in the last call, retries included.
    attempts: u8 = 0,
    /// For `error.ConnectionFailed`: the underlying error.
    transport: ?anyerror = null,
    /// For `error.UnexpectedResponse`: which field of the body was wrong.
    diagnostics: wire.Diagnostics = .{},
    message_buffer: [256]u8 = undefined,
    message_len: usize = 0,
    request_id_buffer: [96]u8 = undefined,
    request_id_len: usize = 0,

    /// The server's explanation of a failed request. Empty when there is none.
    pub fn message(self: *const ErrorInfo) []const u8 {
        return self.message_buffer[0..self.message_len];
    }

    /// The `x-typesafe-request-id` of the last response, also set on success. Empty if absent.
    pub fn requestId(self: *const ErrorInfo) []const u8 {
        return self.request_id_buffer[0..self.request_id_len];
    }

    pub fn setRequestId(self: *ErrorInfo, id: []const u8) void {
        self.request_id_len = @min(id.len, self.request_id_buffer.len);
        @memcpy(self.request_id_buffer[0..self.request_id_len], id[0..self.request_id_len]);
    }

    /// Record the message of an error response body. `gpa` is scratch memory only; if it runs
    /// out the raw text is used.
    pub fn setMessageFromBody(self: *ErrorInfo, gpa: std.mem.Allocator, body: []const u8) void {
        var w: Writer = .fixed(&self.message_buffer);
        defer self.message_len = utf8Prefix(w.buffered());

        const text = std.mem.trim(u8, body, " \t\r\n");
        if (text.len == 0) {
            w.writeAll("status code (no body)") catch {};
            return;
        }
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        if (std.json.parseFromSliceLeaky(Value, arena.allocator(), text, .{})) |value| {
            const found = extractMessage(value, &w) catch true; // a full buffer still holds a message
            if (found and w.end != 0) return;
            w.end = 0;
        } else |_| {}
        w.writeAll(text[0..@min(text.len, max_raw_len)]) catch {};
    }
};

/// A body with no recognisable message is quoted up to this many bytes.
const max_raw_len = 200;

/// Length of the longest prefix of `bytes` that does not end inside a UTF-8 sequence.
fn utf8Prefix(bytes: []const u8) usize {
    var len = bytes.len;
    var back: usize = 0;
    while (len > 0 and back < 4) : (back += 1) {
        const c = bytes[len - 1];
        if (c < 0x80) break;
        len -= 1;
        if (c >= 0xc0) {
            const need = std.unicode.utf8ByteSequenceLength(c) catch 1;
            return if (need == back + 1) len + need else len;
        }
    }
    return len;
}

/// Write the human-readable message of an error body, trying in order: `error` (string),
/// `error.message`, `message`, `detail` (string), `detail.message`, and `detail` as a list of
/// validation entries (`questions.x.criteria: Field required; ...`). Returns false if none fits.
pub fn extractMessage(body: Value, w: *Writer) Writer.Error!bool {
    const object = switch (body) {
        .string => |s| {
            try w.writeAll(s);
            return s.len != 0;
        },
        .object => |o| o,
        else => return false,
    };
    if (object.get("error")) |err| switch (err) {
        .string => |s| return write(w, s),
        .object => |o| if (stringAt(o, "message")) |s| return write(w, s),
        else => {},
    };
    if (stringAt(object, "message")) |s| return write(w, s);
    const detail = object.get("detail") orelse return false;
    switch (detail) {
        .string => |s| return write(w, s),
        .object => |o| return if (stringAt(o, "message")) |s| write(w, s) else false,
        .array => |entries| {
            var wrote = false;
            for (entries.items) |entry| {
                if (entry != .object) continue;
                const msg = stringAt(entry.object, "msg") orelse continue;
                if (wrote) try w.writeAll("; ");
                wrote = true;
                var in_path = false;
                if (entry.object.get("loc")) |loc| if (loc == .array) {
                    for (loc.array.items) |part| {
                        switch (part) {
                            .string => |s| {
                                if (std.mem.eql(u8, s, "body")) continue;
                                if (in_path) try w.writeAll(".");
                                try w.writeAll(s);
                            },
                            .integer => |i| {
                                if (in_path) try w.writeAll(".");
                                try w.print("{d}", .{i});
                            },
                            else => continue,
                        }
                        in_path = true;
                    }
                };
                if (in_path) try w.writeAll(": ");
                try w.writeAll(msg);
            }
            return wrote;
        },
        else => return false,
    }
}

fn write(w: *Writer, s: []const u8) Writer.Error!bool {
    try w.writeAll(s);
    return true;
}

fn stringAt(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    return switch (object.get(key) orelse return null) {
        .string => |s| s,
        else => null,
    };
}

/// Parse `retry-after-ms` (milliseconds) or `Retry-After` (seconds). An HTTP date is not
/// supported and yields null.
pub fn parseRetryAfter(value: []const u8, unit: enum { milliseconds, seconds }) ?u64 {
    const text = std.mem.trim(u8, value, " \t");
    const number = if (text.len == 0) 0 else std.fmt.parseFloat(f64, text) catch return null;
    if (!std.math.isFinite(number) or number < 0) return null;
    const ms = switch (unit) {
        .milliseconds => number,
        .seconds => number * 1000,
    };
    if (ms > 86_400_000) return null; // more than a day is not a wait
    return @intFromFloat(@round(ms));
}

const testing = std.testing;

fn expectMessage(expected: []const u8, body: []const u8) !void {
    var info: ErrorInfo = .{};
    info.setMessageFromBody(testing.allocator, body);
    try testing.expectEqualStrings(expected, info.message());
}

test "message extraction follows the reference SDKs" {
    try expectMessage("e", "{\"error\":\"e\",\"message\":\"m\"}");
    try expectMessage("em", "{\"error\":{\"message\":\"em\"}}");
    try expectMessage("m", "{\"message\":\"m\",\"detail\":\"d\"}");
    try expectMessage("Invalid API key", "{\"detail\":\"Invalid API key\"}");
    try expectMessage("dm", "{\"detail\":{\"message\":\"dm\"}}");
    try expectMessage("questions.x.criteria: Field required; model: Bad model",
        \\{"detail":[{"loc":["body","questions","x","criteria"],"msg":"Field required","type":"missing"},
        \\{"loc":["body","model"],"msg":"Bad model","type":"value_error"}]}
    );
    try expectMessage("questions.urgency.criteria.0: Bad level", "{\"detail\":[{\"loc\":[\"body\",\"questions\",\"urgency\",\"criteria\",0],\"msg\":\"Bad level\"}]}");
    try expectMessage("no location", "{\"detail\":[{\"msg\":\"no location\"}]}");
}

test "message falls back to the raw body" {
    try expectMessage("Overloaded", "Overloaded");
    try expectMessage("status code (no body)", "");
    try expectMessage("status code (no body)", " \n");
    try expectMessage("{\"other\":1}", "{\"other\":1}");
    try expectMessage("plain", "\"plain\"");
}

test "long messages are cut at a character boundary" {
    var info: ErrorInfo = .{};
    info.setMessageFromBody(testing.allocator, "{\"detail\":\"" ++ ("\u{e9}" ** 300) ++ "\"}");
    try testing.expectEqual(info.message_buffer.len, info.message().len);
    try testing.expect(std.unicode.utf8ValidateSlice(info.message()));

    info.setMessageFromBody(testing.allocator, "x" ++ ("\u{20ac}" ** 300));
    try testing.expect(info.message().len <= max_raw_len);
    try testing.expect(std.unicode.utf8ValidateSlice(info.message()));
}

test "message survives allocation failure" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    var info: ErrorInfo = .{};
    info.setMessageFromBody(failing.allocator(), "{\"detail\":\"Invalid API key\"}");
    try testing.expectEqualStrings("{\"detail\":\"Invalid API key\"}", info.message());
}

test "parseRetryAfter" {
    try testing.expectEqual(250, parseRetryAfter("250", .milliseconds));
    try testing.expectEqual(2000, parseRetryAfter(" 2 ", .seconds));
    try testing.expectEqual(1500, parseRetryAfter("1.5", .seconds));
    try testing.expectEqual(0, parseRetryAfter("", .seconds));
    try testing.expectEqual(null, parseRetryAfter("-1", .seconds));
    try testing.expectEqual(null, parseRetryAfter("1e300", .milliseconds));
    try testing.expectEqual(null, parseRetryAfter("Wed, 21 Oct 2015 07:28:00 GMT", .seconds));
}

//! The HTTP client: sends a rubric to `POST {base_url}/v1/systemone` and returns the answers.

const Client = @This();

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const errors = @import("errors.zig");
const types = @import("types.zig");
const wire = @import("wire.zig");

pub const version = "0.0.0";
pub const default_base_url = "https://api.typesafe.ai";
pub const default_model = "jev-latest";
pub const api_key_env = "TYPESAFE_API_KEY";
pub const base_url_env = "TYPESAFE_BASE_URL";
pub const default_model_env = "TYPESAFE_DEFAULT_MODEL";

const system_one_path = "/v1/systemone";
const ident = "jev-zig/" ++ version;
const runtime = "zig/" ++ builtin.zig_version_string ++ " (" ++ @tagName(builtin.os.tag) ++ "; " ++ @tagName(builtin.cpu.arch) ++ ")";
/// A response body larger than this is refused.
const max_response_bytes = 8 * 1024 * 1024;

pub const Options = struct {
    /// null: `TYPESAFE_API_KEY` from `environ`.
    api_key: ?[]const u8 = null,
    /// null: `TYPESAFE_BASE_URL` from `environ`, else `https://api.typesafe.ai`.
    base_url: ?[]const u8 = null,
    /// null: `TYPESAFE_DEFAULT_MODEL` from `environ`, else `jev-latest`.
    model: ?[]const u8 = null,
    /// The process environment (`init.environ_map` in `main`), read for the three variables
    /// above. Without it only explicit options apply. Proxy variables such as `HTTPS_PROXY`
    /// are not used: Zig 0.16's `std.http.Client` does not start TLS inside a proxy tunnel, so
    /// an `https://` request through one would go out unencrypted.
    environ: ?*const std.process.Environ.Map = null,
    /// Sent with every request, for example a gateway's own key. Headers the client sets itself
    /// (Authorization, Accept, Content-Type, User-Agent, X-TypeSafe-*) cannot be replaced.
    extra_headers: []const std.http.Header = &.{},
};

pub const InitError = error{
    /// No key in `Options.api_key` or `TYPESAFE_API_KEY`.
    MissingApiKey,
    /// The key has whitespace, control or non-ASCII characters in it.
    InvalidApiKey,
    /// Not an `http://` or `https://` URL with a host.
    InvalidBaseUrl,
    /// A header name or value in `extra_headers` is empty or has a line break or colon in it.
    InvalidHeader,
    OutOfMemory,
};

pub const Request = struct {
    state: types.State,
    /// null: the client's model.
    model: ?[]const u8 = null,
};

pub const AskError = error{
    /// The state is not a JSON string, object or array.
    InvalidState,
    /// 400: the body breaks a request rule or exceeds the context length.
    BadRequest,
    /// 401: missing or invalid API key.
    Unauthorized,
    /// 403
    PermissionDenied,
    /// 404
    NotFound,
    /// 422: the request failed validation; `last_error.message()` names the field.
    UnprocessableEntity,
    /// 429
    RateLimited,
    /// Any 5xx, including TypeSafe's 529 Overloaded.
    ServerError,
    /// Any other status that is not 2xx.
    UnexpectedStatus,
    /// A 2xx body that does not hold the answers; see `last_error.diagnostics`.
    UnexpectedResponse,
    /// No complete response: DNS, connect, TLS, reset. See `last_error.transport`.
    ConnectionFailed,
    Canceled,
    OutOfMemory,
};

gpa: Allocator,
/// Owns the strings and headers below.
arena: std.heap.ArenaAllocator,
http: std.http.Client,
url: []const u8,
/// `Bearer <key>`. Never logged, printed or copied into an error.
authorization: []const u8,
model: []const u8,
headers: []const std.http.Header,
/// Details of the most recent call: status, server message, request id.
last_error: errors.ErrorInfo = .{},

/// `io` is used for all network I/O for the lifetime of the client. The client must not be
/// moved or copied after `init`.
pub fn init(gpa: Allocator, io: Io, options: Options) InitError!Client {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    const key = resolve(options.api_key, options.environ, api_key_env) orelse return error.MissingApiKey;
    for (key) |c| if (!std.ascii.isPrint(c) or c == ' ') return error.InvalidApiKey;

    const base = std.mem.trimEnd(u8, resolve(options.base_url, options.environ, base_url_env) orelse default_base_url, "/");
    const url = try std.mem.concat(a, u8, &.{ base, system_one_path });
    const uri = std.Uri.parse(url) catch return error.InvalidBaseUrl;
    if (!std.mem.eql(u8, uri.scheme, "http") and !std.mem.eql(u8, uri.scheme, "https")) return error.InvalidBaseUrl;
    if (uri.host == null or uri.host.?.isEmpty()) return error.InvalidBaseUrl;

    var headers: std.ArrayList(std.http.Header) = .empty;
    for (options.extra_headers) |header| {
        if (!validHeader(header)) return error.InvalidHeader;
        if (isProtected(header.name)) continue;
        try headers.append(a, .{ .name = try a.dupe(u8, header.name), .value = try a.dupe(u8, header.value) });
    }
    try headers.appendSlice(a, &.{
        .{ .name = "Accept", .value = "application/json" },
        .{ .name = "X-TypeSafe-SDK", .value = ident },
        .{ .name = "X-TypeSafe-Runtime", .value = runtime },
    });

    const client: Client = .{
        .gpa = gpa,
        .http = .{ .allocator = gpa, .io = io },
        .url = url,
        .authorization = try std.mem.concat(a, u8, &.{ "Bearer ", key }),
        .model = try a.dupe(u8, resolve(options.model, options.environ, default_model_env) orelse default_model),
        .headers = try headers.toOwnedSlice(a),
        .arena = arena,
    };
    return client;
}

pub fn deinit(c: *Client) void {
    c.http.deinit();
    c.arena.deinit();
    c.* = undefined;
}

/// Ask the questions of rubric `T` about `request.state` and return `T` filled with the answers.
/// On error, `last_error` has the details.
pub fn ask(c: *Client, comptime T: type, request: Request) AskError!T {
    return (try c.askResponse(T, request)).answers;
}

/// As `ask`, with the model id that answered and the token usage.
pub fn askResponse(c: *Client, comptime T: type, request: Request) AskError!wire.Response(T) {
    var body: Io.Writer.Allocating = .init(c.gpa);
    defer body.deinit();
    wire.encodeRequest(T, &body.writer, request.model orelse c.model, request.state) catch |err| switch (err) {
        error.InvalidState => return error.InvalidState,
        error.WriteFailed => return error.OutOfMemory,
    };
    const response = try c.post(body.written());
    defer c.gpa.free(response);
    return wire.decodeResponse(T, c.gpa, response, &c.last_error.diagnostics);
}

/// Prints the client without its key.
pub fn format(c: *const Client, w: *Io.Writer) Io.Writer.Error!void {
    try w.print("jev.Client{{ url = {s}, model = {s}, key = *** }}", .{ c.url, c.model });
}

const PostError = error{
    BadRequest,
    Unauthorized,
    PermissionDenied,
    NotFound,
    UnprocessableEntity,
    RateLimited,
    ServerError,
    UnexpectedStatus,
    ConnectionFailed,
    Canceled,
    OutOfMemory,
};

/// Send one request and return the body of a 2xx response. Caller frees it with `c.gpa`.
fn post(c: *Client, body: []const u8) PostError![]u8 {
    c.last_error = .{};
    const uri = std.Uri.parse(c.url) catch unreachable; // checked in init

    var request = c.http.request(.POST, uri, .{
        .redirect_behavior = .unhandled,
        .headers = .{
            .authorization = .{ .override = c.authorization },
            .user_agent = .{ .override = ident },
            .content_type = .{ .override = "application/json" },
        },
        .extra_headers = c.headers,
    }) catch |err| return c.transport(err);
    defer request.deinit();

    request.transfer_encoding = .{ .content_length = body.len };
    var body_writer = request.sendBodyUnflushed(&.{}) catch |err| return c.transport(err);
    body_writer.writer.writeAll(body) catch |err| return c.transport(err);
    body_writer.end() catch |err| return c.transport(err);
    request.connection.?.flush() catch |err| return c.transport(err);

    var response = request.receiveHead(&.{}) catch |err| return c.transport(err);
    const status = response.head.status;
    const content_encoding = response.head.content_encoding;
    c.last_error.status = @intFromEnum(status);
    {
        // Header strings are only valid until the body reader is created.
        var retry_after: ?u64 = null;
        var retry_after_ms: ?u64 = null;
        var it = response.head.iterateHeaders();
        while (it.next()) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "x-typesafe-request-id")) {
                c.last_error.setRequestId(header.value);
            } else if (std.ascii.eqlIgnoreCase(header.name, "retry-after-ms")) {
                retry_after_ms = errors.parseRetryAfter(header.value, .milliseconds);
            } else if (std.ascii.eqlIgnoreCase(header.name, "retry-after")) {
                retry_after = errors.parseRetryAfter(header.value, .seconds);
            }
        }
        c.last_error.retry_after_ms = retry_after_ms orelse retry_after;
    }

    const decompress_buffer: []u8 = switch (content_encoding) {
        .identity => &.{},
        .zstd => try c.gpa.alloc(u8, std.compress.zstd.default_window_len),
        .deflate, .gzip => try c.gpa.alloc(u8, std.compress.flate.max_window_len),
        .compress => return c.transport(error.UnsupportedCompressionMethod),
    };
    defer c.gpa.free(decompress_buffer);
    var transfer_buffer: [4096]u8 = undefined;
    var decompress: std.http.Decompress = undefined;
    const reader = response.readerDecompressing(&transfer_buffer, &decompress, decompress_buffer);
    const text = reader.allocRemaining(c.gpa, .limited(max_response_bytes)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.StreamTooLong => return c.transport(error.StreamTooLong),
        error.ReadFailed => return c.transport(response.bodyErr() orelse error.ReadFailed),
    };
    if (status.class() == .success) return text;

    defer c.gpa.free(text);
    c.last_error.setMessageFromBody(c.gpa, text);
    return statusError(@intFromEnum(status));
}

fn statusError(status: u16) PostError {
    return switch (status) {
        400 => error.BadRequest,
        401 => error.Unauthorized,
        403 => error.PermissionDenied,
        404 => error.NotFound,
        422 => error.UnprocessableEntity,
        429 => error.RateLimited,
        500...599 => error.ServerError,
        else => error.UnexpectedStatus,
    };
}

fn transport(c: *Client, err: anyerror) error{ ConnectionFailed, Canceled, OutOfMemory } {
    switch (err) {
        error.Canceled => return error.Canceled,
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            c.last_error.transport = err;
            return error.ConnectionFailed;
        },
    }
}

/// An explicit value wins; otherwise the trimmed environment value; blank counts as unset.
fn resolve(explicit: ?[]const u8, environ: ?*const std.process.Environ.Map, name: []const u8) ?[]const u8 {
    const raw = explicit orelse (if (environ) |map| map.get(name) else null) orelse return null;
    const value = std.mem.trim(u8, raw, " \t\r\n");
    return if (value.len == 0) null else value;
}

fn validHeader(header: std.http.Header) bool {
    if (header.name.len == 0) return false;
    if (std.mem.indexOfAny(u8, header.name, ":\r\n ") != null) return false;
    return std.mem.indexOfAny(u8, header.value, "\r\n") == null;
}

fn isProtected(name: []const u8) bool {
    for ([_][]const u8{ "authorization", "accept", "content-type", "content-length", "user-agent", "host" }) |protected| {
        if (std.ascii.eqlIgnoreCase(name, protected)) return true;
    }
    return std.ascii.startsWithIgnoreCase(name, "x-typesafe-");
}

// ---- tests -------------------------------------------------------------------------------------

const testing = std.testing;

fn testEnviron(pairs: []const [2][]const u8) !std.process.Environ.Map {
    var map: std.process.Environ.Map = .init(testing.allocator);
    errdefer map.deinit();
    for (pairs) |pair| try map.put(pair[0], pair[1]);
    return map;
}

test "defaults" {
    var c = try Client.init(testing.allocator, testing.io, .{ .api_key = "sk-test" });
    defer c.deinit();
    try testing.expectEqualStrings("https://api.typesafe.ai/v1/systemone", c.url);
    try testing.expectEqualStrings("jev-latest", c.model);
    try testing.expectEqualStrings("Bearer sk-test", c.authorization);
}

test "environment fills what the options leave out; explicit options win" {
    var environ = try testEnviron(&.{
        .{ api_key_env, "  sk-env\n" },
        .{ base_url_env, "https://gateway.example/typesafe/" },
        .{ default_model_env, "jev-1.13.0" },
    });
    defer environ.deinit();

    var from_env = try Client.init(testing.allocator, testing.io, .{ .environ = &environ });
    defer from_env.deinit();
    try testing.expectEqualStrings("Bearer sk-env", from_env.authorization);
    try testing.expectEqualStrings("https://gateway.example/typesafe/v1/systemone", from_env.url);
    try testing.expectEqualStrings("jev-1.13.0", from_env.model);

    var explicit = try Client.init(testing.allocator, testing.io, .{
        .environ = &environ,
        .api_key = "sk-explicit",
        .base_url = "http://localhost:8080",
        .model = "jev-preview",
    });
    defer explicit.deinit();
    try testing.expectEqualStrings("Bearer sk-explicit", explicit.authorization);
    try testing.expectEqualStrings("http://localhost:8080/v1/systemone", explicit.url);
    try testing.expectEqualStrings("jev-preview", explicit.model);
}

test "blank environment values count as unset" {
    var environ = try testEnviron(&.{ .{ api_key_env, "   " }, .{ default_model_env, "" } });
    defer environ.deinit();
    try testing.expectError(error.MissingApiKey, Client.init(testing.allocator, testing.io, .{ .environ = &environ }));
    var c = try Client.init(testing.allocator, testing.io, .{ .environ = &environ, .api_key = "k" });
    defer c.deinit();
    try testing.expectEqualStrings("jev-latest", c.model);
}

test "bad configuration is rejected" {
    const io = testing.io;
    const gpa = testing.allocator;
    try testing.expectError(error.MissingApiKey, Client.init(gpa, io, .{}));
    try testing.expectError(error.InvalidApiKey, Client.init(gpa, io, .{ .api_key = "sk test" }));
    try testing.expectError(error.InvalidApiKey, Client.init(gpa, io, .{ .api_key = "sk-\x01" }));
    try testing.expectError(error.InvalidApiKey, Client.init(gpa, io, .{ .api_key = "sk-\u{e9}" }));
    try testing.expectError(error.InvalidBaseUrl, Client.init(gpa, io, .{ .api_key = "k", .base_url = "api.typesafe.ai" }));
    try testing.expectError(error.InvalidBaseUrl, Client.init(gpa, io, .{ .api_key = "k", .base_url = "ftp://api.typesafe.ai" }));
    try testing.expectError(error.InvalidBaseUrl, Client.init(gpa, io, .{ .api_key = "k", .base_url = "https://" }));
    try testing.expectError(error.InvalidHeader, Client.init(gpa, io, .{ .api_key = "k", .extra_headers = &.{.{ .name = "x", .value = "a\r\nb" }} }));
    try testing.expectError(error.InvalidHeader, Client.init(gpa, io, .{ .api_key = "k", .extra_headers = &.{.{ .name = "", .value = "a" }} }));
}

test "extra headers are kept, except the ones the client owns" {
    var c = try Client.init(testing.allocator, testing.io, .{
        .api_key = "sk-test",
        .extra_headers = &.{
            .{ .name = "cf-aig-authorization", .value = "Bearer gw-key" },
            .{ .name = "Authorization", .value = "Bearer other" },
            .{ .name = "X-TypeSafe-SDK", .value = "spoof" },
        },
    });
    defer c.deinit();
    try testing.expectEqual(4, c.headers.len);
    try testing.expectEqualStrings("cf-aig-authorization", c.headers[0].name);
    for (c.headers) |header| try testing.expect(!std.mem.eql(u8, header.value, "Bearer other") and !std.mem.eql(u8, header.value, "spoof"));
}

test "formatting a client does not show the key" {
    var c = try Client.init(testing.allocator, testing.io, .{ .api_key = "sk-very-secret" });
    defer c.deinit();
    var buffer: [256]u8 = undefined;
    const shown = try std.fmt.bufPrint(&buffer, "{f}", .{&c});
    try testing.expect(std.mem.indexOf(u8, shown, "very-secret") == null);
    try testing.expect(std.mem.indexOf(u8, shown, "api.typesafe.ai") != null);
}

test "status codes map to errors" {
    try testing.expectEqual(error.BadRequest, statusError(400));
    try testing.expectEqual(error.Unauthorized, statusError(401));
    try testing.expectEqual(error.PermissionDenied, statusError(403));
    try testing.expectEqual(error.NotFound, statusError(404));
    try testing.expectEqual(error.UnprocessableEntity, statusError(422));
    try testing.expectEqual(error.RateLimited, statusError(429));
    try testing.expectEqual(error.ServerError, statusError(500));
    try testing.expectEqual(error.ServerError, statusError(529));
    try testing.expectEqual(error.UnexpectedStatus, statusError(413));
    try testing.expectEqual(error.UnexpectedStatus, statusError(302));
}

test "allocation failure in init leaks nothing" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var c = try Client.init(gpa, testing.io, .{
                .api_key = "sk-test",
                .extra_headers = &.{.{ .name = "x-tenant", .value = "acme" }},
            });
            c.deinit();
        }
    }.run, .{});
}

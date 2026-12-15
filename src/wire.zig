//! JSON encoding of requests and decoding of responses. See docs/wire.md.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Value = std.json.Value;

const rubric = @import("rubric.zig");
const types = @import("types.zig");

pub const EncodeError = Writer.Error || error{InvalidState};

/// Write the body of `POST /v1/systemone` for rubric `T`.
///
/// `error.InvalidState`: the state is not a JSON string, object or array. A `.json` state is
/// only checked by its first character; the rest is sent as given.
pub fn encodeRequest(comptime T: type, w: *Writer, model: []const u8, state: types.State) EncodeError!void {
    try w.writeAll("{\"model\":");
    try std.json.Stringify.encodeJsonString(model, .{}, w);
    try w.writeAll(",\"state\":");
    try writeState(w, state);
    try w.writeAll(",\"questions\":" ++ comptime rubric.questionsJson(T));
    try w.writeAll("}");
}

pub const EncodeRawError = EncodeError || error{InvalidQuestions};

/// Write the body of `POST /v1/systemone` from questions built at run time.
///
/// `error.InvalidQuestions`: `questions` is not an object with at least one entry, or `assets`
/// is given and is not an object. What is inside them is left to the API to check.
pub fn encodeRawRequest(
    w: *Writer,
    model: []const u8,
    state: types.State,
    questions: std.json.Value,
    assets: ?std.json.Value,
) EncodeRawError!void {
    if (questions != .object or questions.object.count() == 0) return error.InvalidQuestions;
    if (assets) |a| if (a != .object) return error.InvalidQuestions;

    try w.writeAll("{\"model\":");
    try std.json.Stringify.encodeJsonString(model, .{}, w);
    try w.writeAll(",\"state\":");
    try writeState(w, state);
    try w.writeAll(",\"questions\":");
    try std.json.Stringify.value(questions, .{}, w);
    if (assets) |a| {
        try w.writeAll(",\"assets\":");
        try std.json.Stringify.value(a, .{}, w);
    }
    try w.writeAll("}");
}

fn writeState(w: *Writer, state: types.State) EncodeError!void {
    switch (state) {
        .text => |text| try std.json.Stringify.encodeJsonString(text, .{}, w),
        .json => |json| {
            const trimmed = std.mem.trim(u8, json, " \t\r\n");
            if (trimmed.len == 0) return error.InvalidState;
            switch (trimmed[0]) {
                '{', '[', '"' => try w.writeAll(trimmed),
                else => return error.InvalidState,
            }
        },
        .value => |value| switch (value) {
            .string, .object, .array => try std.json.Stringify.value(value, .{}, w),
            else => return error.InvalidState,
        },
    }
}

/// Encode any Zig value as JSON for use as `State{ .json = ... }`. Caller owns the result.
pub fn stateJson(gpa: Allocator, value: anytype) error{OutOfMemory}![]u8 {
    return std.json.Stringify.valueAlloc(gpa, value, .{});
}

/// Why a response could not be decoded, and where.
pub const Diagnostics = struct {
    pub const Reason = enum {
        none,
        /// The body is not JSON.
        invalid_json,
        /// A required field or answer is absent.
        missing,
        /// A field has the wrong JSON type, or a number is not finite.
        wrong_type,
        /// The answer's `type` is not the kind the rubric field asks for.
        kind_mismatch,
        /// A choice answer names an option the enum does not have.
        unknown_option,
    };

    reason: Reason = .none,
    path_buffer: [160]u8 = undefined,
    path_len: usize = 0,

    /// Dotted path to the offending field, such as `answers.category.confidence`. Empty for the
    /// body as a whole. A path longer than the buffer is cut short.
    pub fn path(self: *const Diagnostics) []const u8 {
        return self.path_buffer[0..self.path_len];
    }

    fn set(self: *Diagnostics, reason: Reason, parts: []const []const u8) void {
        self.reason = reason;
        var w: Writer = .fixed(&self.path_buffer);
        for (parts, 0..) |part, i| {
            if (i != 0) w.writeAll(".") catch break;
            w.writeAll(part) catch {
                const room = self.path_buffer.len - w.end;
                w.writeAll(part[0..@min(part.len, room)]) catch {};
                break;
            };
        }
        self.path_len = w.end;
    }
};

pub const DecodeError = error{ UnexpectedResponse, OutOfMemory };

/// Model ids longer than this are cut short in `Response.model`.
pub const max_model_len = 96;

/// A decoded response. Holds no pointers, so it outlives the body it was read from.
pub fn Response(comptime T: type) type {
    return struct {
        /// The rubric, filled with the answers.
        answers: T,
        usage: types.Usage,
        model_buffer: [max_model_len]u8,
        model_len: u8,

        /// The versioned model id that answered, such as `jev-1.14.0`.
        pub fn model(self: *const @This()) []const u8 {
            return self.model_buffer[0..self.model_len];
        }
    };
}

/// Decode a 200 body of `POST /v1/systemone` into rubric `T`.
///
/// `gpa` is used for scratch memory only; nothing is retained. On `error.UnexpectedResponse`,
/// `diagnostics` (if given) says which field was wrong and why. Unknown fields, answers the rubric
/// does not ask for, and a missing `usage` are accepted.
pub fn decodeResponse(comptime T: type, gpa: Allocator, body: []const u8, diagnostics: ?*Diagnostics) DecodeError!Response(T) {
    var scratch: Diagnostics = .{};
    const diag = diagnostics orelse &scratch;
    diag.* = .{};

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const root = std.json.parseFromSliceLeaky(Value, arena_state.allocator(), body, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return fail(diag, .invalid_json, &.{}),
    };
    if (root != .object) return fail(diag, .wrong_type, &.{});

    var out: Response(T) = undefined;

    const model_text = try getString(diag, root.object, &.{"model"});
    out.model_len = @intCast(@min(model_text.len, max_model_len));
    @memcpy(out.model_buffer[0..out.model_len], model_text[0..out.model_len]);

    out.usage = .{};
    if (root.object.get("usage")) |usage| {
        if (usage == .object) {
            out.usage.input_tokens = tokenCount(usage.object.get("input_tokens"));
            out.usage.output_tokens = tokenCount(usage.object.get("output_tokens"));
        }
    }

    const answers = root.object.get("answers") orelse return fail(diag, .missing, &.{"answers"});
    if (answers != .object) return fail(diag, .wrong_type, &.{"answers"});

    inline for (comptime rubric.questions(T)) |q| {
        const F = @FieldType(T, q.name);
        const answer = answers.object.get(q.name) orelse return fail(diag, .missing, &.{ "answers", q.name });
        if (answer != .object) return fail(diag, .wrong_type, &.{ "answers", q.name });
        const a = answer.object;
        const kind = try getString(diag, a, &.{ "answers", q.name, "type" });
        const expected = switch (q.kind) {
            .yes => "noul",
            .choice => "choice",
            .score => "score",
        };
        if (!std.mem.eql(u8, kind, expected)) return fail(diag, .kind_mismatch, &.{ "answers", q.name, "type" });

        @field(out.answers, q.name) = switch (q.kind) {
            .yes => types.Yes{ .probability = try getNumber(diag, a, &.{ "answers", q.name, "noul" }) },
            .choice => choice: {
                const E = F.Option;
                const chosen = try getString(diag, a, &.{ "answers", q.name, "choice" });
                const value = std.meta.stringToEnum(E, chosen) orelse return fail(diag, .unknown_option, &.{ "answers", q.name, "choice" });
                const probabilities = try getObject(diag, a, &.{ "answers", q.name, "probabilities" });
                var table: std.enums.EnumArray(E, f32) = .initFill(0);
                inline for (@typeInfo(E).@"enum".fields) |tag| {
                    table.set(@field(E, tag.name), try getNumber(diag, probabilities, &.{ "answers", q.name, "probabilities", tag.name }));
                }
                break :choice F{
                    .value = value,
                    .confidence = try getNumber(diag, a, &.{ "answers", q.name, "confidence" }),
                    .probabilities = table,
                };
            },
            .score => score: {
                const probabilities = try getObject(diag, a, &.{ "answers", q.name, "probabilities" });
                var levels: [types.max_score_levels]f32 = @splat(0);
                inline for (0..q.levels.len) |level| {
                    const key = std.fmt.comptimePrint("{d}", .{level});
                    levels[level] = try getNumber(diag, probabilities, &.{ "answers", q.name, "probabilities", key });
                }
                break :score types.Score{
                    .value = try getNumber(diag, a, &.{ "answers", q.name, "score" }),
                    .confidence = try getNumber(diag, a, &.{ "answers", q.name, "confidence" }),
                    .level_count = q.levels.len,
                    .level_probabilities = levels,
                };
            },
        };
    }
    return out;
}

fn fail(diag: *Diagnostics, reason: Diagnostics.Reason, parts: []const []const u8) error{UnexpectedResponse} {
    diag.set(reason, parts);
    return error.UnexpectedResponse;
}

/// The member of `object` named by the last element of `parts`; `parts` is its full path.
fn member(diag: *Diagnostics, object: std.json.ObjectMap, parts: []const []const u8) error{UnexpectedResponse}!Value {
    return object.get(parts[parts.len - 1]) orelse fail(diag, .missing, parts);
}

fn getString(diag: *Diagnostics, object: std.json.ObjectMap, parts: []const []const u8) error{UnexpectedResponse}![]const u8 {
    return switch (try member(diag, object, parts)) {
        .string => |s| s,
        else => fail(diag, .wrong_type, parts),
    };
}

fn getObject(diag: *Diagnostics, object: std.json.ObjectMap, parts: []const []const u8) error{UnexpectedResponse}!std.json.ObjectMap {
    return switch (try member(diag, object, parts)) {
        .object => |o| o,
        else => fail(diag, .wrong_type, parts),
    };
}

fn getNumber(diag: *Diagnostics, object: std.json.ObjectMap, parts: []const []const u8) error{UnexpectedResponse}!f32 {
    const number: f64 = switch (try member(diag, object, parts)) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => return fail(diag, .wrong_type, parts),
    };
    const narrowed: f32 = @floatCast(number);
    if (!std.math.isFinite(narrowed)) return fail(diag, .wrong_type, parts);
    return narrowed;
}

fn tokenCount(value: ?Value) ?u64 {
    return switch (value orelse return null) {
        .integer => |i| if (i >= 0) @intCast(i) else null,
        else => null,
    };
}

// ---- tests -------------------------------------------------------------------------------------

const testing = std.testing;
const Yes = types.Yes;
const Choice = types.Choice;
const Score = types.Score;

/// The three single-question rubrics of the API reference examples (docs/wire.md sections 2 and 3).
const Billing = struct {
    billing: Yes,
    pub const jev_meta = .{ .billing = .{ .instructions = "Is this message about billing?" } };
};
const Tone = struct {
    tone: Choice(enum { angry, calm, excited }),
    pub const jev_meta = .{ .tone = .{
        .instructions = "What is the tone of this message?",
        .criteria = .{
            .angry = "An upset or hostile message",
            .calm = "A neutral or polite message",
            .excited = "An enthusiastic or eager message",
        },
    } };
};
const Urgency = struct {
    urgency: Score,
    pub const jev_meta = .{ .urgency = .{
        .instructions = "How urgent is this message?",
        .criteria = .{ "Can wait", "Needs attention this week", "Needs attention today" },
    } };
};
/// The mixed request used by the reference SDKs' round-trip tests.
const Triage = struct {
    department: Choice(enum { billing, technical, sales }),
    frustration: Score,
    is_urgent: Yes,
    pub const jev_meta = .{
        .department = .{
            .instructions = "Which team should handle this",
            .criteria = .{
                .billing = "Payment or subscription issues",
                .technical = "Bugs or integration problems",
                .sales = "Pricing or account questions",
            },
        },
        .frustration = .{ .instructions = "How frustrated", .criteria = .{ "Calm", "Frustrated", "Very angry" } },
        .is_urgent = .{ .instructions = "The message conveys urgency" },
    };
};

const charged_twice = "I was charged twice for my subscription this month. Please refund the extra charge.";

fn expectRequest(comptime T: type, model: []const u8, state: types.State, comptime fixture: []const u8) !void {
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try encodeRequest(T, &out.writer, model, state);
    const ours = try std.json.parseFromSlice(Value, testing.allocator, out.written(), .{});
    defer ours.deinit();
    const theirs = try std.json.parseFromSlice(Value, testing.allocator, @embedFile(fixture), .{});
    defer theirs.deinit();
    try expectJsonEqual(theirs.value, ours.value);
}

/// Deep equality, including the order of object keys: question order must reach the wire.
fn expectJsonEqual(expected: Value, actual: Value) !void {
    try testing.expectEqual(std.meta.activeTag(expected), std.meta.activeTag(actual));
    switch (expected) {
        .null => {},
        .bool => |b| try testing.expectEqual(b, actual.bool),
        .integer => |i| try testing.expectEqual(i, actual.integer),
        .float => |f| try testing.expectEqual(f, actual.float),
        .number_string => |s| try testing.expectEqualStrings(s, actual.number_string),
        .string => |s| try testing.expectEqualStrings(s, actual.string),
        .array => |a| {
            try testing.expectEqual(a.items.len, actual.array.items.len);
            for (a.items, actual.array.items) |e, x| try expectJsonEqual(e, x);
        },
        .object => |o| {
            try testing.expectEqual(o.count(), actual.object.count());
            for (o.keys(), actual.object.keys()) |e, x| try testing.expectEqualStrings(e, x);
            for (o.values(), actual.object.values()) |e, x| try expectJsonEqual(e, x);
        },
    }
}

test "request fixtures: noul, choice, score" {
    try expectRequest(Billing, "jev-latest", .{ .text = charged_twice }, "testdata/request_noul.json");
    try expectRequest(Tone, "jev-latest", .{ .text = charged_twice }, "testdata/request_choice.json");
    try expectRequest(Urgency, "jev-latest", .{ .text = charged_twice }, "testdata/request_score.json");
}

test "request fixture: mixed questions keep field order" {
    try expectRequest(Triage, "jev-latest", .{ .text = "Stripe keeps failing. ASAP." }, "testdata/request_triage.json");
}

test "request: exact bytes" {
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try encodeRequest(Billing, &out.writer, "jev-\"x\"", .{ .text = "a\nb" });
    try testing.expectEqualStrings(
        \\{"model":"jev-\"x\"","state":"a\nb","questions":{"billing":{"type":"noul","instructions":"Is this message about billing?"}}}
    , out.written());
}

test "request: state as encoded JSON, as a Zig value and as a json.Value" {
    const expected =
        \\{"model":"m","state":{"subject":"Duplicate charge","message":"Please help."},"questions":{"billing":{"type":"noul","instructions":"Is this message about billing?"}}}
    ;
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();

    try encodeRequest(Billing, &out.writer, "m", .{ .json = " {\"subject\":\"Duplicate charge\",\"message\":\"Please help.\"}\n" });
    try testing.expectEqualStrings(expected, out.written());

    out.clearRetainingCapacity();
    const Ticket = struct { subject: []const u8, message: []const u8 };
    const json = try stateJson(testing.allocator, Ticket{ .subject = "Duplicate charge", .message = "Please help." });
    defer testing.allocator.free(json);
    try encodeRequest(Billing, &out.writer, "m", .{ .json = json });
    try testing.expectEqualStrings(expected, out.written());

    out.clearRetainingCapacity();
    const parsed = try std.json.parseFromSlice(Value, testing.allocator, json, .{});
    defer parsed.deinit();
    try encodeRequest(Billing, &out.writer, "m", .{ .value = parsed.value });
    try testing.expectEqualStrings(expected, out.written());
}

test "request: a state that is not a string, object or array is rejected" {
    var buffer: [512]u8 = undefined;
    for ([_]types.State{ .{ .json = "42" }, .{ .json = "  " }, .{ .json = "null" }, .{ .value = .{ .integer = 1 } }, .{ .value = .null } }) |state| {
        var w: Writer = .fixed(&buffer);
        try testing.expectError(error.InvalidState, encodeRequest(Billing, &w, "m", state));
    }
}

test "response fixture: noul" {
    const r = try decodeResponse(Billing, testing.allocator, @embedFile("testdata/response_noul.json"), null);
    try testing.expectEqualStrings("jev-latest", r.model());
    try testing.expectApproxEqAbs(0.98, r.answers.billing.probability, 1e-6);
    try testing.expect(r.answers.billing.isYes(0.8));
    try testing.expectEqual(120, r.usage.input_tokens);
    try testing.expectEqual(12, r.usage.output_tokens);
}

test "response fixture: choice" {
    const r = try decodeResponse(Tone, testing.allocator, @embedFile("testdata/response_choice.json"), null);
    const tone = r.answers.tone;
    try testing.expectEqual(.calm, tone.value);
    try testing.expectApproxEqAbs(0.7, tone.confidence, 1e-6);
    try testing.expectApproxEqAbs(0.15, tone.probabilities.get(.angry), 1e-6);
    try testing.expectApproxEqAbs(0.8, tone.probabilities.get(.calm), 1e-6);
    try testing.expectApproxEqAbs(0.05, tone.probabilities.get(.excited), 1e-6);
}

test "response fixture: score" {
    const r = try decodeResponse(Urgency, testing.allocator, @embedFile("testdata/response_score.json"), null);
    const urgency = r.answers.urgency;
    try testing.expectApproxEqAbs(1.7, urgency.value, 1e-6);
    try testing.expectApproxEqAbs(0.55, urgency.confidence, 1e-6);
    try testing.expectEqual(3, urgency.probabilities().len);
    try testing.expectApproxEqAbs(0.8, urgency.probabilities()[2], 1e-6);
    try testing.expectEqual(2, urgency.mostLikelyLevel());
}

test "response fixture: mixed answers, an unknown answer type and unknown fields" {
    const r = try decodeResponse(Triage, testing.allocator, @embedFile("testdata/response_triage.json"), null);
    try testing.expectEqualStrings("jev-1.14.0", r.model());
    try testing.expectEqual(.technical, r.answers.department.value);
    try testing.expectApproxEqAbs(0.001, r.answers.department.probabilities.get(.sales), 1e-6);
    try testing.expectApproxEqAbs(1.035, r.answers.frustration.value, 1e-6);
    try testing.expectEqual(1, r.answers.frustration.mostLikelyLevel());
    try testing.expectApproxEqAbs(0.999, r.answers.is_urgent.probability, 1e-6);
    try testing.expectEqual(312, r.usage.input_tokens);
}

test "response: usage may be absent or empty; integers are accepted as numbers" {
    const body =
        \\{"model":"m","answers":{"billing":{"type":"noul","noul":1}}}
    ;
    const r = try decodeResponse(Billing, testing.allocator, body, null);
    try testing.expectEqual(1.0, r.answers.billing.probability);
    try testing.expectEqual(null, r.usage.input_tokens);
    const empty =
        \\{"model":"m","answers":{"billing":{"type":"noul","noul":0.5}},"usage":{}}
    ;
    try testing.expectEqual(null, (try decodeResponse(Billing, testing.allocator, empty, null)).usage.output_tokens);
}

fn expectFailure(comptime T: type, body: []const u8, reason: Diagnostics.Reason, path: []const u8) !void {
    var diag: Diagnostics = .{};
    try testing.expectError(error.UnexpectedResponse, decodeResponse(T, testing.allocator, body, &diag));
    try testing.expectEqual(reason, diag.reason);
    try testing.expectEqualStrings(path, diag.path());
    // The same failure without diagnostics.
    try testing.expectError(error.UnexpectedResponse, decodeResponse(T, testing.allocator, body, null));
}

test "response: failures name the field" {
    try expectFailure(Billing, "<html>", .invalid_json, "");
    try expectFailure(Billing, "{\"model\":\"m\"} trailing", .invalid_json, "");
    try expectFailure(Billing, "[]", .wrong_type, "");
    try expectFailure(Billing, "{\"answers\":{}}", .missing, "model");
    try expectFailure(Billing, "{\"model\":7,\"answers\":{}}", .wrong_type, "model");
    try expectFailure(Billing, "{\"model\":\"m\"}", .missing, "answers");
    try expectFailure(Billing, "{\"model\":\"m\",\"answers\":[]}", .wrong_type, "answers");
    try expectFailure(Billing, "{\"model\":\"m\",\"answers\":{}}", .missing, "answers.billing");
    try expectFailure(Billing, "{\"model\":\"m\",\"answers\":{\"billing\":0.9}}", .wrong_type, "answers.billing");
    try expectFailure(Billing, "{\"model\":\"m\",\"answers\":{\"billing\":{\"noul\":0.9}}}", .missing, "answers.billing.type");
    try expectFailure(Billing, "{\"model\":\"m\",\"answers\":{\"billing\":{\"type\":\"score\"}}}", .kind_mismatch, "answers.billing.type");
    try expectFailure(Billing, "{\"model\":\"m\",\"answers\":{\"billing\":{\"type\":\"noul\"}}}", .missing, "answers.billing.noul");
    try expectFailure(Billing, "{\"model\":\"m\",\"answers\":{\"billing\":{\"type\":\"noul\",\"noul\":\"high\"}}}", .wrong_type, "answers.billing.noul");
    try expectFailure(Billing, "{\"model\":\"m\",\"answers\":{\"billing\":{\"type\":\"noul\",\"noul\":1e400}}}", .wrong_type, "answers.billing.noul");

    try expectFailure(Tone,
        \\{"model":"m","answers":{"tone":{"type":"choice","choice":"furious","confidence":0.5,"probabilities":{"angry":0.5,"calm":0.4,"excited":0.1}}}}
    , .unknown_option, "answers.tone.choice");
    try expectFailure(Tone,
        \\{"model":"m","answers":{"tone":{"type":"choice","choice":"calm","probabilities":{"angry":0.5,"calm":0.4,"excited":0.1}}}}
    , .missing, "answers.tone.confidence");
    try expectFailure(Tone,
        \\{"model":"m","answers":{"tone":{"type":"choice","choice":"calm","confidence":0.5,"probabilities":{"angry":0.5,"calm":0.4}}}}
    , .missing, "answers.tone.probabilities.excited");

    try expectFailure(Urgency,
        \\{"model":"m","answers":{"urgency":{"type":"score","score":1.7,"confidence":0.5,"probabilities":{"0":0.1,"1":"x","2":0.8}}}}
    , .wrong_type, "answers.urgency.probabilities.1");
    try expectFailure(Urgency,
        \\{"model":"m","answers":{"urgency":{"type":"score","score":1.7,"confidence":0.5,"probabilities":{"0":0.1,"1":0.1}}}}
    , .missing, "answers.urgency.probabilities.2");
    try expectFailure(Urgency,
        \\{"model":"m","answers":{"urgency":{"type":"score","confidence":0.5,"probabilities":{"0":0.1,"1":0.1,"2":0.8}}}}
    , .missing, "answers.urgency.score");
}

test "response: a long path or model id is cut short, not overflowed" {
    const R = struct {
        a_question_with_a_very_long_name_that_goes_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on: Yes,
        pub const jev_meta = .{ .a_question_with_a_very_long_name_that_goes_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on_and_on = .{ .instructions = "x" } };
    };
    var diag: Diagnostics = .{};
    try testing.expectError(error.UnexpectedResponse, decodeResponse(R, testing.allocator, "{\"model\":\"m\",\"answers\":{}}", &diag));
    try testing.expectEqual(diag.path_buffer.len, diag.path().len);
    try testing.expect(std.mem.startsWith(u8, diag.path(), "answers.a_question_with"));

    const body = "{\"model\":\"" ++ ("m" ** 300) ++ "\",\"answers\":{\"billing\":{\"type\":\"noul\",\"noul\":0.5}}}";
    const r = try decodeResponse(Billing, testing.allocator, body, null);
    try testing.expectEqual(max_model_len, r.model().len);
}

test "response: allocation failure is reported as OutOfMemory and leaks nothing" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            _ = try decodeResponse(Triage, gpa, @embedFile("testdata/response_triage.json"), null);
        }
    }.run, .{});
}

test "encodeRawRequest writes questions and assets as given" {
    const questions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"where":{"type":"box","instructions":"Where is the logo?"}}
    , .{});
    defer questions.deinit();
    const assets = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"img1":{"type":"image","data":"AAAA"}}
    , .{});
    defer assets.deinit();

    var buffer: [512]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try encodeRawRequest(&w, "jev-latest", .{ .text = "see img1" }, questions.value, assets.value);
    try testing.expectEqualStrings(
        \\{"model":"jev-latest","state":"see img1","questions":{"where":{"type":"box","instructions":"Where is the logo?"}},"assets":{"img1":{"type":"image","data":"AAAA"}}}
    , w.buffered());

    w = .fixed(&buffer);
    try testing.expectError(error.InvalidQuestions, encodeRawRequest(&w, "m", .{ .text = "x" }, .{ .array = .init(testing.allocator) }, null));
    try testing.expectError(error.InvalidQuestions, encodeRawRequest(&w, "m", .{ .text = "x" }, questions.value, .{ .bool = true }));
}

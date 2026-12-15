//! Comptime mapping from a rubric struct to its questions.
//!
//! A rubric is a struct whose fields are `jev.Yes`, `jev.Choice(E)` or `jev.Score`. An optional
//! `pub const jev_meta` gives each field its `instructions` and `criteria`:
//!
//! ```zig
//! const Triage = struct {
//!     urgent: jev.Yes,
//!     category: jev.Choice(enum { billing, technical, other }),
//!     severity: jev.Score,
//!
//!     pub const jev_meta = .{
//!         .urgent = .{
//!             .instructions = "The customer needs action within 24 hours",
//!             .criteria = .{ .yes = "A deadline or a threat to leave", .no = "Routine" },
//!         },
//!         .category = .{
//!             .instructions = "What is the ticket about?",
//!             .criteria = .{ .billing = "payments, refunds, invoices" }, // others: name only
//!         },
//!         .severity = .{
//!             .instructions = "How much harm the issue causes",
//!             .criteria = .{ "None", "Some", "Severe" }, // required, lowest level first
//!         },
//!     };
//! };
//! ```
//!
//! Compile errors (each names the field):
//! - a field that is not `jev.Yes`, `jev.Choice(E)` or `jev.Score`
//! - a struct with no fields
//! - a `jev_meta` key that is not a field of the struct
//! - a key under a field other than `instructions` and `criteria`
//! - `instructions` or a criterion that is not a string
//! - a `jev.Yes` field with neither `instructions` nor a `yes`/`no` criterion
//! - a `jev.Yes` criterion other than `yes` and `no`
//! - a `jev.Choice` criterion that is not a tag of its enum
//! - a `jev.Score` field without `criteria`, or with fewer than 1 or more than 10 levels

const std = @import("std");
const types = @import("types.zig");

const allowed_types = "jev.Yes, jev.Choice(E) or jev.Score";

/// One question of a rubric, as known at compile time.
pub const Question = struct {
    name: []const u8,
    kind: types.Kind,
    instructions: ?[]const u8 = null,
    /// `jev.Yes`: what counts as yes.
    yes: ?[]const u8 = null,
    /// `jev.Yes`: what counts as no.
    no: ?[]const u8 = null,
    /// `jev.Choice`: option names, in enum order.
    options: []const []const u8 = &.{},
    /// `jev.Choice`: description per option, null for an option known by its name alone.
    option_descriptions: []const ?[]const u8 = &.{},
    /// `jev.Score`: level descriptions, lowest first.
    levels: []const []const u8 = &.{},
};

/// The kind of a rubric field type, or null if it is not one.
pub fn kindOf(comptime F: type) ?types.Kind {
    if (@typeInfo(F) != .@"struct") return null;
    if (!@hasDecl(F, "jev_kind")) return null;
    if (@TypeOf(F.jev_kind) != types.Kind) return null;
    return F.jev_kind;
}

/// The questions of rubric `T`, in field order.
pub fn questions(comptime T: type) []const Question {
    comptime {
        @setEvalBranchQuota(200_000);
        const tname = @typeName(T);
        const fields = switch (@typeInfo(T)) {
            .@"struct" => |s| s.fields,
            else => @compileError("jev: a rubric must be a struct, found " ++ tname),
        };
        if (fields.len == 0) @compileError("jev: rubric " ++ tname ++ " has no fields; add at least one " ++ allowed_types ++ " field");

        const has_meta = @hasDecl(T, "jev_meta");
        if (has_meta) {
            const Meta = @TypeOf(T.jev_meta);
            if (@typeInfo(Meta) != .@"struct") @compileError("jev: " ++ tname ++ ".jev_meta must be a struct literal such as .{ .field = .{ .instructions = \"...\" } }");
            for (@typeInfo(Meta).@"struct".fields) |mf| {
                if (!@hasField(T, mf.name)) @compileError("jev: " ++ tname ++ ".jev_meta has key '" ++ mf.name ++ "' but " ++ tname ++ " has no field of that name");
            }
        }

        var out: [fields.len]Question = undefined;
        for (fields, 0..) |f, i| {
            const kind = kindOf(f.type) orelse @compileError("jev: field '" ++ f.name ++ "' of " ++ tname ++ " has type " ++ @typeName(f.type) ++ "; allowed types are " ++ allowed_types);
            const where = tname ++ ".jev_meta." ++ f.name;
            var q: Question = .{ .name = f.name, .kind = kind };
            const has_entry = has_meta and @hasField(@TypeOf(T.jev_meta), f.name);
            if (has_entry) {
                const entry = @field(T.jev_meta, f.name);
                const Entry = @TypeOf(entry);
                if (@typeInfo(Entry) != .@"struct") @compileError("jev: " ++ where ++ " must be a struct literal with .instructions and/or .criteria");
                for (@typeInfo(Entry).@"struct".fields) |ef| {
                    if (!std.mem.eql(u8, ef.name, "instructions") and !std.mem.eql(u8, ef.name, "criteria")) {
                        @compileError("jev: " ++ where ++ " has key '" ++ ef.name ++ "'; allowed keys are 'instructions' and 'criteria'");
                    }
                }
                if (@hasField(Entry, "instructions")) q.instructions = string(entry.instructions, where ++ ".instructions");
                if (@hasField(Entry, "criteria")) {
                    const cwhere = where ++ ".criteria";
                    switch (kind) {
                        .yes => yesCriteria(&q, entry.criteria, cwhere),
                        .choice => {},
                        .score => q.levels = scoreLevels(entry.criteria, cwhere, f.name),
                    }
                }
            }
            switch (kind) {
                .yes => if (q.instructions == null and q.yes == null and q.no == null) {
                    @compileError("jev: field '" ++ f.name ++ "' of " ++ tname ++ " (jev.Yes) needs " ++ where ++ ".instructions, or a .criteria with .yes or .no");
                },
                .choice => {
                    const criteria = if (has_entry and @hasField(@TypeOf(@field(T.jev_meta, f.name)), "criteria")) @field(T.jev_meta, f.name).criteria else .{};
                    choiceOptions(&q, f.type.Option, criteria, where ++ ".criteria", f.name);
                },
                .score => if (q.levels.len == 0) {
                    @compileError("jev: field '" ++ f.name ++ "' of " ++ tname ++ " (jev.Score) needs " ++ where ++ ".criteria: a tuple of 1 to 10 level descriptions, lowest first, such as .{ \"Low\", \"High\" }");
                },
            }
            out[i] = q;
        }
        const final = out;
        return &final;
    }
}

fn isString(comptime V: type) bool {
    return switch (@typeInfo(V)) {
        .pointer => |p| switch (p.size) {
            .slice => p.child == u8,
            .one => switch (@typeInfo(p.child)) {
                .array => |a| a.child == u8,
                else => false,
            },
            else => false,
        },
        else => false,
    };
}

fn string(comptime v: anytype, comptime where: []const u8) []const u8 {
    if (!isString(@TypeOf(v))) @compileError("jev: " ++ where ++ " must be a string, found " ++ @typeName(@TypeOf(v)));
    return v;
}

fn yesCriteria(comptime q: *Question, comptime criteria: anytype, comptime where: []const u8) void {
    const C = @TypeOf(criteria);
    if (@typeInfo(C) != .@"struct") @compileError("jev: " ++ where ++ " of a jev.Yes field must be .{ .yes = \"...\", .no = \"...\" } (either may be left out)");
    for (@typeInfo(C).@"struct".fields) |cf| {
        if (std.mem.eql(u8, cf.name, "yes")) {
            q.yes = string(@field(criteria, cf.name), where ++ ".yes");
        } else if (std.mem.eql(u8, cf.name, "no")) {
            q.no = string(@field(criteria, cf.name), where ++ ".no");
        } else {
            @compileError("jev: " ++ where ++ " has key '" ++ cf.name ++ "'; a jev.Yes field allows 'yes' and 'no'");
        }
    }
}

fn choiceOptions(comptime q: *Question, comptime E: type, comptime criteria: anytype, comptime where: []const u8, comptime field: []const u8) void {
    const C = @TypeOf(criteria);
    if (@typeInfo(C) != .@"struct") @compileError("jev: " ++ where ++ " of a jev.Choice field must map option names to descriptions, such as .{ .billing = \"payments and refunds\" }");
    const tags = @typeInfo(E).@"enum".fields;
    for (@typeInfo(C).@"struct".fields) |cf| {
        if (!@hasField(E, cf.name)) @compileError("jev: " ++ where ++ " describes option '" ++ cf.name ++ "' but field '" ++ field ++ "' has no such option");
    }
    var names: [tags.len][]const u8 = undefined;
    var descriptions: [tags.len]?[]const u8 = undefined;
    for (tags, 0..) |tag, i| {
        names[i] = tag.name;
        descriptions[i] = if (@hasField(C, tag.name)) string(@field(criteria, tag.name), where ++ "." ++ tag.name) else null;
    }
    const final_names = names;
    const final_descriptions = descriptions;
    q.options = &final_names;
    q.option_descriptions = &final_descriptions;
}

fn scoreLevels(comptime criteria: anytype, comptime where: []const u8, comptime field: []const u8) []const []const u8 {
    const C = @TypeOf(criteria);
    const shape = "a tuple of 1 to 10 level descriptions, lowest first, such as .{ \"Low\", \"High\" }";
    const len = switch (@typeInfo(C)) {
        .@"struct" => |s| if (s.is_tuple) s.fields.len else @compileError("jev: " ++ where ++ " of jev.Score field '" ++ field ++ "' must be " ++ shape),
        .array => |a| a.len,
        else => @compileError("jev: " ++ where ++ " of jev.Score field '" ++ field ++ "' must be " ++ shape),
    };
    if (len == 0 or len > types.max_score_levels) {
        @compileError(std.fmt.comptimePrint("jev: {s} of jev.Score field '{s}' has {d} levels; it must be {s}", .{ where, field, len, shape }));
    }
    var levels: [len][]const u8 = undefined;
    for (0..len) |i| levels[i] = string(criteria[i], std.fmt.comptimePrint("{s}[{d}]", .{ where, i }));
    const final = levels;
    return &final;
}

/// The `questions` object of a request for rubric `T`, as minified JSON built at compile time.
pub fn questionsJson(comptime T: type) []const u8 {
    comptime {
        @setEvalBranchQuota(1_000_000);
        var s: []const u8 = "{";
        for (questions(T), 0..) |q, i| {
            if (i != 0) s = s ++ ",";
            s = s ++ quote(q.name) ++ ":{\"type\":";
            s = s ++ switch (q.kind) {
                .yes => "\"noul\"",
                .choice => "\"choice\"",
                .score => "\"score\"",
            };
            if (q.instructions) |text| s = s ++ ",\"instructions\":" ++ quote(text);
            switch (q.kind) {
                .yes => if (q.yes != null or q.no != null) {
                    s = s ++ ",\"criteria\":{";
                    if (q.yes) |text| s = s ++ "\"true\":" ++ quote(text);
                    if (q.yes != null and q.no != null) s = s ++ ",";
                    if (q.no) |text| s = s ++ "\"false\":" ++ quote(text);
                    s = s ++ "}";
                },
                .choice => {
                    s = s ++ ",\"criteria\":{";
                    for (q.options, q.option_descriptions, 0..) |name, description, j| {
                        if (j != 0) s = s ++ ",";
                        s = s ++ quote(name) ++ ":" ++ (if (description) |text| quote(text) else "null");
                    }
                    s = s ++ "}";
                },
                .score => {
                    s = s ++ ",\"criteria\":[";
                    for (q.levels, 0..) |level, j| {
                        if (j != 0) s = s ++ ",";
                        s = s ++ quote(level);
                    }
                    s = s ++ "]";
                },
            }
            s = s ++ "}";
        }
        s = s ++ "}";
        const final = s[0..s.len].*;
        return &final;
    }
}

/// `text` as a JSON string literal. Comptime only.
fn quote(comptime text: []const u8) []const u8 {
    comptime {
        var s: []const u8 = "\"";
        for (text) |c| {
            s = s ++ switch (c) {
                '"' => "\\\"",
                '\\' => "\\\\",
                '\n' => "\\n",
                '\r' => "\\r",
                '\t' => "\\t",
                0...8, 11, 12, 14...0x1f => std.fmt.comptimePrint("\\u{x:0>4}", .{c}),
                else => &[_]u8{c},
            };
        }
        return s ++ "\"";
    }
}

const Yes = types.Yes;
const Choice = types.Choice;
const Score = types.Score;

test "questions are described in field order" {
    const R = struct {
        a: Yes,
        b: Choice(enum { x, y }),
        c: Score,
        pub const jev_meta = .{
            .a = .{ .instructions = "A?" },
            .b = .{ .criteria = .{ .y = "why" } },
            .c = .{ .criteria = .{ "low", "high" } },
        };
    };
    const qs = comptime questions(R);
    try std.testing.expectEqual(3, qs.len);
    try std.testing.expectEqualStrings("a", qs[0].name);
    try std.testing.expectEqual(types.Kind.choice, qs[1].kind);
    try std.testing.expectEqual(null, qs[1].option_descriptions[0]);
    try std.testing.expectEqualStrings("why", qs[1].option_descriptions[1].?);
    try std.testing.expectEqual(2, qs[2].levels.len);
}

test "questionsJson: every shape" {
    const R = struct {
        bare: Yes,
        both: Yes,
        only_no: Yes,
        pick: Choice(enum { billing, other }),
        rate: Score,
        pub const jev_meta = .{
            .bare = .{ .instructions = "Is it \"urgent\"?\n" },
            .both = .{ .criteria = .{ .yes = "y", .no = "n" } },
            .only_no = .{ .instructions = "q", .criteria = .{ .no = "n" } },
            .pick = .{ .instructions = "Which", .criteria = .{ .billing = "Payments" } },
            .rate = .{ .instructions = "How", .criteria = .{ "Calm", "Angry" } },
        };
    };
    try std.testing.expectEqualStrings(
        \\{"bare":{"type":"noul","instructions":"Is it \"urgent\"?\n"},
    ++
        \\"both":{"type":"noul","criteria":{"true":"y","false":"n"}},
    ++
        \\"only_no":{"type":"noul","instructions":"q","criteria":{"false":"n"}},
    ++
        \\"pick":{"type":"choice","instructions":"Which","criteria":{"billing":"Payments","other":null}},
    ++
        \\"rate":{"type":"score","instructions":"How","criteria":["Calm","Angry"]}}
    , comptime questionsJson(R));
}

test "questionsJson is valid JSON with escapes and UTF-8" {
    const R = struct {
        q: Yes,
        pub const jev_meta = .{ .q = .{ .instructions = "tab\there \\ \x01 caf\u{e9}" } };
    };
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, comptime questionsJson(R), .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("tab\there \\ \x01 caf\u{e9}", parsed.value.object.get("q").?.object.get("instructions").?.string);
}

test "a choice with no jev_meta lists its options by name" {
    const R = struct { tone: Choice(enum { calm, angry }) };
    try std.testing.expectEqualStrings(
        \\{"tone":{"type":"choice","criteria":{"calm":null,"angry":null}}}
    , comptime questionsJson(R));
}

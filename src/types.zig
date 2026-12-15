//! Answer types. A rubric is a struct whose fields are `Yes`, `Choice(E)` or `Score`.

const std = @import("std");

/// The three question kinds a rubric field can be. On the wire: `noul`, `choice`, `score`.
pub const Kind = enum { yes, choice, score };

/// The API accepts at most this many levels in a score question.
pub const max_score_levels = 10;
/// The API accepts at most this many options in a choice question.
pub const max_choice_options = 255;

/// A yes/no answer (`noul` on the wire).
pub const Yes = struct {
    pub const jev_kind: Kind = .yes;

    /// Probability of yes, 0 to 1. Near 0.5 means the model is unsure.
    probability: f32,

    pub fn isYes(self: Yes, threshold: f32) bool {
        return self.probability >= threshold;
    }
};

/// One option out of the tags of enum `E`. Tag names are sent as the option names.
pub fn Choice(comptime E: type) type {
    const info = switch (@typeInfo(E)) {
        .@"enum" => |e| e,
        else => @compileError("jev.Choice expects an enum type, found " ++ @typeName(E)),
    };
    if (!info.is_exhaustive) {
        @compileError("jev.Choice expects an exhaustive enum, found " ++ @typeName(E));
    }
    if (info.fields.len == 0 or info.fields.len > max_choice_options) {
        @compileError(std.fmt.comptimePrint(
            "jev.Choice expects an enum with 1 to {d} tags, {s} has {d}",
            .{ max_choice_options, @typeName(E), info.fields.len },
        ));
    }
    return struct {
        pub const jev_kind: Kind = .choice;
        pub const Option = E;

        /// The most probable option.
        value: E,
        /// Certainty of `value`, 0 to 1. Derived from the distribution; not its maximum.
        confidence: f32,
        /// Probability of every option; sums to about 1.
        probabilities: std.enums.EnumArray(E, f32),
    };
}

/// A rating against ordered levels. The levels are given in `jev_meta` as `criteria`.
pub const Score = struct {
    pub const jev_kind: Kind = .score;

    /// Probability-weighted average level, from 0 to `level_count - 1`. May fall between levels.
    value: f32,
    /// Certainty of `value`, 0 to 1.
    confidence: f32,
    /// Number of levels the question had.
    level_count: u8,
    /// Use `probabilities()`; entries past `level_count` are zero.
    level_probabilities: [max_score_levels]f32,

    /// Probability of each level, lowest level first.
    pub fn probabilities(self: *const Score) []const f32 {
        return self.level_probabilities[0..self.level_count];
    }

    /// The single most probable level, as opposed to the weighted `value`.
    pub fn mostLikelyLevel(self: *const Score) u8 {
        var best: u8 = 0;
        for (self.probabilities(), 0..) |p, i| {
            if (p > self.level_probabilities[best]) best = @intCast(i);
        }
        return best;
    }
};

/// Token counts reported by the API. Output tokens are currently free of charge.
pub const Usage = struct {
    input_tokens: ?u64 = null,
    output_tokens: ?u64 = null,
};

/// The content every question in a request refers to.
pub const State = union(enum) {
    /// Plain text, sent as a JSON string.
    text: []const u8,
    /// An already encoded JSON object, array or string, sent as is. See `jev.stateJson`.
    json: []const u8,
    /// A parsed JSON string, object or array.
    value: std.json.Value,
};

const jev = @import("jev");

const R = struct {
    severity: jev.Score,
    pub const jev_meta = .{ .severity = .{ .instructions = "How bad" } };
};

comptime {
    _ = jev.rubric.questions(R);
}

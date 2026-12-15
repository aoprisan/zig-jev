const jev = @import("jev");

const R = struct {
    severity: jev.Score,
    pub const jev_meta = .{ .severity = .{ .criteria = .{ "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10" } } };
};

comptime {
    _ = jev.rubric.questions(R);
}

const jev = @import("jev");

const R = struct {
    urgent: jev.Yes,
    pub const jev_meta = .{ .urgent = .{ .description = "x" } };
};

comptime {
    _ = jev.rubric.questions(R);
}

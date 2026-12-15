const jev = @import("jev");

const R = struct {
    urgent: jev.Yes,
    pub const jev_meta = .{ .urgent = .{ .instructions = "x", .criteria = .{ .maybe = "y" } } };
};

comptime {
    _ = jev.rubric.questions(R);
}

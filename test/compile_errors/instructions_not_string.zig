const jev = @import("jev");

const R = struct {
    urgent: jev.Yes,
    pub const jev_meta = .{ .urgent = .{ .instructions = 42 } };
};

comptime {
    _ = jev.rubric.questions(R);
}

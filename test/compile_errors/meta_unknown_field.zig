const jev = @import("jev");

const R = struct {
    urgent: jev.Yes,
    pub const jev_meta = .{ .urgent = .{ .instructions = "x" }, .urgnt = .{ .instructions = "y" } };
};

comptime {
    _ = jev.rubric.questions(R);
}

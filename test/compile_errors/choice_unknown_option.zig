const jev = @import("jev");

const R = struct {
    category: jev.Choice(enum { billing, other }),
    pub const jev_meta = .{ .category = .{ .criteria = .{ .biling = "payments" } } };
};

comptime {
    _ = jev.rubric.questions(R);
}

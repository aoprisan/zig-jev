const jev = @import("jev");

const R = struct {
    category: jev.Choice(u8),
};

comptime {
    _ = jev.rubric.questions(R);
}

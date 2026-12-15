const jev = @import("jev");

const R = struct {
    count: u32,
};

comptime {
    _ = jev.rubric.questions(R);
}

const jev = @import("jev");

const R = struct {
    urgent: jev.Yes,
};

comptime {
    _ = jev.rubric.questions(R);
}

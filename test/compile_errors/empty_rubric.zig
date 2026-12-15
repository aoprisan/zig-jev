const jev = @import("jev");

const R = struct {};

comptime {
    _ = jev.rubric.questions(R);
}

// Approve or hold a JSON event. Run with `just example gate`; needs TYPESAFE_API_KEY.
const std = @import("std");
const jev = @import("jev");

const Gate = struct {
    suspicious: jev.Yes,

    pub const jev_meta = .{
        .suspicious = .{
            .instructions = "Does this login event look like account takeover?",
            .criteria = .{
                .yes = "New device or country together with a password reset or many failed attempts",
                .no = "A known device, or a single ordinary failed attempt",
            },
        },
    };
};

/// Hold the event when the model is at least this sure.
const threshold = 0.7;

pub fn main(init: std.process.Init) !void {
    var client = try jev.Client.init(init.gpa, init.io, .{ .environ = init.environ_map });
    defer client.deinit();

    // Any Zig value can be the state; it is sent as JSON.
    const event = try jev.stateJson(init.gpa, .{
        .user = "u_1842",
        .action = "login",
        .country = "BR",
        .usual_country = "RO",
        .new_device = true,
        .failed_attempts_last_hour = 14,
        .password_reset_minutes_ago = 3,
    });
    defer init.gpa.free(event);

    const decision = client.ask(Gate, .{ .state = .{ .json = event } }) catch |err| {
        const e = &client.last_error;
        std.debug.print("no decision: {t} after {d} attempt(s), status={?d} {s}\n", .{ err, e.attempts, e.status, e.message() });
        std.debug.print("hold (failing closed)\n", .{});
        return;
    };

    const hold = decision.suspicious.isYes(threshold);
    std.debug.print("suspicious={d:.2} -> {s}\n", .{ decision.suspicious.probability, if (hold) "hold" else "approve" });
}

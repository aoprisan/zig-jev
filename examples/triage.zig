// Target shape of the triage example. Not compiled yet: APIs follow docs/DESIGN.md
// and must be adjusted to the real Zig 0.16 std and the real Jev wire format.
const std = @import("std");
const jev = @import("jev");

const Triage = struct {
    urgent: jev.Yes,
    category: jev.Choice(enum { billing, technical, other }),
    severity: jev.Score,

    pub const jev_meta = .{
        .urgent = .{ .description = "The customer needs action within 24 hours" },
        .category = .{ .criteria = .{
            .billing = "payments, refunds, invoices, duplicate charges",
            .technical = "bugs, errors, outages, login problems",
            .other = "anything else",
        } },
        .severity = .{ .description = "How much harm the issue causes the customer" },
    };
};

pub fn main(init: std.process.Init) !void {
    var client = try jev.Client.init(init.gpa, .{});
    defer client.deinit();

    const d = try client.ask(Triage, init.io, .{
        .state = .{ .text = "I was charged twice for one order. Please fix this today." },
    });

    std.debug.print("urgent={d:.2} category={s} severity={d:.2}\n", .{
        d.urgent.probability,
        @tagName(d.category.value),
        d.severity.value,
    });
}

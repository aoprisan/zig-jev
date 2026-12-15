// Target shape of the triage example. The rubric matches the library as of M1; the
// client (`jev.Client`) arrives in M2, so this does not compile yet.
const std = @import("std");
const jev = @import("jev");

const Triage = struct {
    urgent: jev.Yes,
    category: jev.Choice(enum { billing, technical, other }),
    severity: jev.Score,

    pub const jev_meta = .{
        .urgent = .{ .instructions = "The customer needs action within 24 hours" },
        .category = .{
            .instructions = "What is the ticket about?",
            .criteria = .{
                .billing = "payments, refunds, invoices, duplicate charges",
                .technical = "bugs, errors, outages, login problems",
                .other = "anything else",
            },
        },
        .severity = .{
            .instructions = "How much harm the issue causes the customer",
            .criteria = .{ "No real harm", "An inconvenience", "Money or access lost" },
        },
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

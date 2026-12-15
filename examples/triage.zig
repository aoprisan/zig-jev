// Support ticket triage. Run with `just example triage`; needs TYPESAFE_API_KEY.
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
    var client = try jev.Client.init(init.gpa, init.io, .{ .environ = init.environ_map });
    defer client.deinit();

    const r = client.askResponse(Triage, .{
        .state = .{ .text = "I was charged twice for one order. Please fix this today." },
    }) catch |err| {
        const e = &client.last_error;
        std.debug.print("{t}: status={?d} message={s} request_id={s} transport={?t}\n", .{ err, e.status, e.message(), e.requestId(), e.transport });
        return err;
    };
    const d = r.answers;

    std.debug.print("urgent={d:.2} category={t} ({d:.2}) severity={d:.2} of {d}\n", .{
        d.urgent.probability,
        d.category.value,
        d.category.confidence,
        d.severity.value,
        d.severity.level_count - 1,
    });
    std.debug.print("model={s} input_tokens={?d} request_id={s}\n", .{
        r.model(),
        r.usage.input_tokens,
        client.last_error.requestId(),
    });
}

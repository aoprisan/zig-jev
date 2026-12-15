// Sanity-check a battery dispatch plan before it is sent to the market.
// Run with `just example battery`; needs TYPESAFE_API_KEY.
const std = @import("std");
const jev = @import("jev");

const Review = struct {
    plausibility: jev.Score,
    main_issue: jev.Choice(enum { none, exceeds_power_limit, exceeds_energy_capacity, trades_against_prices }),
    needs_human: jev.Yes,

    pub const jev_meta = .{
        .plausibility = .{
            .instructions = "How physically and economically plausible is this dispatch plan for the battery described?",
            .criteria = .{
                "Impossible: breaks a physical limit of the battery",
                "Possible but loses money against the given prices",
                "Possible and roughly break-even",
                "Sound: charges when cheap, discharges when expensive, within limits",
            },
        },
        .main_issue = .{
            .instructions = "What is the most serious problem with the plan?",
            .criteria = .{
                .none = "No problem found",
                .exceeds_power_limit = "An interval charges or discharges faster than the rated power",
                .exceeds_energy_capacity = "The state of charge would go below zero or above capacity",
                .trades_against_prices = "It charges at high prices or discharges at low prices",
            },
        },
        .needs_human = .{ .instructions = "Should a trader look at this plan before it is submitted?" },
    };
};

const Interval = struct { hour: u8, price_eur_mwh: f32, power_mw: f32 }; // + charge, - discharge

pub fn main(init: std.process.Init) !void {
    var client = try jev.Client.init(init.gpa, init.io, .{ .environ = init.environ_map });
    defer client.deinit();

    const plan = try jev.stateJson(init.gpa, .{
        .battery = .{ .rated_power_mw = 10, .capacity_mwh = 20, .start_soc_mwh = 4 },
        .intervals = [_]Interval{
            .{ .hour = 2, .price_eur_mwh = 31, .power_mw = 8 },
            .{ .hour = 3, .price_eur_mwh = 28, .power_mw = 8 },
            .{ .hour = 13, .price_eur_mwh = 12, .power_mw = -10 },
            .{ .hour = 19, .price_eur_mwh = 164, .power_mw = -14 },
        },
    });
    defer init.gpa.free(plan);

    const r = client.askResponse(Review, .{ .state = .{ .json = plan } }) catch |err| {
        const e = &client.last_error;
        std.debug.print("{t}: status={?d} {s} (request {s})\n", .{ err, e.status, e.message(), e.requestId() });
        return err;
    };
    const review = r.answers;

    std.debug.print("plausibility {d:.2} of {d} (most likely level {d})\n", .{
        review.plausibility.value,
        review.plausibility.level_count - 1,
        review.plausibility.mostLikelyLevel(),
    });
    std.debug.print("main issue   {t} ({d:.2})\n", .{ review.main_issue.value, review.main_issue.confidence });
    std.debug.print("needs human  {d:.2}\n", .{review.needs_human.probability});
    std.debug.print("{s}, {?d} input tokens\n", .{ r.model(), r.usage.input_tokens });
}

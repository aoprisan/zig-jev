//! When and how long to wait before sending a request again. Pure arithmetic: the caller owns
//! the clock and the random number, so this is the same under a simulated `Io`.
//! Defaults follow TypeSafe's SDKs (`docs/wire.md` section 10).

const std = @import("std");
const Duration = std.Io.Duration;

pub const Policy = struct {
    /// Retries after the first attempt. 0 turns retrying off.
    max_retries: u8 = 2,
    /// Wait before the first retry; doubled for each later one, up to `max_delay`.
    initial_delay: Duration = .fromMilliseconds(500),
    max_delay: Duration = .fromSeconds(5),
    /// Share of each backoff wait that is randomly taken off, 0 to 1.
    jitter: f32 = 0.25,
    /// Use the server's `retry-after-ms` / `Retry-After` in place of the backoff wait.
    respect_retry_after: bool = true,
    /// Limit on one call, attempts and waits together. The call gives up instead of starting a
    /// wait that would reach it. null: no limit.
    budget: ?Duration = .fromSeconds(30),

    /// Never retry.
    pub const none: Policy = .{ .max_retries = 0 };

    /// The wait before retry number `retry` (1 is the first). `retry_after_ms` is the server's
    /// hint, if it sent one. `random` is uniform in [0, 1).
    pub fn delay(policy: Policy, retry: u8, retry_after_ms: ?u64, random: f32) Duration {
        if (policy.respect_retry_after) {
            if (retry_after_ms) |ms| return .fromMilliseconds(@intCast(@min(ms, max_hint_ms)));
        }
        const initial: u64 = @intCast(@max(0, policy.initial_delay.toMilliseconds()));
        const max: u64 = @intCast(@max(0, policy.max_delay.toMilliseconds()));
        const doublings: u6 = @intCast(@min(retry -| 1, 32));
        const backoff = @min(max, std.math.mul(u64, initial, @as(u64, 1) << doublings) catch max);
        const keep = 1.0 - std.math.clamp(random, 0, 1) * std.math.clamp(policy.jitter, 0, 1);
        return .fromMilliseconds(@intFromFloat(@as(f64, @floatFromInt(backoff)) * keep));
    }

    /// Whether a wait of `wait`, starting `elapsed` into the call, stays inside the budget.
    pub fn allows(policy: Policy, elapsed: Duration, wait: Duration) bool {
        const budget = policy.budget orelse return true;
        return elapsed.nanoseconds + wait.nanoseconds < budget.nanoseconds;
    }
};

/// A server hint longer than a day is treated as a day; the budget decides whether to wait.
const max_hint_ms = 24 * 60 * 60 * 1000;

/// 408, 429 and every 5xx (529 is TypeSafe's "overloaded").
pub fn retryableStatus(status: u16) bool {
    return status == 408 or status == 429 or (status >= 500 and status <= 599);
}

// ---- tests -------------------------------------------------------------------------------------

const testing = std.testing;

test "backoff doubles from 0.5 s and stops at 5 s" {
    const p: Policy = .{};
    const expected = [_]i64{ 500, 1000, 2000, 4000, 5000, 5000 };
    for (expected, 1..) |ms, retry| {
        try testing.expectEqual(ms, p.delay(@intCast(retry), null, 0).toMilliseconds());
    }
    try testing.expectEqual(5000, p.delay(255, null, 0).toMilliseconds());
}

test "jitter takes off up to a quarter" {
    const p: Policy = .{};
    try testing.expectEqual(1000, p.delay(2, null, 0).toMilliseconds());
    try testing.expectEqual(875, p.delay(2, null, 0.5).toMilliseconds());
    try testing.expect(p.delay(2, null, 0.999).toMilliseconds() >= 750);
    const flat: Policy = .{ .jitter = 0 };
    try testing.expectEqual(1000, flat.delay(2, null, 0.9).toMilliseconds());
}

test "the server's hint replaces the backoff" {
    const p: Policy = .{};
    try testing.expectEqual(1200, p.delay(1, 1200, 0.9).toMilliseconds());
    try testing.expectEqual(0, p.delay(3, 0, 0.9).toMilliseconds());
    const deaf: Policy = .{ .respect_retry_after = false };
    try testing.expectEqual(500, deaf.delay(1, 1200, 0).toMilliseconds());
    try testing.expectEqual(max_hint_ms, p.delay(1, std.math.maxInt(u64), 0).toMilliseconds());
}

test "the budget refuses a wait that would reach it" {
    const p: Policy = .{};
    try testing.expect(p.allows(.fromSeconds(10), .fromSeconds(5)));
    try testing.expect(!p.allows(.fromSeconds(25), .fromSeconds(5)));
    try testing.expect(!p.allows(.fromSeconds(31), .zero));
    const unlimited: Policy = .{ .budget = null };
    try testing.expect(unlimited.allows(.fromSeconds(1000), .fromSeconds(1000)));
}

test "which statuses are retried" {
    for ([_]u16{ 408, 429, 500, 502, 503, 504, 529, 599 }) |s| try testing.expect(retryableStatus(s));
    for ([_]u16{ 200, 400, 401, 403, 404, 413, 415, 422, 600 }) |s| try testing.expect(!retryableStatus(s));
}

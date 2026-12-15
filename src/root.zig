//! jev.zig: a Zig 0.16 client for Jev, TypeSafe AI's System One decision model.
//!
//! Questions are written as a struct (a rubric) whose fields are `Yes`, `Choice(E)` or `Score`.
//! The request is built from the struct at compile time and the answers are parsed back into it.
//! See `rubric` for the `jev_meta` declaration and docs/wire.md for the wire format.
//!
//! Status: retries with backoff and a per-attempt timeout, all waiting through `std.Io`.

const std = @import("std");

pub const rubric = @import("rubric.zig");
pub const wire = @import("wire.zig");
pub const Client = @import("Client.zig");
const errors = @import("errors.zig");
const retry = @import("retry.zig");
const types = @import("types.zig");

pub const Yes = types.Yes;
pub const Choice = types.Choice;
pub const Score = types.Score;
pub const State = types.State;
pub const Usage = types.Usage;
pub const max_score_levels = types.max_score_levels;
pub const max_choice_options = types.max_choice_options;

pub const ErrorInfo = errors.ErrorInfo;
pub const RetryPolicy = retry.Policy;
pub const Response = wire.Response;
pub const Diagnostics = wire.Diagnostics;
pub const encodeRequest = wire.encodeRequest;
pub const encodeRawRequest = wire.encodeRawRequest;
pub const decodeResponse = wire.decodeResponse;
pub const stateJson = wire.stateJson;

test {
    std.testing.refAllDecls(@This());
    _ = rubric;
    _ = wire;
    _ = types;
    _ = errors;
    _ = retry;
    _ = @import("mock_test.zig");
    _ = Client;
}

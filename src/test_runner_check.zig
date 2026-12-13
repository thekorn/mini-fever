// Fixture for the test runner check in build.zig, not part of the game tests.
// The pinned Zig runner fails a run when a test logs at error level, even if every test
// returns success. The full run and the fail-first run must both fail, and the warning
// test alone, selected with TEST_FILTER, must pass.

const std = @import("std");

test "logs an error but returns success" {
    std.log.err("runner check: error-level log", .{});
}

test "logs a warning and returns success" {
    std.log.warn("runner check: warning-level log", .{});
}

// Fixture for the test runner check in build.zig, not part of the game tests.
// The pinned Zig runner fails a run when a test logs at error level, even if every test
// returns success. build.zig runs this file through src/test_runner.zig twice: the whole
// file must fail, and the warning test alone, selected with TEST_FILTER, must pass.

const std = @import("std");

test "logs an error but returns success" {
    std.log.err("runner check: error-level log", .{});
}

test "logs a warning and returns success" {
    std.log.warn("runner check: warning-level log", .{});
}

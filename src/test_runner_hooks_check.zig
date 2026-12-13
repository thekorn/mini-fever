// build.zig runs this fixture three times. Only a leak in the selected hook should fail the
// run. The ordinary test must pass in all three cases.

const std = @import("std");

test "tests:beforeAll" {
    try allocateInHook("setup");
}

test "tests:afterAll" {
    try allocateInHook("teardown");
}

test "passes between the hooks" {}

fn allocateInHook(phase: []const u8) !void {
    const leak_phase = std.testing.environ.getPosix("LEAK_PHASE") orelse "none";
    const value = try std.testing.allocator.create(u64);
    if (!std.mem.eql(u8, leak_phase, phase)) std.testing.allocator.destroy(value);
}

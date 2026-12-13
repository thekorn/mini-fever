const std = @import("std");
const sim = @import("sim.zig");
const scripted = @import("scripted_test.zig");
const FixedStep = @import("FixedStep.zig");

test "ten minutes of service match the scripted game at different frame rates" {
    // The same route used to deliver 204 riders at 30 Hz and 209 at 120 Hz. Compare
    // against the scripted player's 60 Hz updates, including rates that split a step.
    var expected: sim.World = undefined;
    expected.init(42);
    try std.testing.expect(scripted.open(&expected));
    for (0..600 * 60) |_| expected.update(scripted.dt);

    for ([_]u32{ 30, 45, 120, 144 }) |rate_hz| {
        errdefer std.debug.print("frame rate {d} Hz\n", .{rate_hz});
        var actual: sim.World = undefined;
        actual.init(42);
        try std.testing.expect(scripted.open(&actual));
        var clock: FixedStep = .{};
        const frame_s = 1.0 / @as(f64, @floatFromInt(rate_hz));
        for (0..600 * rate_hz) |_| clock.advance(&actual, frame_s);
        try std.testing.expectEqual(expected.elapsed, actual.elapsed);
        try std.testing.expectEqual(expected.delivered, actual.delivered);
        try std.testing.expectEqual(expected.missed, actual.missed);
        try std.testing.expectEqual(expected.balance, actual.balance);
        try std.testing.expectEqual(expected.trainSlice()[0].dist, actual.trainSlice()[0].dist);
    }
}

test "a stall advances at most six steps and keeps the previous fraction" {
    // The 8 ms before the stall and the 9 ms after it together complete a seventh step.
    for ([_]f64{ 0.1, 5, 3600 }) |stall_s| {
        var world: sim.World = undefined;
        world.init(42);
        var clock: FixedStep = .{};
        clock.advance(&world, 0.008);
        try std.testing.expectEqual(0, world.elapsed);
        clock.advance(&world, stall_s);
        try std.testing.expectApproxEqAbs(6.0 / 60.0, world.elapsed, 1e-6);
        clock.advance(&world, 0.009);
        try std.testing.expectApproxEqAbs(7.0 / 60.0, world.elapsed, 1e-6);
    }
}

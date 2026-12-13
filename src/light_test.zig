const std = @import("std");
const light = @import("light.zig");
const Light = light.Light;

test "the first arrival lights a town and a crate counts as four arrivals" {
    var town: Light = .{};
    try std.testing.expect(town.glow() == null);
    town.arrive();
    try std.testing.expectEqual(1, town.points);
    try std.testing.expect(town.glow().?.alpha > 0);
    town.receiveCrate();
    try std.testing.expectEqual(5, town.points);
}

test "the glow widens exactly when arrivals cross a level threshold" {
    for ([_]u32{ 30, 90, 200, 400 }, 1..) |threshold, before| {
        var town: Light = .{ .points = threshold - 1 };
        try std.testing.expectEqual(before, town.level());
        const width = town.glow().?.width;
        town.arrive();
        try std.testing.expectEqual(before + 1, town.level());
        try std.testing.expect(town.glow().?.width > width);
        town.receiveCrate();
        try std.testing.expectEqual(before + 1, town.level());
    }
}

test "only lit towns count toward total levels" {
    const Stop = struct { shape: @import("sim.zig").Shape, light: Light = .{} };
    var stops = [_]Stop{
        .{ .shape = .circle },
        .{ .shape = .square },
        .{ .shape = .triangle },
        .{ .shape = .mine, .light = .{ .points = 1 } },
        .{ .shape = .factory, .light = .{ .points = 1 } },
    };
    try std.testing.expectEqual(0, light.totalLevels(&stops));
    stops[0].light.arrive();
    try std.testing.expectEqual(1, light.totalLevels(&stops));
    stops[1].light.points = 90;
    try std.testing.expectEqual(4, light.totalLevels(&stops));
}

test "level demand rises by about six riders per minute up to the old limit" {
    const town_points = [_]u32{ 0, 30, 90, 200, 400 };
    const riders_per_minute = [_]f32{ 18.46, 24.62, 30.77, 36.92, 41.03 };
    for (town_points, riders_per_minute) |points, rate| {
        const town: Light = .{ .points = points };
        const mean = (town.spawnDelay(0) + town.spawnDelay(1)) / 2;
        try std.testing.expectApproxEqAbs(rate, 60 / mean, 0.01);
    }
    const dark: Light = .{};
    try std.testing.expectEqual(2, dark.spawnDelay(0));
    try std.testing.expectEqual(4.5, dark.spawnDelay(1));
}

test "turning a rider away can lower demand and extinguish the last point" {
    var town: Light = .{ .points = 30 };
    const delay = town.spawnDelay(0.5);
    town.turnAway();
    try std.testing.expectEqual(29, town.points);
    try std.testing.expect(town.spawnDelay(0.5) > delay);
    for (0..30) |_| town.turnAway();
    try std.testing.expectEqual(0, town.points);
    try std.testing.expect(town.glow() == null);
}

test "a disconnected town dims every five seconds until dark" {
    var town: Light = .{ .points = 30 };
    for (0..299) |_| town.updateConnection(false, 1.0 / 60.0);
    try std.testing.expectEqual(30, town.points);
    town.updateConnection(false, 1.0 / 60.0);
    try std.testing.expectEqual(1, town.level());
    town.updateConnection(false, 14);
    try std.testing.expectEqual(27, town.points);
    town.updateConnection(false, 1);
    try std.testing.expectEqual(26, town.points);
    town.updateConnection(false, 150);
    try std.testing.expectEqual(0, town.points);
}

test "reconnecting stops dimming and clears partial time" {
    var town: Light = .{ .points = 1 };
    town.updateConnection(false, 4);
    town.updateConnection(true, 60);
    town.updateConnection(false, 4);
    try std.testing.expectEqual(1, town.points);
    town.updateConnection(false, 1);
    try std.testing.expect(town.glow() == null);
}

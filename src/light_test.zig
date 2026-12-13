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

test "total levels include dark towns and exclude both industries" {
    const Stop = struct { shape: @import("sim.zig").Shape, light: Light = .{} };
    const stops = [_]Stop{
        .{ .shape = .circle },
        .{ .shape = .square, .light = .{ .points = 90 } },
        .{ .shape = .mine },
        .{ .shape = .factory },
        .{ .shape = .triangle, .light = .{ .points = 400 } },
    };
    try std.testing.expectEqual(9, light.totalLevels(&stops));
}

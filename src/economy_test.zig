const std = @import("std");
const economy = @import("economy.zig");
const Economy = economy.Economy;
const capacity = economy.capacity;
const mine_seconds = economy.mine_seconds;

test "production waits for both inputs and resumes when a crate ships" {
    var e: Economy = .{};
    try std.testing.expect(!e.dispatch(.ore, 0));
    e.receive(.miner);
    try std.testing.expect(!e.dispatch(.miner, capacity - 1));
    e.update(2.75);
    try std.testing.expect(!e.dispatch(.ore, 0));
    e.update(0.25);
    try std.testing.expect(e.dispatch(.ore, 0));
    e.receive(.ore);
    e.update(30);
    try std.testing.expect(!e.dispatch(.goods, 0));
    e.receive(.maker);
    e.update(4.75);
    try std.testing.expect(!e.dispatch(.goods, 0));
    e.update(0.25);
    try std.testing.expectEqual(Economy{ .mined = 1, .made = 1, .goods = 1 }, e);
    for (1..capacity) |_| {
        e.receive(.maker);
        e.receive(.ore);
    }
    e.receive(.maker);
    e.receive(.ore);
    e.update(30);
    try std.testing.expectEqual(Economy{
        .mined = 1,
        .made = capacity,
        .goods = capacity,
        .workers = 1,
        .factory_ore = 1,
    }, e);
    try std.testing.expect(e.dispatch(.goods, 0));
    e.update(4);
    try std.testing.expectEqual(capacity - 1, e.goods);
    e.update(1);
    try std.testing.expectEqual(Economy{ .mined = 1, .made = capacity + 1, .goods = capacity }, e);
}

test "dispatch counts deliveries in transit and refusals leave stock alone" {
    var e: Economy = .{ .miners = 1, .ore = 1, .workers = 1, .factory_ore = 1 };
    try std.testing.expect(e.dispatch(.miner, 1));
    try std.testing.expect(!e.dispatch(.miner, 2));
    try std.testing.expect(e.dispatch(.maker, 2));
    try std.testing.expect(!e.dispatch(.maker, 3));
    try std.testing.expect(!e.dispatch(.ore, 3));
    try std.testing.expectEqual(1, e.ore);
    try std.testing.expect(e.dispatch(.ore, 2));
    try std.testing.expectEqual(0, e.ore);
}

test "queued miners inherit spare time, an idle mine starts its next shift fresh" {
    var e: Economy = .{};
    for (0..3) |_| e.receive(.miner);
    e.update(7.5);
    try std.testing.expectEqual(Economy{
        .miners = 1,
        .mining_time = 1.5,
        .ore = 2,
        .mined = 2,
    }, e);
    e.update(1.5);
    try std.testing.expectEqual(Economy{ .ore = 3, .mined = 3 }, e);
    e.update(2);
    e.receive(.miner);
    e.update(mine_seconds - 0.5);
    try std.testing.expectEqual(3, e.ore);
    e.update(0.5);
    try std.testing.expectEqual(4, e.ore);
}

const std = @import("std");
const Economy = @import("Economy.zig");
const Policy = @import("freight.zig").Policy;
const expect = std.testing.expect;

test "only a shift with a destination can hold a train" {
    var e: Economy = .{ .miners = 1, .factory_ore = Economy.capacity - 1 };
    try expect(Policy.wait.shouldWait(&e, .ore, 0));
    try expect(!Policy.wait.shouldWait(&e, .ore, 1));
    try expect(!Policy.wait.shouldWait(&e, .goods, 0));
    e.receive(.maker);
    try expect(Policy.wait.shouldWait(&e, .goods, 0));
    try expect(!Policy.ready_only.shouldWait(&e, .ore, 0));
    try expect(!Policy.ready_only.shouldWait(&e, .goods, 0));
    e.ore = 1;
    e.goods = 1;
    try expect(!Policy.wait.shouldWait(&e, .ore, 0));
    try expect(!Policy.wait.shouldWait(&e, .goods, 0));
}

test "toggling one service releases its hold without changing another service" {
    const e: Economy = .{ .miners = 1 };
    var policies = [_]Policy{ .wait, .wait };
    policies[1].toggle();
    try std.testing.expectEqualStrings("READY ONLY", policies[1].label());
    try expect(!policies[1].shouldWait(&e, .ore, 0));
    try expect(policies[0].shouldWait(&e, .ore, 0));
    policies[1].toggle();
    try std.testing.expectEqualStrings("WAIT FOR FREIGHT", policies[1].label());
    try expect(policies[1].shouldWait(&e, .ore, 0));
}

test "neither setting holds for workers or idle production" {
    const e: Economy = .{ .workers = 1 };
    for (std.enums.values(Policy)) |policy| {
        for (std.enums.values(Economy.Load)) |load| {
            try expect(!policy.shouldWait(&e, load, 0));
        }
    }
}

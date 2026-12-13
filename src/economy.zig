//! One shift at the mine yields one ore. At the factory a shift and an ore yield one goods crate.
const std = @import("std");

pub const Load = enum { miner, maker, ore, goods };
pub const Wagon = std.EnumSet(Load);
pub const capacity = 4;

pub const Economy = struct {
    ore: u8 = 0,
    workers: u8 = 0,
    factory_ore: u8 = 0,
    goods: u8 = 0,
    mined: u32 = 0,
    made: u32 = 0,

    /// Reserve space for deliveries already on the way, even on a different train.
    pub fn dispatch(e: *Economy, load: Load, in_transit: usize) bool {
        switch (load) {
            .miner => if (e.ore + in_transit >= capacity) return false,
            .maker => if (e.workers + in_transit >= capacity) return false,
            .ore => {
                if (e.ore == 0 or e.factory_ore + in_transit >= capacity) return false;
                e.ore -= 1;
            },
            .goods => {
                if (e.goods == 0) return false;
                e.goods -= 1;
                e.produce();
            },
        }
        return true;
    }

    pub fn receive(e: *Economy, load: Load) void {
        switch (load) {
            .miner => {
                e.ore += 1;
                e.mined += 1;
            },
            .maker => e.workers += 1,
            .ore => e.factory_ore += 1,
            .goods => unreachable, // Credited directly to the receiving city.
        }
        e.produce();
    }

    fn produce(e: *Economy) void {
        if (e.workers == 0 or e.factory_ore == 0 or e.goods == capacity) return;
        e.workers -= 1;
        e.factory_ore -= 1;
        e.goods += 1;
        e.made += 1;
    }
};

test "production waits for both inputs and resumes when a crate ships" {
    var e: Economy = .{};
    try std.testing.expect(!e.dispatch(.ore, 0));
    e.receive(.miner);
    try std.testing.expect(!e.dispatch(.miner, capacity - 1));
    try std.testing.expect(e.dispatch(.ore, 0));
    e.receive(.ore);
    try std.testing.expect(!e.dispatch(.goods, 0));
    e.receive(.maker);
    try std.testing.expectEqual(Economy{ .mined = 1, .made = 1, .goods = 1 }, e);
    for (1..capacity) |_| {
        e.receive(.maker);
        e.receive(.ore);
    }
    e.receive(.maker);
    e.receive(.ore);
    try std.testing.expectEqual(Economy{ .mined = 1, .made = capacity, .goods = capacity, .workers = 1, .factory_ore = 1 }, e);
    try std.testing.expect(e.dispatch(.goods, 0));
    try std.testing.expectEqual(Economy{ .mined = 1, .made = capacity + 1, .goods = capacity }, e);
}

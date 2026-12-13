//! One shift at the mine yields one ore. At the factory a shift and an ore yield one goods crate.
const std = @import("std");
const assert = std.debug.assert;

pub const Load = enum { miner, maker, ore, goods };
pub const Wagon = std.EnumSet(Load);
pub const capacity = 4;
pub const mine_seconds = 3.0;
pub const factory_seconds = 5.0;

comptime {
    // Boards count in u8, so the sum of two full boards must still fit.
    assert(capacity >= 1);
    assert(capacity * 2 <= std.math.maxInt(u8));
    assert(mine_seconds > 0);
    assert(factory_seconds > 0);
}

pub const Economy = struct {
    miners: u8 = 0,
    mining_time: f32 = 0,
    factory_time: f32 = 0,
    ore: u8 = 0,
    workers: u8 = 0,
    factory_ore: u8 = 0,
    goods: u8 = 0,
    mined: u32 = 0,
    made: u32 = 0,

    /// Reserve space for deliveries already on the way, even on a different train.
    pub fn dispatch(e: *Economy, load: Load, in_transit: usize) bool {
        e.assertStock();
        defer e.assertStock();
        switch (load) {
            .miner => if (e.ore + e.miners + in_transit >= capacity) return false,
            .maker => if (e.workers + in_transit >= capacity) return false,
            .ore => {
                if (e.ore == 0 or e.factory_ore + in_transit >= capacity) return false;
                e.ore -= 1;
            },
            .goods => {
                if (e.goods == 0) return false;
                e.goods -= 1;
            },
        }
        return true;
    }

    /// Only loads `dispatch` reserved room for arrive, so a delivery never overfills a board.
    pub fn receive(e: *Economy, load: Load) void {
        e.assertStock();
        switch (load) {
            .miner => e.miners += 1,
            .maker => e.workers += 1,
            .ore => e.factory_ore += 1,
            .goods => unreachable, // Credited directly to the receiving city.
        }
        e.assertStock();
    }

    /// Mine and factory boards hold at most `capacity` of each kind, counting queued miners
    /// with the ore they become.
    fn assertStock(e: *const Economy) void {
        assert(e.miners + e.ore <= capacity);
        assert(e.workers <= capacity);
        assert(e.factory_ore <= capacity);
        assert(e.goods <= capacity);
        assert(e.mining_time >= 0);
        assert(e.factory_time >= 0);
    }

    pub fn making(e: *const Economy) bool {
        return e.workers > 0 and e.factory_ore > 0 and e.goods < capacity;
    }

    /// Inputs stay on the board until the shift finishes. Only queued work inherits spare time.
    pub fn update(e: *Economy, dt: f32) void {
        assert(std.math.isFinite(dt));
        assert(dt >= 0);
        e.assertStock();
        defer {
            e.assertStock();
            // Spare time carries over only into a shift that is still short of done.
            assert(e.mining_time < mine_seconds);
            assert(e.factory_time < factory_seconds);
        }
        e.mining_time += dt;
        while (e.miners > 0 and e.mining_time >= mine_seconds) {
            e.mining_time -= mine_seconds;
            e.miners -= 1;
            e.ore += 1;
            e.mined += 1;
        }
        if (e.miners == 0) e.mining_time = 0;

        e.factory_time += dt;
        while (e.making() and e.factory_time >= factory_seconds) {
            e.factory_time -= factory_seconds;
            e.workers -= 1;
            e.factory_ore -= 1;
            e.goods += 1;
            e.made += 1;
        }
        if (!e.making()) e.factory_time = 0;
    }
};

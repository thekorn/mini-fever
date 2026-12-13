const economy = @import("economy.zig");

pub const Policy = enum {
    wait,
    ready_only,

    pub fn toggle(policy: *Policy) void {
        policy.* = switch (policy.*) {
            .wait => .ready_only,
            .ready_only => .wait,
        };
    }

    pub fn label(policy: Policy) []const u8 {
        return switch (policy) {
            .wait => "WAIT FOR FREIGHT",
            .ready_only => "READY ONLY",
        };
    }

    /// Called only for loads this train can take onward. Reserve factory space
    /// for ore already on the way before waiting for another miner to finish.
    pub fn shouldWait(
        policy: Policy,
        e: *const economy.Economy,
        load: economy.Load,
        incoming: usize,
    ) bool {
        if (policy == .ready_only) return false;
        return switch (load) {
            .miner, .maker => false,
            .ore => e.ore == 0 and e.miners > 0 and e.factory_ore + incoming < economy.capacity,
            .goods => e.goods == 0 and e.making(),
        };
    }
};

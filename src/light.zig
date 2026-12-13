//! Towns earn light when riders and goods reach their destination.
pub const Glow = struct { width: f32, alpha: f32 };

pub const Light = struct {
    points: u32 = 0,

    pub fn arrive(l: *Light) void {
        l.points += 1;
    }

    pub fn receiveCrate(l: *Light) void {
        l.points += 4;
    }

    pub fn level(l: Light) u8 {
        return switch (l.points) {
            0...29 => 1,
            30...89 => 2,
            90...199 => 3,
            200...399 => 4,
            else => 5,
        };
    }

    /// Leave unlit towns dark even though they send level-one demand.
    pub fn glow(l: Light) ?Glow {
        if (l.points == 0) return null;
        const n: f32 = @floatFromInt(l.level());
        return .{ .width = 6 + 8 * n, .alpha = 0.09 + 0.03 * n };
    }
};

pub fn totalLevels(stations: anytype) u32 {
    var total: u32 = 0;
    for (stations) |st| {
        if (st.shape.city()) total += st.light.level();
    }
    return total;
}

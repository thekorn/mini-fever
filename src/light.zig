//! Towns earn light when riders and goods reach their destination.
pub const Glow = struct { width: f32, alpha: f32 };

pub const Light = struct {
    points: u32 = 0,
    disconnected_time: f64 = 0,

    pub fn updateConnection(l: *Light, connected: bool, dt: f32) void {
        if (connected or l.points == 0) {
            l.disconnected_time = 0;
            return;
        }
        const seconds_per_point = 5;
        l.disconnected_time += dt;
        while (l.disconnected_time >= seconds_per_point and l.points > 0) {
            l.disconnected_time -= seconds_per_point;
            l.points -= 1;
        }
    }

    pub fn arrive(l: *Light) void {
        l.points += 1;
    }

    pub fn receiveCrate(l: *Light) void {
        l.points += 4;
    }

    pub fn turnAway(l: *Light) void {
        l.points -|= 1;
    }

    /// Keep the opening delay and the old speed limit. Each level adds
    /// a third of the opening rate, about six more riders per minute.
    pub fn spawnDelay(l: Light, random: f32) f32 {
        const steps: f32 = @floatFromInt(l.level() - 1);
        const pace = @max(0.45, 3 / (3 + steps));
        return (2 + random * 2.5) * pace;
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
        if (st.shape.city() and st.light.points > 0) total += st.light.level();
    }
    return total;
}

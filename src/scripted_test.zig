//! Scripted players: whole sessions played through the calls the controls make.
const std = @import("std");
const sim = @import("sim.zig");
const World = sim.World;

pub const dt = 1.0 / 60.0;

/// The opening the README suggests: Pine End, Ridge Mine, Bay Factory, Millbank.
pub fn open(w: *World) bool {
    return w.connect(0, 3) and w.connect(3, 4) and w.connect(4, 1);
}

/// Plays until `seconds` of game time have passed, buying each train as soon as the
/// balance covers it.
pub fn play(w: *World, seconds: f32) void {
    while (w.elapsed < seconds) {
        _ = w.addTrain();
        w.update(dt);
    }
}

test "the suggested opening still carries riders after fifteen minutes" {
    for (1..11) |seed| {
        errdefer std.debug.print("world seed {d}\n", .{seed});
        var w = World.init(seed);
        try std.testing.expect(open(&w));
        play(&w, 600);
        const earlier = w.delivered;
        play(&w, 900);
        // One train alone carries about 20 riders a minute.
        try std.testing.expect(w.delivered - earlier > 100);
        for (w.stationSlice(), 0..) |st, i| {
            const reachable = w.reach(i);
            for (st.waiting.slice()) |dest| try std.testing.expect(reachable.contains(dest));
        }
    }
}

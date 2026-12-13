//! Game simulation: stations, the line the player builds, the train on it, and passengers.
//! It has no rendering or platform dependencies, so it runs in plain unit tests.
const std = @import("std");

pub const Vec2 = @Vector(2, f32);

pub fn length(v: Vec2) f32 {
    return @sqrt(@reduce(.Add, v * v));
}

pub fn splat(x: f32) Vec2 {
    return @splat(x);
}

/// Stations come in shapes; a passenger is the shape of the station it wants to reach.
pub const Shape = enum { circle, square, triangle };

/// The map is 1280 x 720 world units; the renderer scales it to the window.
pub const world_size: Vec2 = .{ 1280, 720 };

pub const station_capacity = 12;
pub const train_capacity = 6;
/// Average train speed in world units per second.
pub const train_speed = 150.0;
/// Extra seconds per trip spent speeding up and slowing down.
pub const ramp_time = 0.6;
/// Seconds for one passenger to get on or off.
pub const board_interval = 0.3;
/// Shortest stop at a station, even when nobody boards.
pub const min_dwell = 0.8;
/// Trains stop this far along the line from a station's center, so the station stays visible.
pub const platform_gap = 52.0;

/// A fixed-capacity queue of passengers in arrival order.
pub fn Passengers(comptime capacity: usize) type {
    return struct {
        items: [capacity]Shape = undefined,
        len: usize = 0,

        const Self = @This();

        pub fn slice(self: *const Self) []const Shape {
            return self.items[0..self.len];
        }

        pub fn full(self: *const Self) bool {
            return self.len == capacity;
        }

        pub fn push(self: *Self, dest: Shape) void {
            std.debug.assert(!self.full());
            self.items[self.len] = dest;
            self.len += 1;
        }

        /// Removes the passenger who has waited longest for `dest`, if any.
        pub fn take(self: *Self, dest: Shape) bool {
            for (self.slice(), 0..) |s, i| {
                if (s != dest) continue;
                std.mem.copyForwards(Shape, self.items[i .. self.len - 1], self.items[i + 1 .. self.len]);
                self.len -= 1;
                return true;
            }
            return false;
        }
    };
}

pub const Station = struct {
    pos: Vec2,
    shape: Shape,
    waiting: Passengers(station_capacity) = .{},
    /// Seconds until the next passenger appears here.
    spawn_timer: f32,
};

/// A track path drawn in the schematic style: only horizontal, vertical, and 45 degree segments.
pub const Route = struct {
    points: [4]Vec2 = undefined,
    len: usize = 0,

    /// Goes straight, turns 45 degrees for the diagonal part, and goes straight again,
    /// splitting the straight distance evenly between both ends.
    pub fn octilinear(a: Vec2, b: Vec2) Route {
        const d = b - a;
        const diag_len = @min(@abs(d[0]), @abs(d[1]));
        const diag = Vec2{ std.math.sign(d[0]), std.math.sign(d[1]) } * splat(diag_len);
        const half_straight = (d - diag) * splat(0.5);
        var r: Route = .{};
        r.add(a);
        if (diag_len > 0.01) {
            r.add(a + half_straight);
            r.add(a + half_straight + diag);
        }
        r.add(b);
        return r;
    }

    fn add(r: *Route, p: Vec2) void {
        if (r.len > 0 and length(p - r.points[r.len - 1]) < 0.01) return;
        r.points[r.len] = p;
        r.len += 1;
    }

    pub fn slice(r: *const Route) []const Vec2 {
        return r.points[0..r.len];
    }

    pub fn totalLength(r: *const Route) f32 {
        var total: f32 = 0;
        for (1..r.len) |i| total += length(r.points[i] - r.points[i - 1]);
        return total;
    }

    pub const Sample = struct { pos: Vec2, dir: Vec2 };

    /// Position and unit direction of travel at `dist` from the first point.
    pub fn sample(r: *const Route, dist: f32) Sample {
        var left = @max(dist, 0);
        var dir: Vec2 = .{ 1, 0 };
        for (1..r.len) |i| {
            const segment = r.points[i] - r.points[i - 1];
            const segment_len = length(segment);
            dir = segment / splat(segment_len);
            if (left <= segment_len) return .{ .pos = r.points[i - 1] + dir * splat(left), .dir = dir };
            left -= segment_len;
        }
        return .{ .pos = r.points[r.len - 1], .dir = dir };
    }

    /// Shortest distance from `p` to the path.
    pub fn distanceTo(r: *const Route, p: Vec2) f32 {
        var best: f32 = length(p - r.points[0]);
        for (1..r.len) |i| {
            const a = r.points[i - 1];
            const ab = r.points[i] - a;
            const t = std.math.clamp(@reduce(.Add, (p - a) * ab) / @reduce(.Add, ab * ab), 0, 1);
            best = @min(best, length(p - (a + ab * splat(t))));
        }
        return best;
    }
};

/// A line between two stations. The route starts at `ends[0]` and finishes at `ends[1]`.
pub const Line = struct {
    ends: [2]usize,
    route: Route,
};

pub const Train = struct {
    riders: Passengers(train_capacity) = .{},
    /// The end of the line the train stands at, or is heading to while moving.
    end: u1 = 0,
    moving: bool = false,
    /// Seconds spent in the current stop or trip.
    timer: f32 = 0,
    /// Seconds collected toward the next passenger getting on or off.
    board_timer: f32 = 0,
    /// Distance along the route from `ends[0]`.
    dist: f32 = 0,
};

pub const World = struct {
    stations: [8]Station = undefined,
    station_count: usize = 0,
    line: ?Line = null,
    train: Train = .{},
    rng: std.Random.DefaultPrng,
    delivered: u32 = 0,
    /// Passengers who gave up because their station was full or their train was removed.
    missed: u32 = 0,
    elapsed: f32 = 0,

    pub fn init(seed: u64) World {
        var w: World = .{ .rng = .init(seed) };
        w.addStation(.{ 300, 520 }, .circle);
        w.addStation(.{ 980, 230 }, .square);
        return w;
    }

    fn addStation(w: *World, pos: Vec2, shape: Shape) void {
        const first_spawn = 0.8 + w.rng.random().float(f32) * 1.5;
        w.stations[w.station_count] = .{ .pos = pos, .shape = shape, .spawn_timer = first_spawn };
        w.station_count += 1;
    }

    pub fn stationSlice(w: *World) []Station {
        return w.stations[0..w.station_count];
    }

    /// Index of the station within `radius` of `p`, if any.
    pub fn stationAt(w: *World, p: Vec2, radius: f32) ?usize {
        for (w.stationSlice(), 0..) |s, i| {
            if (length(s.pos - p) <= radius) return i;
        }
        return null;
    }

    /// Builds a line from station `a` to station `b` and puts a train at `a`.
    /// Only one line exists for now, so this fails while one is built.
    pub fn connect(w: *World, a: usize, b: usize) bool {
        if (w.line != null or a == b) return false;
        const route: Route = .octilinear(w.stations[a].pos, w.stations[b].pos);
        w.line = .{ .ends = .{ a, b }, .route = route };
        w.train = .{ .dist = @min(platform_gap, route.totalLength() / 2) };
        return true;
    }

    /// Removes the line; passengers on board are lost.
    pub fn disconnect(w: *World) void {
        if (w.line == null) return;
        w.missed += @intCast(w.train.riders.len);
        w.line = null;
    }

    pub fn trainPose(w: *const World) ?Route.Sample {
        const line = w.line orelse return null;
        return line.route.sample(w.train.dist);
    }

    pub fn update(w: *World, dt: f32) void {
        w.elapsed += dt;
        for (0..w.station_count) |i| {
            const s = &w.stations[i];
            s.spawn_timer -= dt;
            if (s.spawn_timer <= 0) {
                w.spawn(i);
                s.spawn_timer += w.spawnDelay();
            }
        }
        if (w.line) |line| w.updateTrain(line, dt);
    }

    /// Passengers arrive faster as the game goes on.
    fn spawnDelay(w: *World) f32 {
        const pace = @max(0.45, 1 - w.elapsed / 300);
        return (2.0 + w.rng.random().float(f32) * 2.5) * pace;
    }

    fn spawn(w: *World, i: usize) void {
        const s = &w.stations[i];
        var choices: [8]Shape = undefined;
        var n: usize = 0;
        for (w.stationSlice()) |other| {
            if (other.shape != s.shape) {
                choices[n] = other.shape;
                n += 1;
            }
        }
        if (n == 0) return;
        if (s.waiting.full()) {
            w.missed += 1;
            return;
        }
        s.waiting.push(choices[w.rng.random().uintLessThan(usize, n)]);
    }

    fn updateTrain(w: *World, line: Line, dt: f32) void {
        const t = &w.train;
        t.timer += dt;
        const route_len = line.route.totalLength();
        const gap = @min(platform_gap, route_len / 2);
        if (t.moving) {
            const duration = (route_len - 2 * gap) / train_speed + ramp_time;
            const f = std.math.clamp(t.timer / duration, 0, 1);
            const eased = f * f * (3 - 2 * f);
            t.dist = gap + (route_len - 2 * gap) * if (t.end == 1) eased else 1 - eased;
            if (f >= 1) {
                t.moving = false;
                t.timer = 0;
                t.board_timer = 0;
            }
            return;
        }

        // Stopped at a station: one passenger gets off or on per board_interval.
        const here = &w.stations[line.ends[t.end]];
        const there = w.stations[line.ends[1 - t.end]];
        t.board_timer += dt;
        var done = false;
        while (!done and t.board_timer >= board_interval) {
            t.board_timer -= board_interval;
            if (t.riders.take(here.shape)) {
                w.delivered += 1;
            } else if (!t.riders.full() and here.waiting.take(there.shape)) {
                t.riders.push(there.shape);
            } else {
                done = true;
            }
        }
        if (done and t.timer >= min_dwell) {
            t.moving = true;
            t.end = 1 - t.end;
            t.timer = 0;
        }
    }
};

fn quietWorld() World {
    var w = World.init(1);
    for (w.stationSlice()) |*s| s.spawn_timer = std.math.inf(f32);
    return w;
}

fn run(w: *World, seconds: f32) void {
    const dt = 1.0 / 60.0;
    var t: f32 = 0;
    while (t < seconds) : (t += dt) w.update(dt);
}

test "routes use only horizontal, vertical, and diagonal segments" {
    const r = Route.octilinear(.{ 0, 0 }, .{ 100, -40 });
    try std.testing.expectEqual(4, r.len);
    try std.testing.expectEqual(Vec2{ 100, -40 }, r.points[3]);
    for (1..r.len) |i| {
        const d = @abs(r.points[i] - r.points[i - 1]);
        try std.testing.expect(d[0] < 0.001 or d[1] < 0.001 or @abs(d[0] - d[1]) < 0.001);
    }
    try std.testing.expectApproxEqAbs(60 + 40 * @sqrt(2.0), r.totalLength(), 0.001);
    try std.testing.expectEqual(Vec2{ 30, 0 }, r.sample(30).pos);

    // A pure diagonal or straight connection has no zero-length segments.
    try std.testing.expectEqual(2, Route.octilinear(.{ 0, 0 }, .{ 50, 50 }).len);
    try std.testing.expectEqual(2, Route.octilinear(.{ 0, 0 }, .{ 0, 80 }).len);
}

test "the train carries everyone both ways, over several trips when it is full" {
    var w = quietWorld();
    for (0..8) |_| w.stations[0].waiting.push(.square);
    for (0..2) |_| w.stations[1].waiting.push(.circle);
    try std.testing.expect(w.connect(0, 1));

    // One trip carries at most a train's capacity.
    run(&w, 6);
    try std.testing.expectEqual(2, w.stations[0].waiting.len);
    try std.testing.expectEqual(6, w.train.riders.len);

    run(&w, 60);
    try std.testing.expectEqual(10, w.delivered);
    try std.testing.expectEqual(0, w.stations[0].waiting.len);
    try std.testing.expectEqual(0, w.stations[1].waiting.len);
    try std.testing.expectEqual(0, w.train.riders.len);
}

test "only one line, between two different stations" {
    var w = quietWorld();
    try std.testing.expect(!w.connect(0, 0));
    try std.testing.expect(w.connect(1, 0));
    try std.testing.expect(!w.connect(0, 1));
    w.disconnect();
    try std.testing.expect(w.connect(0, 1));
}

test "a full station turns new passengers away" {
    var w = World.init(7);
    run(&w, 120);
    try std.testing.expect(w.stations[0].waiting.full());
    try std.testing.expect(w.missed > 0);
    for (w.stations[0].waiting.slice()) |dest| try std.testing.expectEqual(Shape.square, dest);
}

test "station selection includes the radius but excludes points just outside" {
    var w = quietWorld();
    const p = w.stations[1].pos + Vec2{ -3, 4 };
    try std.testing.expectEqual(@as(?usize, 1), w.stationAt(p, 5));
    try std.testing.expectEqual(null, w.stationAt(p, 4.99));
}

test "line selection measures distance to the diagonal and stops at the endpoints" {
    const r = Route.octilinear(.{ 0, 0 }, .{ 100, -40 });
    // The perpendicular from (53, -17) meets the diagonal at (50, -20).
    try std.testing.expectApproxEqAbs(3 * @sqrt(2.0), r.distanceTo(.{ 53, -17 }), 0.001);
    try std.testing.expectEqual(5, r.distanceTo(.{ -4, 3 }));
    try std.testing.expectEqual(5, r.distanceTo(.{ 103, -44 }));
}

test "boarding takes the oldest matching passenger and preserves the remaining queue" {
    var w = quietWorld();
    const queue = &w.stations[0].waiting;
    for ([_]Shape{ .triangle, .square, .triangle, .square }) |dest| queue.push(dest);
    try std.testing.expect(w.connect(0, 1));
    w.update(board_interval / 2.0);
    try std.testing.expectEqual(0, w.train.riders.len);
    w.update(board_interval / 2.0);
    try std.testing.expectEqualSlices(Shape, &.{.square}, w.train.riders.slice());
    try std.testing.expectEqualSlices(Shape, &.{ .triangle, .triangle, .square }, queue.slice());
}

test "removing a reverse line counts only riders once and leaves the queue for the next train" {
    var w = quietWorld();
    w.stations[1].waiting.push(.circle);
    w.stations[1].waiting.push(.circle);
    try std.testing.expect(w.connect(1, 0));
    try std.testing.expectEqual(w.stations[1].pos - Vec2{ platform_gap, 0 }, w.trainPose().?.pos);
    w.update(board_interval);
    w.disconnect();
    w.disconnect();
    try std.testing.expectEqual(null, w.trainPose());
    try std.testing.expectEqual(1, w.missed);
    try std.testing.expectEqual(1, w.stations[1].waiting.len);

    try std.testing.expect(w.connect(0, 1));
    try std.testing.expectEqual(0, w.train.riders.len);
    run(&w, 30);
    try std.testing.expectEqual(1, w.delivered);
    try std.testing.expectEqual(1, w.missed);
}

//! Game simulation: stations, the line the player builds, the train on it, and passengers.
//! It has no rendering or platform dependencies, so it runs in plain unit tests.
const std = @import("std");
const economy = @import("economy.zig");

const starting_budget = 2000;
const track_rate = 1.0;
pub const train_price = 500;
const fare = 25;
const goods_price = 100;

pub const Vec2 = @Vector(2, f32);

pub fn length(v: Vec2) f32 {
    return @sqrt(@reduce(.Add, v * v));
}

pub fn splat(x: f32) Vec2 {
    return @splat(x);
}

/// Stations come in shapes; a passenger is the shape of the station it wants to reach.
pub const Shape = enum {
    circle,
    square,
    triangle,
    mine,
    factory,

    pub fn city(shape: Shape) bool {
        return shape != .mine and shape != .factory;
    }
};

/// The original district stays at the center of the region.
pub const world_size: Vec2 = .{ 3840, 2160 };
pub const world_min: Vec2 = .{ -1280, -720 };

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
pub const max_stations = 14;
/// Most trains the player can run on one line.
pub const max_trains = 3;
/// Share of an even spacing a train waits for at the end of the line before leaving.
pub const headway_share = 0.85;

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
            return self.takeAny(.initOne(dest)) != null;
        }

        /// Removes and returns the passenger who has waited longest for any of `shapes`.
        pub fn takeAny(self: *Self, shapes: std.EnumSet(Shape)) ?Shape {
            for (self.slice(), 0..) |s, i| {
                if (!shapes.contains(s)) continue;
                std.mem.copyForwards(Shape, self.items[i .. self.len - 1], self.items[i + 1 .. self.len]);
                self.len -= 1;
                return s;
            }
            return null;
        }
    };
}

pub const Station = struct {
    pos: Vec2,
    shape: Shape,
    regional: bool = false,
    goods_received: u32 = 0,
    waiting: Passengers(station_capacity) = .{},
    /// Seconds until the next passenger appears here.
    spawn_timer: f32,
};

/// A track path drawn in the schematic style: only horizontal, vertical, and 45 degree segments.
pub const Route = struct {
    // An octilinear connection adds at most three points per station.
    points: [1 + 3 * (max_stations - 1)]Vec2 = undefined,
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

/// A line through stations in order. The route starts at `stops[0]` and passes each stop.
pub const Line = struct {
    stops: [max_stations]usize = undefined,
    len: usize = 0,
    route: Route = .{},
    /// Distance along the route of each stop.
    stop_dist: [max_stations]f32 = undefined,

    pub fn stopSlice(l: *const Line) []const usize {
        return l.stops[0..l.len];
    }

    pub fn has(l: *const Line, station: usize) bool {
        return std.mem.findScalar(usize, l.stopSlice(), station) != null;
    }

    /// Whether `station` is the first or last stop, where the line can grow.
    pub fn isEnd(l: *const Line, station: usize) bool {
        return station == l.stops[0] or station == l.stops[l.len - 1];
    }

    fn rebuild(l: *Line, stations: []const Station) void {
        l.route = .{};
        l.route.add(stations[l.stops[0]].pos);
        l.stop_dist[0] = 0;
        for (1..l.len) |i| {
            const leg = Route.octilinear(stations[l.stops[i - 1]].pos, stations[l.stops[i]].pos);
            for (leg.slice()[1..]) |p| l.route.add(p);
            l.stop_dist[i] = l.route.totalLength();
        }
    }

    /// Where a train arriving at stop `i` while moving in `dir` halts: short of the station,
    /// but never more than halfway back along the leg it came on.
    fn platform(l: *const Line, i: usize, dir: i8) f32 {
        const prev = @as(isize, @intCast(i)) - dir;
        const leg = if (prev >= 0 and prev < l.len) @abs(l.stop_dist[i] - l.stop_dist[@intCast(prev)]) else 0;
        return l.stop_dist[i] - @as(f32, @floatFromInt(dir)) * @min(platform_gap, leg / 2);
    }
};

pub const Train = struct {
    riders: Passengers(train_capacity) = .{},
    wagon: economy.Wagon = .empty,
    /// Index into the line's stops of the stop the train stands at, or is heading to.
    stop: usize = 0,
    /// +1 toward the last stop, -1 toward the first. While stopped, the way it leaves next.
    dir: i8 = 1,
    moving: bool = false,
    /// Seconds spent in the current stop or trip.
    timer: f32 = 0,
    /// Seconds collected toward the next passenger getting on or off.
    board_timer: f32 = 0,
    /// Distance along the route from the first stop.
    dist: f32 = 0,
    /// Distance along the route where the current trip started.
    from: f32 = 0,
};

pub const World = struct {
    stations: [max_stations]Station = undefined,
    station_count: usize = 0,
    line: ?Line = null,
    trains: [max_trains]Train = undefined,
    train_count: usize = 0,
    rng: std.Random.DefaultPrng,
    industry: economy.Economy = .{},
    balance: u64 = starting_budget,
    delivered: u32 = 0,
    /// Passengers who gave up because their station was full or their train was removed.
    missed: u32 = 0,
    elapsed: f32 = 0,

    pub fn init(seed: u64) World {
        var w: World = .{ .rng = .init(seed) };
        w.addStation(.{ 300, 520 }, .circle);
        w.addStation(.{ 980, 230 }, .square);
        w.addStation(.{ 1150, 180 }, .triangle);
        w.addStation(.{ 155, 320 }, .mine);
        w.addStation(.{ 480, 180 }, .factory);
        const district_count = w.station_count;
        w.addStation(.{ -910, 20 }, .square);
        w.addStation(.{ -520, -440 }, .triangle);
        w.addStation(.{ 280, -350 }, .circle);
        w.addStation(.{ 1130, -470 }, .square);
        w.addStation(.{ 2080, -270 }, .circle);
        w.addStation(.{ 2220, 320 }, .triangle);
        w.addStation(.{ 1830, 1050 }, .square);
        w.addStation(.{ 230, 1130 }, .triangle);
        w.addStation(.{ -820, 870 }, .circle);
        for (w.stations[district_count..w.station_count]) |*st| st.regional = true;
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

    /// Whether dragging between `a` and `b` builds track: either there is no line yet, or one
    /// of them is an end of the line and the other is not on it.
    pub fn canConnect(w: *const World, a: usize, b: usize) bool {
        if (a == b) return false;
        const line = w.line orelse return true;
        if (line.has(a) == line.has(b)) return false;
        return line.isEnd(if (line.has(a)) a else b);
    }

    pub fn addBudget(w: *World) void {
        w.balance += 1000;
    }

    pub fn connectionCost(w: *const World, a: usize, b: usize) u64 {
        const leg = Route.octilinear(w.stations[a].pos, w.stations[b].pos);
        const track: u64 = @intFromFloat(@ceil(leg.totalLength() * track_rate));
        return if (w.line == null) track + train_price else track;
    }

    /// Builds a line from `a` to `b` with a train at `a`, or extends the line from one of its
    /// ends to a new station.
    pub fn connect(w: *World, a: usize, b: usize) bool {
        if (!w.canConnect(a, b)) return false;
        const cost = w.connectionCost(a, b);
        if (w.balance < cost) return false;
        w.balance -= cost;
        const stations = w.stations[0..w.station_count];
        if (w.line == null) {
            var line: Line = .{ .len = 2 };
            line.stops[0] = a;
            line.stops[1] = b;
            line.rebuild(stations);
            w.line = line;
            // As if it had arrived from the far end and turned around.
            w.trains[0] = .{ .dist = line.platform(0, -1) };
            w.train_count = 1;
            return true;
        }

        const line = &w.line.?;
        const end = if (line.has(a)) a else b;
        const new = if (end == a) b else a;
        const old_len = line.route.totalLength();
        if (end == line.stops[line.len - 1]) {
            line.stops[line.len] = new;
            line.len += 1;
            line.rebuild(stations);
        } else {
            std.mem.copyBackwards(usize, line.stops[1 .. line.len + 1], line.stops[0..line.len]);
            line.stops[0] = new;
            line.len += 1;
            line.rebuild(stations);
            // The route now starts further back, so each train's place along it moves too.
            const shift = line.route.totalLength() - old_len;
            for (w.trains[0..w.train_count]) |*t| {
                t.stop += 1;
                t.dist += shift;
                t.from += shift;
            }
        }
        return true;
    }

    /// Removes the line; passengers on board are lost.
    pub fn disconnect(w: *World) void {
        if (w.line == null) return;
        for (w.trains[0..w.train_count]) |t| w.missed += @intCast(t.riders.len);
        w.train_count = 0;
        w.line = null;
    }

    /// Adds a train to the line, up to `max_trains`. It waits at whichever platform, in
    /// whichever direction, is furthest around the round trip from the trains already running.
    pub fn addTrain(w: *World) bool {
        const line = &(w.line orelse return false);
        if (w.train_count == max_trains or w.balance < train_price) return false;
        w.balance -= train_price;
        const round_trip = 2 * line.route.totalLength();
        var best: Train = .{};
        var best_gap: f32 = -1;
        for (0..line.len) |i| for ([_]i8{ 1, -1 }) |dir| {
            // A train leaves an end only away from it.
            if ((i == 0 and dir < 0) or (i == line.len - 1 and dir > 0)) continue;
            // It stands where a train coming the other way into an end, or the same way
            // through a middle stop, would have halted.
            const came = if (i == 0 or i == line.len - 1) -dir else dir;
            const c: Train = .{ .stop = i, .dir = dir, .dist = line.platform(i, came) };
            var gap = round_trip;
            for (w.trainSlice()) |*t| {
                const d = @abs(cyclePosition(line, &c) - cyclePosition(line, t));
                gap = @min(gap, @min(d, round_trip - d));
            }
            if (gap > best_gap) {
                best = c;
                best_gap = gap;
            }
        };
        w.trains[w.train_count] = best;
        w.train_count += 1;
        return true;
    }

    pub fn trainSlice(w: *const World) []const Train {
        return w.trains[0..w.train_count];
    }

    pub fn trainPose(w: *const World, i: usize) ?Route.Sample {
        const line = w.line orelse return null;
        if (i >= w.train_count) return null;
        return line.route.sample(w.trains[i].dist);
    }

    pub fn update(w: *World, dt: f32) void {
        w.elapsed += dt;
        w.industry.update(dt);
        for (0..w.station_count) |i| {
            const s = &w.stations[i];
            if (!s.shape.city()) continue;
            // Outlying towns generate demand only while served by T1.
            if (s.regional and (w.line == null or !w.line.?.has(i))) continue;
            s.spawn_timer -= dt;
            if (s.spawn_timer <= 0) {
                w.spawn(i);
                s.spawn_timer += w.spawnDelay();
            }
        }
        if (w.line) |*line| for (0..w.train_count) |i| w.updateTrain(line, i, dt);
    }

    /// Passengers arrive faster as the game goes on.
    fn spawnDelay(w: *World) f32 {
        const pace = @max(0.45, 1 - w.elapsed / 300);
        return (2.0 + w.rng.random().float(f32) * 2.5) * pace;
    }

    fn spawn(w: *World, i: usize) void {
        const s = &w.stations[i];
        var choices: [max_stations]Shape = undefined;
        var n: usize = 0;
        for (w.stationSlice()) |other| {
            if (other.shape.city() and other.shape != s.shape) {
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

    /// How far a train is around the line's round trip: out along the route, then back.
    fn cyclePosition(line: *const Line, t: *const Train) f32 {
        const len = line.route.totalLength();
        return if (t.dir > 0) t.dist else 2 * len - t.dist;
    }

    /// At either end of the line, a train waits until the train ahead of it on the round trip
    /// has a fair share of the trip's lead, so trains spread out instead of bunching.
    fn holdsForHeadway(w: *const World, line: *const Line, own: usize) bool {
        const t = &w.trains[own];
        if (t.stop != 0 and t.stop != line.len - 1) return false;
        const round_trip = 2 * line.route.totalLength();
        const fair_lead = round_trip * headway_share / @as(f32, @floatFromInt(w.train_count));
        for (w.trains[0..w.train_count], 0..) |*other, i| {
            if (i == own) continue;
            const lead = @mod(cyclePosition(line, other) - cyclePosition(line, t), round_trip);
            // Two trains in exactly the same place: only the later one waits.
            if (lead == 0 and i > own) continue;
            if (lead < fair_lead) return true;
        }
        return false;
    }

    /// Shapes of the stops after stop `i` in direction `dir`.
    fn shapesAhead(w: *const World, line: *const Line, i: usize, dir: i8) std.EnumSet(Shape) {
        var set: std.EnumSet(Shape) = .empty;
        var k = @as(isize, @intCast(i)) + dir;
        while (k >= 0 and k < line.len) : (k += dir) set.insert(w.stations[line.stops[@intCast(k)]].shape);
        return set;
    }

    fn transfer(w: *World, t: *Train, here: *Station, ahead: std.EnumSet(Shape)) bool {
        const city_ahead = ahead.contains(.circle) or ahead.contains(.square) or ahead.contains(.triangle);
        // Unload before loading so this train can take the output of its own delivery.
        for (std.enums.values(economy.Load)) |load| {
            const accepts = switch (load) {
                .miner => here.shape == .mine,
                .maker, .ore => here.shape == .factory,
                .goods => here.shape.city(),
            };
            if (!accepts or !t.wagon.contains(load)) continue;
            t.wagon.remove(load);
            if (load == .goods) {
                here.goods_received += 1;
                w.balance += goods_price;
            } else {
                w.industry.receive(load);
                if (load == .miner or load == .maker) w.balance += fare;
            }
            return true;
        }
        for (std.enums.values(economy.Load)) |load| {
            const ships = switch (load) {
                .miner => here.shape.city() and ahead.contains(.mine),
                .maker => here.shape.city() and ahead.contains(.factory),
                .ore => here.shape == .mine and ahead.contains(.factory),
                .goods => here.shape == .factory and city_ahead,
            };
            if (!ships or t.wagon.contains(load)) continue;
            // Wait for an active shift only if this train can take its output onward.
            if (load == .goods and w.industry.goods == 0 and w.industry.making()) return true;
            var incoming: usize = 0;
            for (w.trainSlice()) |other| incoming += @intFromBool(other.wagon.contains(load));
            if (load == .ore and w.industry.ore == 0 and w.industry.miners > 0 and
                w.industry.factory_ore + incoming < economy.capacity) return true;
            if (!w.industry.dispatch(load, incoming)) continue;
            t.wagon.insert(load);
            return true;
        }
        return false;
    }

    fn updateTrain(w: *World, line: *const Line, own: usize, dt: f32) void {
        const t = &w.trains[own];
        t.timer += dt;
        if (t.moving) {
            const target = line.platform(t.stop, t.dir);
            const duration = @abs(target - t.from) / train_speed + ramp_time;
            const f = std.math.clamp(t.timer / duration, 0, 1);
            const eased = f * f * (3 - 2 * f);
            t.dist = t.from + (target - t.from) * eased;
            if (f >= 1) {
                t.moving = false;
                t.timer = 0;
                t.board_timer = 0;
                // At an end of the line the train turns around.
                if (t.stop == line.len - 1) t.dir = -1;
                if (t.stop == 0) t.dir = 1;
            }
            return;
        }

        // Stopped at a station: one passenger gets off or on per board_interval. Only
        // passengers bound for a stop further along this direction get on.
        const here = &w.stations[line.stops[t.stop]];
        const ahead = w.shapesAhead(line, t.stop, t.dir);
        t.board_timer += dt;
        var done = false;
        while (!done and t.board_timer >= board_interval) {
            t.board_timer -= board_interval;
            if (t.riders.take(here.shape)) {
                w.delivered += 1;
                w.balance += fare;
            } else if (w.transfer(t, here, ahead)) {
                continue;
            } else if (t.riders.full()) {
                done = true;
            } else if (here.waiting.takeAny(ahead)) |dest| {
                t.riders.push(dest);
            } else {
                done = true;
            }
        }
        if (done and t.timer >= min_dwell and !w.holdsForHeadway(line, own)) {
            t.moving = true;
            t.from = t.dist;
            t.stop = @intCast(@as(isize, @intCast(t.stop)) + t.dir);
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

test "budget charges the bent leg and first train together, then only new track" {
    var w = World.init(1);
    // 390 straight units and 290 diagonal steps, rounded up once.
    const opening = 801 + train_price;
    try std.testing.expectEqual(opening, w.connectionCost(0, 1));
    w.balance = opening - 1;
    try std.testing.expect(!w.connect(0, 1));
    try std.testing.expectEqual(opening - 1, w.balance);
    try std.testing.expect(w.line == null and w.train_count == 0);
    w.balance += 1;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expectEqual(0, w.balance);

    const before = w.trains[0];
    w.balance = 260;
    try std.testing.expect(!w.connect(3, 0));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1 }, w.line.?.stopSlice());
    try std.testing.expectEqual(before, w.trains[0]);
    try std.testing.expectEqual(260, w.balance);
    w.balance += 1;
    try std.testing.expect(w.connect(3, 0));
    try std.testing.expectEqual(0, w.balance);

    w.balance = train_price - 1;
    try std.testing.expect(!w.addTrain());
    try std.testing.expectEqual(1, w.train_count);
    try std.testing.expectEqual(train_price - 1, w.balance);
    w.balance += 1;
    try std.testing.expect(w.addTrain());
    try std.testing.expectEqual(0, w.balance);
}

test "regional stops wait for service and the line can reach them all" {
    var w = World.init(7);
    w.balance = 30000;
    run(&w, 60);
    for (w.stationSlice(), 0..) |st, i| {
        if (st.regional) try std.testing.expectEqual(0, st.waiting.len);
        if (i > 0) try std.testing.expect(w.connect(i - 1, i));
    }
    run(&w, 3);
    for (w.stationSlice()) |st| {
        if (st.regional) try std.testing.expect(st.waiting.len > 0);
    }
}

test "workers, ore and goods share a line with a full passenger train" {
    var w = quietWorld();
    for (0..train_capacity) |_| w.stations[0].waiting.push(.square);
    try std.testing.expect(w.connect(0, 3));
    try std.testing.expect(w.connect(3, 4));
    try std.testing.expect(w.connect(4, 1));
    const remaining = starting_budget - train_price - 261 - 383 - 521;
    run(&w, 3);
    try std.testing.expectEqual(remaining, w.balance);
    try std.testing.expect(w.trains[0].wagon.contains(.miner));
    try std.testing.expect(w.trains[0].wagon.contains(.maker));
    try std.testing.expectEqual(train_capacity, w.trains[0].riders.len);
    run(&w, 11);
    try std.testing.expect(w.industry.factory_time > 0);
    try std.testing.expectEqual(remaining + 2 * fare, w.balance);
    try std.testing.expectEqual(0, w.industry.made);
    try std.testing.expectEqual(2, w.trains[0].stop);
    try std.testing.expect(!w.trains[0].moving);
    run(&w, 12);
    try std.testing.expectEqual(1, w.stations[1].goods_received);
    try std.testing.expectEqual(train_capacity, w.delivered);
    try std.testing.expectEqual(remaining + (2 + train_capacity) * fare + goods_price, w.balance);
    try std.testing.expectEqual(0, w.missed);
}

test "a mine fills up until the factory joins, even with three trains" {
    var w = World.init(9);
    w.addBudget();
    try std.testing.expectEqual(starting_budget + 1000, w.balance);
    try std.testing.expect(w.connect(3, 0));
    try std.testing.expect(w.addTrain());
    try std.testing.expect(w.addTrain());
    run(&w, 60);
    try std.testing.expectEqual(economy.capacity, w.industry.ore);
    try std.testing.expectEqual(0, w.stations[0].goods_received);
    try std.testing.expect(w.connect(0, 4));
    run(&w, 90);
    try std.testing.expect(w.stations[0].goods_received > 4);
    try std.testing.expectEqual(0, w.delivered);
    for (w.stationSlice()) |s| {
        if (!s.shape.city()) try std.testing.expectEqual(0, s.waiting.len);
        for (s.waiting.slice()) |dest| try std.testing.expect(dest.city());
    }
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
    try std.testing.expectEqual(6, w.trains[0].riders.len);

    run(&w, 60);
    try std.testing.expectEqual(10, w.delivered);
    try std.testing.expectEqual(0, w.stations[0].waiting.len);
    try std.testing.expectEqual(0, w.stations[1].waiting.len);
    try std.testing.expectEqual(0, w.trains[0].riders.len);
}

test "only one line, between two different stations" {
    var w = quietWorld();
    w.balance = 3000;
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
    for (w.stations[0].waiting.slice()) |dest| try std.testing.expect(dest != .circle);
}

test "the line grows only from an end, to a station not yet on it" {
    var w = quietWorld();
    w.balance = 3000;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(!w.connect(1, 0));
    // Dragging from the new station onto an end works as well as from the end.
    try std.testing.expect(w.connect(2, 1));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, w.line.?.stopSlice());
    try std.testing.expect(!w.canConnect(1, 2));

    // Growing at the front renumbers the stops but leaves the train where it was.
    w.disconnect();
    try std.testing.expect(w.connect(1, 2));
    run(&w, 3);
    const before = w.trainPose(0).?.pos;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, w.line.?.stopSlice());
    try std.testing.expect(samePoint(before, w.trainPose(0).?.pos));
    try std.testing.expect(!w.canConnect(1, 0));
    try std.testing.expect(!w.canConnect(1, 2));
}

fn samePoint(a: Vec2, b: Vec2) bool {
    return length(a - b) < 0.01;
}

test "the train stops at a middle station and only takes passengers going its way" {
    var w = quietWorld();
    for ([_]Shape{ .triangle, .square }) |dest| w.stations[0].waiting.push(dest);
    for ([_]Shape{ .circle, .triangle }) |dest| w.stations[1].waiting.push(dest);
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(w.connect(1, 2));
    try std.testing.expect(w.addTrain());

    // The second train starts at Highmoor, so it reaches Millbank first, heading for Pine End:
    // it takes the circle passenger and leaves the triangle one for the train going the other way.
    try runUntil(&w, struct {
        fn done(v: *const World) bool {
            return v.trains[1].moving and v.trains[1].stop == 0;
        }
    }.done);
    try std.testing.expectEqualSlices(Shape, &.{.circle}, w.trains[1].riders.slice());
    try std.testing.expectEqualSlices(Shape, &.{.triangle}, w.stations[1].waiting.slice());

    // The first train drops the square passenger at Millbank and picks up the triangle one.
    try runUntil(&w, struct {
        fn done(v: *const World) bool {
            return v.trains[0].moving and v.trains[0].stop == 2;
        }
    }.done);
    try std.testing.expectEqualSlices(Shape, &.{ .triangle, .triangle }, w.trains[0].riders.slice());
    try std.testing.expectEqual(0, w.stations[1].waiting.len);

    run(&w, 40);
    try std.testing.expectEqual(4, w.delivered);
    for (w.stationSlice()) |s| try std.testing.expectEqual(0, s.waiting.len);
    for (w.trainSlice()) |t| try std.testing.expectEqual(0, t.riders.len);
}

test "the player adds trains up to the limit, each starting in the biggest gap" {
    var w = quietWorld();
    w.balance = 4000;
    try std.testing.expect(!w.addTrain());
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(w.connect(1, 2));
    try std.testing.expectEqual(1, w.trainSlice().len);

    // The first train waits at Pine End, so the second one starts at Highmoor facing back.
    try std.testing.expect(w.addTrain());
    try std.testing.expectEqual(-1, w.trains[1].dir);
    try std.testing.expect(length(w.trainPose(1).?.pos - w.stations[2].pos) <= platform_gap + 0.01);
    // With both ends taken, the third waits at Millbank heading out: it is 295 units around
    // the round trip from the nearest train, while Millbank heading back is only 87 behind
    // the Highmoor train.
    try std.testing.expect(w.addTrain());
    try std.testing.expectEqual(1, w.trains[2].stop);
    try std.testing.expectEqual(1, w.trains[2].dir);
    try std.testing.expect(!w.addTrain());
    try std.testing.expectEqual(max_trains, w.trainSlice().len);

    // Removing the line loses the riders of every train; a new line starts with one train.
    w.trains[0].riders.push(.square);
    w.trains[1].riders.push(.circle);
    w.disconnect();
    try std.testing.expectEqual(2, w.missed);
    try std.testing.expectEqual(null, w.trainPose(0));
    try std.testing.expect(w.connect(2, 1));
    try std.testing.expectEqual(1, w.trainSlice().len);
}

test "trains that start together spread out around the line" {
    var w = World.init(3);
    w.balance = 3000;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(w.connect(1, 2));
    try std.testing.expect(w.addTrain());
    try std.testing.expect(w.addTrain());
    w.trains[1] = w.trains[0];
    w.trains[2] = w.trains[0];
    run(&w, 300);
    const line = &w.line.?;
    const round_trip = 2 * line.route.totalLength();
    // Evenly spaced trains are a third of a round trip apart; none may be close behind another.
    for (w.trainSlice(), 0..) |*a, i| for (w.trainSlice(), 0..) |*b, j| {
        if (i == j) continue;
        const d = @abs(World.cyclePosition(line, a) - World.cyclePosition(line, b));
        try std.testing.expect(@min(d, round_trip - d) > 0.15 * round_trip);
    };
}

fn runUntil(w: *World, comptime done: fn (*const World) bool) !void {
    var steps: usize = 0;
    while (!done(w)) : (steps += 1) {
        try std.testing.expect(steps < 60 * 60);
        w.update(1.0 / 60.0);
    }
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
    try std.testing.expectEqual(0, w.trains[0].riders.len);
    w.update(board_interval / 2.0);
    try std.testing.expectEqualSlices(Shape, &.{.square}, w.trains[0].riders.slice());
    try std.testing.expectEqualSlices(Shape, &.{ .triangle, .triangle, .square }, queue.slice());
}

test "removing a reverse line counts only riders once and leaves the queue for the next train" {
    var w = quietWorld();
    w.balance = 3000;
    w.stations[1].waiting.push(.circle);
    w.stations[1].waiting.push(.circle);
    try std.testing.expect(w.connect(1, 0));
    try std.testing.expectEqual(w.stations[1].pos - Vec2{ platform_gap, 0 }, w.trainPose(0).?.pos);
    w.update(board_interval);
    w.disconnect();
    w.disconnect();
    try std.testing.expectEqual(null, w.trainPose(0));
    try std.testing.expectEqual(1, w.missed);
    try std.testing.expectEqual(1, w.stations[1].waiting.len);

    try std.testing.expect(w.connect(0, 1));
    try std.testing.expectEqual(0, w.trains[0].riders.len);
    run(&w, 30);
    try std.testing.expectEqual(1, w.delivered);
    try std.testing.expectEqual(1, w.missed);
}

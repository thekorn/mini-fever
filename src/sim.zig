//! Game simulation: stations, the line the player builds, the train on it, and passengers.
//! It has no rendering or platform dependencies, so it runs in plain unit tests.
const std = @import("std");
const Economy = @import("Economy.zig");
const Terrain = @import("Terrain.zig");
const Light = @import("Light.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const transfers = @import("transfer.zig");
const Town = @import("Town.zig");
const assert = std.debug.assert;

pub const starting_budget = 2000;
pub const track_rate = 1.0;
pub const train_price = 500;
pub const fare = 25;
pub const goods_price = 100;

pub const Vec2 = @Vector(2, f32);

pub fn length(v: Vec2) f32 {
    return @sqrt(@reduce(.Add, v * v));
}

pub fn splat(x: f32) Vec2 {
    return @splat(x);
}

/// A uniform index below `less_than` that is the same on every target. Drawing a `usize`
/// reads 32 random bits on wasm32 but 64 on x86_64, so a seed would give the browser another
/// region and other riders. Drawing a `u64` keeps the sequences native builds always had.
pub fn indexBelow(random: std.Random, less_than: usize) usize {
    assert(less_than > 0);
    const index: usize = @intCast(random.uintLessThan(u64, less_than));
    assert(index < less_than);
    return index;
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

    /// Whether a train can unload `load` at a station of this shape.
    pub fn accepts(shape: Shape, load: Economy.Load) bool {
        return switch (load) {
            .miner => shape == .mine,
            .maker, .ore => shape == .factory,
            .goods => shape.city(),
        };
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
/// Lines the player can open.
pub const max_services = 2;
/// Share of an even spacing a train waits for at the end of the line before leaving.
pub const headway_share = 0.85;
/// Regions `World.init` generates before it settles for the fallback map. Each region fits
/// the stations about 38% of the time; across 40,000 seeds the worst needed 24 regions.
pub const regions_max = 64;

comptime {
    // A new player can always open a line with its first train.
    assert(train_price < starting_budget);
    assert(max_trains >= 1);
    assert(regions_max >= 1);
}

const station_shapes = [max_stations]Shape{
    .circle, .square, .triangle, .mine,     .factory, .square,   .triangle,
    .circle, .square, .circle,   .triangle, .square,  .triangle, .circle,
};

/// Stops for the fallback map, by station index. They meet every placement rule: the freight
/// line 0, 3, 4, 1 has legs of at most 320 units, and outlying cities ring the district.
const fallback_positions = [max_stations]Vec2{
    .{ 200, 520 },   .{ 840, 230 },  .{ 640, 520 },   .{ 200, 230 },  .{ 520, 230 },
    .{ -700, -300 }, .{ -700, 350 }, .{ -700, 1000 }, .{ 300, 1050 }, .{ 1100, 1050 },
    .{ 2000, 1000 }, .{ 2000, 350 }, .{ 1500, -350 }, .{ 500, -350 },
};

fn finite(v: Vec2) bool {
    return std.math.isFinite(v[0]) and std.math.isFinite(v[1]);
}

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
                const remaining = self.items[i + 1 .. self.len];
                @memmove(self.items[i .. self.len - 1], remaining);
                self.len -= 1;
                return s;
            }
            return null;
        }
    };
}

/// `time` is an absolute `World.elapsed` timestamp, so it keeps the same f64 precision.
const Transaction = struct { amount: i64 = 0, time: f64 = 0 };

pub const Station = struct {
    pos: Vec2,
    shape: Shape,
    regional: bool = false,
    goods_received: u32 = 0,
    /// Grows as riders and crates arrive here.
    light: Light = .{},
    transactions: [4]Transaction = @splat(.{}),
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
        assert(finite(p));
        if (r.len > 0 and length(p - r.points[r.len - 1]) < 0.01) return;
        assert(r.len < r.points.len);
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
        assert(r.len >= 1);
        assert(std.math.isFinite(dist));
        var left = @max(dist, 0);
        var dir: Vec2 = .{ 1, 0 };
        for (1..r.len) |i| {
            const segment = r.points[i] - r.points[i - 1];
            const segment_len = length(segment);
            dir = segment / splat(segment_len);
            if (left <= segment_len) {
                return .{ .pos = r.points[i - 1] + dir * splat(left), .dir = dir };
            }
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

    pub fn rebuild(l: *Line, stations: []const Station) void {
        assert(l.len >= 2);
        assert(l.len <= max_stations);
        for (l.stopSlice()) |station| assert(station < stations.len);
        l.route = .{};
        l.route.add(stations[l.stops[0]].pos);
        l.stop_dist[0] = 0;
        for (1..l.len) |i| {
            assert(l.stops[i] != l.stops[i - 1]);
            const leg = Route.octilinear(stations[l.stops[i - 1]].pos, stations[l.stops[i]].pos);
            for (leg.slice()[1..]) |p| l.route.add(p);
            l.stop_dist[i] = l.route.totalLength();
        }
        l.assertValid();
    }

    /// Stops are distinct, in order along a finite route that ends at the last stop.
    fn assertValid(l: *const Line) void {
        assert(l.len >= 2);
        assert(l.len <= max_stations);
        assert(l.route.len >= 2);
        const total = l.route.totalLength();
        assert(std.math.isFinite(total));
        assert(l.stop_dist[0] == 0);
        for (1..l.len) |i| assert(l.stop_dist[i] > l.stop_dist[i - 1]);
        assert(l.stop_dist[l.len - 1] == total);
    }

    /// Where a train arriving at stop `i` while moving in `dir` halts: short of the station,
    /// but never more than halfway back along the leg it came on.
    pub fn platform(l: *const Line, i: usize, dir: i8) f32 {
        assert(i < l.len);
        assert(dir == 1 or dir == -1);
        const prev = @as(isize, @intCast(i)) - dir;
        const leg = if (prev >= 0 and prev < l.len)
            @abs(l.stop_dist[i] - l.stop_dist[@intCast(prev)])
        else
            0;
        const dist = l.stop_dist[i] - @as(f32, @floatFromInt(dir)) * @min(platform_gap, leg / 2);
        // Every platform lies on the route, so trains never leave it.
        assert(dist >= 0);
        assert(dist <= l.stop_dist[l.len - 1]);
        return dist;
    }
};

pub const Train = struct {
    riders: Passengers(train_capacity) = .{},
    wagon: Economy.Wagon = .empty,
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
    /// Its running cost, and whether it waits at an end for the balance to cover it.
    cost: operating.Cost = .{},

    fn advance(train: *Train, line: *const Line) void {
        assert(train.moving);
        const target = line.platform(train.stop, train.dir);
        const duration = @abs(target - train.from) / train_speed + ramp_time;
        const progress = std.math.clamp(train.timer / duration, 0, 1);
        const eased = progress * progress * (3 - 2 * progress);
        train.dist = train.from + (target - train.from) * eased;
        if (progress < 1) return;

        train.moving = false;
        train.timer = 0;
        train.board_timer = 0;
        if (train.stop == line.len - 1) train.dir = -1;
        if (train.stop == 0) train.dir = 1;
    }

    /// The train stands at or heads for a stop of `line`, at a finite place on its route.
    fn assertOn(t: *const Train, line: *const Line) void {
        assert(t.stop < line.len);
        assert(t.dir == 1 or t.dir == -1);
        const total = line.stop_dist[line.len - 1];
        assert(std.math.isFinite(t.dist));
        assert(t.dist >= 0);
        assert(t.dist <= total);
        if (t.moving) {
            // It left the stop behind it, which is on the line too.
            const came = @as(isize, @intCast(t.stop)) - t.dir;
            assert(came >= 0);
            assert(came < line.len);
            assert(std.math.isFinite(t.from));
            assert(t.from >= 0);
            assert(t.from <= total);
        } else {
            // A train stopped at an end leaves away from it.
            if (t.stop == 0) assert(t.dir == 1);
            if (t.stop == line.len - 1) assert(t.dir == -1);
        }
    }
};

/// One line and the trains that run on it.
pub const Service = struct {
    line: ?Line = null,
    trains: [max_trains]Train = undefined,
    train_count: usize = 0,

    pub fn trainSlice(s: *const Service) []const Train {
        return s.trains[0..s.train_count];
    }

    /// Trains not parked for their running cost. Parked trains stay owned and on the line.
    pub fn runningCount(s: *const Service) usize {
        var running: usize = 0;
        for (s.trainSlice()) |*t| running += @intFromBool(!t.cost.parked());
        assert(running <= s.train_count);
        return running;
    }

    fn assertValid(s: *const Service) void {
        assert(s.train_count <= max_trains);
        if (s.line) |*line| {
            line.assertValid();
            for (s.trainSlice()) |*t| t.assertOn(line);
        } else {
            // Removing a line removes its trains.
            assert(s.train_count == 0);
        }
    }
};

pub const World = struct {
    seed: u64,
    terrain: Terrain,
    stations: [max_stations]Station = undefined,
    station_count: usize = 0,
    /// Stations never move after generation, so their surrounding blocks stay valid.
    town: Town = .{},
    services: [max_services]Service = @splat(.{}),
    /// The service the player's line and train controls act on.
    selected: usize = 0,
    rng: std.Random.DefaultPrng,
    industry: Economy = .{},
    balance: u64 = starting_budget,
    delivered: u32 = 0,
    /// Passengers who gave up because their station was full or their train was removed.
    missed: u32 = 0,
    /// Simulated seconds since the game began. An f32 sum stops gaining small frame steps
    /// within hours: at 144 frames per second its rounding loses about 21 seconds an hour.
    /// Frame steps and other short durations stay f32 and widen exactly when added.
    elapsed: f64 = 0,

    /// Writes a new game into `w`, replacing all of its previous state. The world is too large
    /// to return by value without a temporary copy, so it is always built in place.
    pub fn init(w: *World, seed: u64) void {
        w.initBounded(seed, regions_max);
    }

    /// Like `init`, but uses the fallback map after `region_count_max` generated regions.
    /// The same seed and bound always give the same world.
    pub fn initBounded(w: *World, seed: u64, region_count_max: u32) void {
        assert(region_count_max <= regions_max);
        if (!w.initGenerated(seed, region_count_max)) w.initFallback(seed);
        assert(w.seed == seed);
        assert(w.station_count == max_stations);
        w.town.layout(seed, w.stationSlice());
    }

    /// Returns false, leaving `w` partly written, when no region within the bound fits.
    fn initGenerated(w: *World, seed: u64, region_count_max: u32) bool {
        var generator = std.Random.DefaultPrng.init(seed);
        const random = generator.random();
        for (0..region_count_max) |_| {
            // Reset every field so stops from a discarded region cannot leak into this one.
            w.* = .{ .seed = seed, .terrain = .generate(random), .rng = .init(seed) };
            // Try different starting points before discarding a region with a tight shoreline.
            for (0..6) |_| {
                if (w.placeStations(random)) return true;
            }
        }
        return false;
    }

    /// A dry region without rivers or hills and with fixed stops, so a seed whose regions
    /// keep failing still starts a playable game. The seed still sets riders and scenery.
    fn initFallback(w: *World, seed: u64) void {
        w.* = .{
            .seed = seed,
            .terrain = .{ .water = @splat(false) },
            .rng = .init(seed),
        };
        for (fallback_positions, station_shapes, 0..) |pos, shape, index| {
            assert(finite(pos));
            assert(w.terrain.onLand(pos, 90));
            w.stations[index] = .{
                .pos = pos,
                .shape = shape,
                .regional = index >= 5,
                .spawn_timer = 0.8 + w.rng.random().float(f32) * 1.5,
            };
        }
        w.station_count = max_stations;
    }

    fn placeStations(w: *World, random: std.Random) bool {
        const shapes = station_shapes;
        // Grow the suggested freight line first, keeping each of its three legs within 400 units.
        const order = [max_stations]usize{ 0, 3, 4, 1, 2, 5, 6, 7, 8, 9, 10, 11, 12, 13 };
        for (order, 0..) |index, n| {
            const regional = n >= 5;
            const inset: f32 = if (shapes[index] == .factory) 190 else 125;
            const lo: Vec2 = if (regional) world_min + splat(200) else .{ inset, 185 };
            const hi: Vec2 = if (regional)
                world_min + world_size - splat(200)
            else
                .{ 1280 - inset, 580 };
            var best: f32 = if (regional) 380 else 260;
            var chosen: ?Vec2 = null;
            candidate: for (0..100) |_| {
                const p = Terrain.point(random, lo, hi);
                // Leave the upper right clear for the developer panel at both camera presets.
                if (regional) {
                    if (p[0] > -100 and p[0] < 1380 and p[1] > -50 and p[1] < 780) continue;
                    if (p[0] > 1780 and p[1] < -160) continue;
                } else if (p[0] + inset > 1020 and p[1] < 315) continue;
                if (n > 0 and n < 4) {
                    const previous = w.stations[order[n - 1]].pos;
                    if (Route.octilinear(previous, p).totalLength() > 400) continue;
                }
                var nearest = std.math.inf(f32);
                for (order[0..n]) |i| {
                    const gap = @abs(w.stations[i].pos - p);
                    // Workplaces have wide production boards above their stops.
                    if (!regional and gap[0] < 310 and gap[1] < 195) continue :candidate;
                    nearest = @min(nearest, length(gap));
                }
                if (nearest < best or !w.terrain.onLand(p, 90)) continue;
                chosen = p;
                if (!regional) break;
                // Spread outlying cities across the remaining dry land.
                best = nearest;
            }
            w.stations[index] = .{
                .pos = chosen orelse return false,
                .shape = shapes[index],
                .regional = regional,
                .spawn_timer = 0.8 + w.rng.random().float(f32) * 1.5,
            };
        }
        w.station_count = shapes.len;
        return true;
    }

    pub fn stationSlice(w: *World) []Station {
        return w.stations[0..w.station_count];
    }

    /// Pick the closest station when finger targets overlap at low zoom.
    pub fn stationAt(w: *World, p: Vec2, radius: f32) ?usize {
        var closest: ?usize = null;
        var best = radius;
        for (w.stationSlice(), 0..) |s, i| {
            const distance = length(s.pos - p);
            if (distance <= best) {
                closest = i;
                best = distance;
            }
        }
        return closest;
    }

    /// Whether dragging between `a` and `b` builds track on the selected service: it opens
    /// a line, or extends its line from an end to a station not on it. Two open lines always
    /// share exactly one station.
    pub fn canConnect(w: *const World, a: usize, b: usize) bool {
        return network.canConnect(w, a, b);
    }

    pub fn addBudget(w: *World) void {
        w.balance += 1000;
    }

    /// The octilinear leg's length times the track rate, rounded up. It is measured from
    /// the straight and diagonal parts in f64 rather than by summing the drawn f32 segments,
    /// whose rounding depends on the direction and can push a whole length past the next unit.
    pub fn trackCost(w: *const World, a: usize, b: usize) u64 {
        assert(a < w.station_count);
        assert(b < w.station_count);
        const pos_a = w.stations[a].pos;
        const pos_b = w.stations[b].pos;
        const dx = @abs(@as(f64, pos_a[0]) - @as(f64, pos_b[0]));
        const dy = @abs(@as(f64, pos_a[1]) - @as(f64, pos_b[1]));
        const diagonal = @min(dx, dy);
        const straight = @max(dx, dy) - diagonal;
        const leg = straight + diagonal * std.math.sqrt2;
        assert(std.math.isFinite(leg));
        return @intFromFloat(@ceil(leg * track_rate));
    }

    pub fn connectionCost(w: *const World, a: usize, b: usize) u64 {
        const track = w.trackCost(a, b);
        return if (w.services[w.selected].line == null) track + train_price else track;
    }

    /// Opens the selected service's line from `a` to `b` with a train at `a`, or extends
    /// the line from one of its ends to a new station.
    pub fn connect(w: *World, a: usize, b: usize) bool {
        if (!w.canConnect(a, b)) return false;
        const cost = w.connectionCost(a, b);
        if (w.balance < cost) return false;
        const stations = w.stations[0..w.station_count];
        const s = &w.services[w.selected];
        if (s.line == null) {
            w.spend(b, cost);
            var line: Line = .{ .len = 2 };
            line.stops[0] = a;
            line.stops[1] = b;
            line.rebuild(stations);
            s.line = line;
            // As if it had arrived from the far end and turned around.
            s.trains[0] = .{ .dist = line.platform(0, -1) };
            s.train_count = 1;
            s.assertValid();
            return true;
        }

        const line = &s.line.?;
        const end = if (line.has(a)) a else b;
        const new = if (end == a) b else a;
        w.spend(new, cost);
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
            for (s.trains[0..s.train_count]) |*t| {
                t.stop += 1;
                t.dist += shift;
                t.from += shift;
            }
        }
        s.assertValid();
        return true;
    }

    /// Removes the selected service's line; passengers on board are lost.
    pub fn disconnect(w: *World) void {
        const s = &w.services[w.selected];
        if (s.line == null) return;
        for (s.trainSlice()) |t| w.missed += @intCast(t.riders.len);
        s.train_count = 0;
        s.line = null;
        s.assertValid();
        w.dropStrandedTransfers();
    }

    /// Call after any edit that can shrink reach, including retiring a line's last train.
    /// Riders changing lines at a mine or factory whose town is cut off give up at once:
    /// no rider spawns there to push them out as at a town, so they would fill the queue
    /// for good. The rest keep their order.
    pub fn dropStrandedTransfers(w: *World) void {
        for (w.stations[0..w.station_count], 0..) |*station, index| {
            if (station.shape.city()) continue;
            const stranded = w.reach(index).complement();
            for (0..station_capacity) |_| {
                if (station.waiting.takeAny(stranded) == null) break;
                w.missed += 1;
            } else assert(station.waiting.len == 0);
            for (station.waiting.slice()) |dest| assert(!stranded.contains(dest));
        }
    }

    /// Adds a train to the selected line, up to `max_trains`. It waits at whichever platform,
    /// in whichever direction, is furthest around the round trip from the trains already running.
    pub fn addTrain(w: *World) bool {
        const s = &w.services[w.selected];
        const line = &(s.line orelse return false);
        if (s.train_count == max_trains or w.balance < train_price) return false;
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
            for (s.trainSlice()) |*t| {
                const d = @abs(cyclePosition(line, &c) - cyclePosition(line, t));
                gap = @min(gap, @min(d, round_trip - d));
            }
            if (gap > best_gap) {
                best = c;
                best_gap = gap;
            }
        };
        // Every line has a platform to leave from, so some candidate won.
        assert(best_gap >= 0);
        assert(s.train_count < max_trains);
        w.spend(line.stops[best.stop], train_price);
        s.trains[s.train_count] = best;
        s.train_count += 1;
        s.assertValid();
        return true;
    }

    /// Trains on the selected service.
    pub fn trainSlice(w: *const World) []const Train {
        return w.services[w.selected].trainSlice();
    }

    pub fn trainPose(w: *const World, i: usize) ?Route.Sample {
        const s = &w.services[w.selected];
        const line = s.line orelse return null;
        if (i >= s.train_count) return null;
        return line.route.sample(s.trains[i].dist);
    }

    pub fn update(w: *World, dt: f32) void {
        assert(std.math.isFinite(dt));
        assert(dt >= 0);
        assert(w.selected < max_services);
        // Pairs with the checks where lines and trains change, including outside this file.
        for (&w.services) |*service| service.assertValid();
        w.elapsed += dt;
        w.industry.update(dt);
        for (0..w.station_count) |i| {
            const s = &w.stations[i];
            if (!s.shape.city()) continue;
            // A town sends riders only while a train calls there, and dims while none does.
            // Track without trains keeps its queue but carries nobody.
            const connected = network.boards(w, i);
            s.light.updateConnection(connected, dt);
            if (!connected) continue;
            s.spawn_timer -= dt;
            if (s.spawn_timer <= 0) {
                w.spawn(i);
                s.spawn_timer += s.light.spawnDelay(w.rng.random().float(f32));
            }
        }
        for (&w.services, 0..) |*service, index| {
            if (service.line == null) continue;
            for (0..service.train_count) |i| {
                w.updateTrain(.{ .service = index, .train = i }, dt);
            }
        }
    }

    /// Whether a line's track stops at `station`, with or without trains.
    pub fn served(w: *const World, station: usize) bool {
        for (&w.services) |*service| {
            if (service.line) |*line| if (line.has(station)) return true;
        }
        return false;
    }

    /// Town shapes a rider starting at `station` can reach by train, changing lines if needed.
    pub fn reach(w: *const World, station: usize) std.EnumSet(Shape) {
        return network.reach(w, station);
    }

    /// A new rider wants one of the towns they can reach, each shape equally often.
    fn spawn(w: *World, i: usize) void {
        const s = &w.stations[i];
        const reachable = w.reach(i);
        const n = reachable.count();
        if (n == 0) return;
        if (s.waiting.full()) {
            w.missed += 1;
            s.light.turnAway();
            // A rider whose town the line no longer reaches gives up their place first.
            if (s.waiting.takeAny(reachable.complement()) == null) return;
        }
        var pick = indexBelow(w.rng.random(), n);
        var shapes = reachable.iterator();
        while (shapes.next()) |shape| : (pick -= 1) {
            if (pick > 0) continue;
            s.waiting.push(shape);
            return;
        }
    }

    /// How far a train is around the line's round trip: out along the route, then back.
    pub fn cyclePosition(line: *const Line, t: *const Train) f32 {
        const len = line.route.totalLength();
        return if (t.dir > 0) t.dist else 2 * len - t.dist;
    }

    /// At either end of the line, a train waits until the train ahead of it on the round trip
    /// has a fair share of the trip's lead, so trains spread out instead of bunching. Only
    /// running trains share the trip, so a parked train neither holds others up nor narrows
    /// the gap they keep.
    fn holdsForHeadway(s: *const Service, own: usize) bool {
        const line = &s.line.?;
        const t = &s.trains[own];
        // Callers settle the running cost first, so this train is running.
        assert(!t.cost.parked());
        if (t.stop != 0 and t.stop != line.len - 1) return false;
        const running = s.runningCount();
        assert(running >= 1);
        const round_trip = 2 * line.route.totalLength();
        const fair_lead = round_trip * headway_share / @as(f32, @floatFromInt(running));
        for (s.trainSlice(), 0..) |*other, i| {
            if (i == own) continue;
            // A train waiting for its running cost holds nobody else up.
            if (other.cost.parked()) continue;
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
        while (k >= 0 and k < line.len) : (k += dir) {
            set.insert(w.stations[line.stops[@intCast(k)]].shape);
        }
        return set;
    }

    /// Callers check the balance first, so spending never overdraws it.
    pub fn spend(w: *World, station: usize, cost: u64) void {
        assert(station < w.station_count);
        assert(cost > 0);
        assert(cost <= w.balance);
        w.balance -= cost;
        w.record(&w.stations[station], -@as(i64, @intCast(cost)));
    }

    fn earn(w: *World, here: *Station, amount: u64) void {
        assert(amount > 0);
        w.balance += amount;
        w.record(here, @intCast(amount));
    }

    fn record(w: *const World, here: *Station, amount: i64) void {
        // Combine nearly simultaneous arrivals from different trains into one label.
        const recent = &here.transactions;
        const age = w.elapsed - recent[0].time;
        if (amount > 0 and recent[0].amount > 0 and age < board_interval * 0.75) {
            recent[0].amount += amount;
        } else {
            std.mem.copyBackwards(Transaction, recent[1..], recent[0 .. recent.len - 1]);
            recent[0] = .{ .amount = amount, .time = w.elapsed };
        }
    }

    fn transferFreight(
        w: *World,
        t: *Train,
        here: *Station,
        ahead: std.EnumSet(Shape),
    ) bool {
        const city_ahead = ahead.contains(.circle) or ahead.contains(.square) or
            ahead.contains(.triangle);
        // Unload before loading so this train can take the output of its own delivery.
        for (std.enums.values(Economy.Load)) |load| {
            if (!here.shape.accepts(load) or !t.wagon.contains(load)) continue;
            t.wagon.remove(load);
            if (load == .goods) {
                here.goods_received += 1;
                here.light.receiveCrate();
                w.earn(here, goods_price);
            } else {
                w.industry.receive(load);
                if (load == .miner or load == .maker) w.earn(here, fare);
            }
            return true;
        }
        for (std.enums.values(Economy.Load)) |load| {
            const ships = switch (load) {
                .miner => here.shape.city() and ahead.contains(.mine),
                .maker => here.shape.city() and ahead.contains(.factory),
                .ore => here.shape == .mine and ahead.contains(.factory),
                .goods => here.shape == .factory and city_ahead,
            };
            if (!ships or t.wagon.contains(load)) continue;
            var incoming: usize = 0;
            for (&w.services) |*service| {
                for (service.trainSlice()) |*other| {
                    incoming += @intFromBool(other.wagon.contains(load));
                }
            }
            // A train takes only stock that is ready. It never holds for a shift in progress.
            if (!w.industry.dispatch(load, incoming)) continue;
            t.wagon.insert(load);
            return true;
        }
        return false;
    }

    fn updateTrain(w: *World, index: struct { service: usize, train: usize }, dt: f32) void {
        const service = &w.services[index.service];
        const line = &service.line.?;
        const train = &service.trains[index.train];
        defer train.assertOn(line);
        train.timer += dt;
        train.cost.tick(dt, &w.balance);
        if (train.moving) return train.advance(line);
        // A train waiting for its running cost keeps its riders and wagon but takes on no
        // passengers or freight until it is paid. It then boards afresh before leaving.
        if (train.cost.parked()) return;

        train.board_timer += dt;
        if (!w.boardingDone(index.service, train)) return;
        if (train.timer < min_dwell) return;
        // Mark unpaid trains before checking headway so they don't hold up others.
        if (!train.cost.canDepart(train.stop, line.len)) return;
        if (holdsForHeadway(service, index.train)) return;
        train.moving = true;
        train.from = train.dist;
        train.stop = @intCast(@as(isize, @intCast(train.stop)) + train.dir);
        train.timer = 0;
    }

    /// Only an interval with no boarding or unloading permits departure.
    fn boardingDone(w: *World, service_index: usize, train: *Train) bool {
        assert(!train.moving);
        if (train.board_timer < board_interval) return false;
        const service = &w.services[service_index];
        const line = &service.line.?;
        const station = line.stops[train.stop];
        const here = &w.stations[station];
        const ahead = w.shapesAhead(line, train.stop, train.dir);
        // Nobody changes onto a line without trains.
        const other_line = network.carrier(w, 1 - service_index);
        const plan = transfers.Plan.init(w.stationSlice(), line, other_line, train, ahead);
        var unreachable_shapes = w.reach(station).complement();
        unreachable_shapes.remove(here.shape);
        while (train.board_timer >= board_interval) {
            train.board_timer -= board_interval;
            if (train.riders.take(here.shape)) {
                w.delivered += 1;
                here.light.arrive();
                w.earn(here, fare);
            } else if (plan.change(train, here)) {
                // Changing lines: the rider waits here for the other line's train.
                continue;
            } else if (train.riders.takeAny(unreachable_shapes) != null) {
                // Their town left the line while they rode, so they get off and give up.
                w.missed += 1;
            } else if (w.transferFreight(train, here, ahead)) {
                continue;
            } else if (train.riders.full()) {
                return true;
            } else if (here.waiting.takeAny(plan.board)) |dest| {
                train.riders.push(dest);
            } else {
                return true;
            }
        }
        return false;
    }
};

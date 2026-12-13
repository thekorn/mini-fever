const std = @import("std");
const c = std.c;
const World = @import("sim.zig").World;
const Music = @import("Music.zig");

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;
const template = "/tmp/mini-fever.XXXXXX";

pub const State = struct {
    playing: bool,
    paused: bool,
    volume: c_int,
    muted: bool,
    balance: u64,
    stops: usize,
    trains: usize,
    waiting: usize,
    delivered: u32,
    missed: u32,

    pub fn capture(world: *World, paused: bool, playing: bool, music: Music) State {
        var waiting: usize = 0;
        for (world.stationSlice()) |station| waiting += station.waiting.len;
        var stops: usize = 0;
        var trains: usize = 0;
        for (&world.services) |*service| {
            if (service.line) |*line| stops += line.len;
            trains += service.train_count;
        }
        return .{
            .playing = playing,
            .paused = paused,
            .volume = music.volume,
            .muted = music.muted,
            .balance = world.balance,
            .stops = stops,
            .trains = trains,
            .waiting = waiting,
            .delivered = world.delivered,
            .missed = world.missed,
        };
    }
};

pub const Action = enum { start, pause, @"resume", add_budget, set_volume, mute, unmute, quit };

pub fn command(line: []const u8, world: *World, paused: *bool, playing: *bool, music: *Music) !Action {
    var storage: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&storage);
    const request = std.json.parseFromSliceLeaky(std.json.Value, scratch.allocator(), line, .{}) catch return error.InvalidRequest;
    if (request != .object) return error.InvalidRequest;
    const name = request.object.get("command") orelse return error.InvalidRequest;
    if (name != .string) return error.InvalidRequest;
    const action = std.meta.stringToEnum(Action, name.string) orelse return error.UnknownCommand;
    const fields: usize = if (action == .set_volume) 2 else 1;
    if (request.object.count() != fields) return error.InvalidRequest;
    switch (action) {
        .set_volume => {
            const value = request.object.get("value") orelse return error.InvalidRequest;
            if (value != .integer or value.integer < 0 or value.integer > 100) return error.InvalidRequest;
            music.volume = @intCast(value.integer);
        },
        .mute, .unmute => music.muted = action == .mute,
        .start => playing.* = true,
        // The game loop exits after this frame flushes the reply.
        .quit => {},
        .pause, .@"resume" => {
            if (!playing.*) return error.StartGameFirst;
            paused.* = action == .pause;
        },
        .add_budget => {
            if (!playing.*) return error.StartGameFirst;
            world.addBudget();
        },
    }
    return action;
}

pub const Server = struct {
    dir: [template.len:0]u8 = template.*,
    addr: c.sockaddr.un = .{ .path = @splat(0) },
    listener: c_int,
    client: ?Client = null,

    pub fn init() !Server {
        var server: Server = .{ .listener = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0) };
        if (server.listener < 0) return error.SocketFailed;
        errdefer _ = c.close(server.listener);
        const flags: c_int = @bitCast(c.O{ .NONBLOCK = true });
        if (c.fcntl(server.listener, c.F.SETFL, flags) < 0) return error.NonblockingFailed;
        // A fresh mode-0700 directory avoids collisions and stale socket removal.
        _ = mkdtemp(&server.dir) orelse return error.PrivateDirectoryFailed;
        errdefer _ = c.rmdir(&server.dir);
        const path = try std.mem.printSentinel(&server.addr.path, "{s}/debug.sock", .{server.dir}, 0);
        if (c.bind(server.listener, @ptrCast(&server.addr), @sizeOf(c.sockaddr.un)) != 0) return error.BindFailed;
        errdefer _ = c.unlink(path.ptr);
        if (c.listen(server.listener, 1) != 0) return error.ListenFailed;
        std.debug.print("Debug socket: {s}\n", .{path});
        return server;
    }

    pub fn deinit(self: *Server) void {
        if (self.client) |client| _ = c.close(client.fd);
        _ = c.close(self.listener);
        _ = c.unlink(@ptrCast(&self.addr.path));
        _ = c.rmdir(&self.dir);
    }

    /// Returns true once a client has requested quit, even if it hung up right after.
    pub fn poll(self: *Server, world: *World, paused: *bool, playing: *bool, music: *Music) bool {
        const fd = c.accept(self.listener, null, null);
        if (fd >= 0) {
            if (self.client) |old| _ = c.close(old.fd);
            self.client = .{ .fd = fd };
        }
        const client = &(self.client orelse return false);
        client.tick(world, paused, playing, music) catch {
            const quit = client.quit;
            _ = c.close(client.fd);
            self.client = null;
            return quit;
        };
        return client.quit;
    }
};

const Client = struct {
    fd: c_int,
    previous: ?State = null,
    input: [512]u8 = undefined,
    used: usize = 0,
    output: [8192]u8 = undefined,
    pending: usize = 0,
    quit: bool = false,

    fn queue(self: *Client, message: anytype) !void {
        var writer = std.Io.Writer.fixed(self.output[self.pending..]);
        try std.json.Stringify.value(message, .{}, &writer);
        try writer.writeByte('\n');
        self.pending += writer.end;
    }

    fn observe(self: *Client, world: *World, paused: bool, playing: bool, music: Music) !void {
        const state = State.capture(world, paused, playing, music);
        if (self.previous) |old| {
            inline for (@typeInfo(State).@"struct".field_names) |name| {
                if (@field(old, name) != @field(state, name)) {
                    try self.queue(.{ .event = name, .value = @field(state, name), .seconds = world.elapsed });
                }
            }
        } else try self.queue(.{ .state = state, .seconds = world.elapsed });
        self.previous = state;
    }

    // At most one command and one send per frame. A full queue drops the peer.
    fn tick(self: *Client, world: *World, paused: *bool, playing: *bool, music: *Music) !void {
        try self.observe(world, paused.*, playing.*, music.*);
        if (std.mem.findScalar(u8, self.input[0..self.used], '\n') == null) {
            if (self.used == self.input.len) return error.LineTooLong;
            const space = self.input[self.used..];
            const n = c.recv(self.fd, space.ptr, space.len, c.MSG.DONTWAIT);
            if (n == 0 and self.pending == 0) return error.Disconnected;
            if (n < 0 and c.errno(n) != .AGAIN) return error.ReadFailed;
            if (n > 0) self.used += @intCast(n);
        }
        if (std.mem.findScalar(u8, self.input[0..self.used], '\n')) |end| {
            if (command(self.input[0..end], world, paused, playing, music)) |action| {
                self.quit = action == .quit;
                try self.queue(.{ .ok = action });
                try self.observe(world, paused.*, playing.*, music.*);
            } else |err| try self.queue(.{ .@"error" = @errorName(err) });
            @memmove(self.input[0 .. self.used - end - 1], self.input[end + 1 .. self.used]);
            self.used -= end + 1;
        }
        if (self.pending == 0) return;
        const sent = c.send(self.fd, &self.output, self.pending, c.MSG.DONTWAIT | c.MSG.NOSIGNAL);
        if (sent < 0 and c.errno(sent) == .AGAIN) return;
        if (sent <= 0) return error.WriteFailed;
        const rest = self.output[@intCast(sent)..self.pending];
        @memmove(self.output[0..rest.len], rest);
        self.pending = rest.len;
    }
};

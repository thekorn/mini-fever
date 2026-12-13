const std = @import("std");
const c = std.c;
const World = @import("sim.zig").World;
const Music = @import("Music.zig");
const debug_server = @import("debug_server.zig");
const Action = debug_server.Action;
const State = debug_server.State;
const Server = debug_server.Server;

/// The game state shared by successive debug commands and polls.
const Game = struct {
    world: World,
    paused: bool,
    playing: bool,
    music: Music = .{},

    fn init(game: *Game, options: struct { paused: bool, playing: bool }) void {
        game.* = .{ .world = undefined, .paused = options.paused, .playing = options.playing };
        game.world.init(42);
    }

    fn command(self: *Game, line: []const u8) !Action {
        return debug_server.command(line, &self.world, &self.paused, &self.playing, &self.music);
    }

    fn poll(self: *Game, server: *Server) bool {
        return server.poll(&self.world, &self.paused, &self.playing, &self.music);
    }
};

fn connect(server: *Server) !c_int {
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    try std.testing.expect(fd >= 0);
    errdefer _ = c.close(fd);
    const addr_size = @sizeOf(c.sockaddr.un);
    try std.testing.expectEqual(0, c.connect(fd, @ptrCast(&server.addr), addr_size));
    return fd;
}

fn sendAll(fd: c_int, bytes: []const u8) !void {
    const sent = c.send(fd, bytes.ptr, bytes.len, c.MSG.NOSIGNAL);
    try std.testing.expectEqual(@as(isize, @intCast(bytes.len)), sent);
}

/// Connects a peer that never reads and changes the balance every frame until the server's
/// socket is full and output stays queued, as a stuck debug client would cause.
fn connectBackedUp(server: *Server, game: *Game) !c_int {
    const fd = try connect(server);
    errdefer _ = c.close(fd);
    try std.testing.expect(!game.poll(server));
    const send_buffer_size: c_int = 4096;
    const client = &server.client.?;
    try std.testing.expectEqual(0, c.setsockopt(
        client.fd,
        c.SOL.SOCKET,
        c.SO.SNDBUF,
        &send_buffer_size,
        @sizeOf(c_int),
    ));
    const frames_max = 4096;
    for (0..frames_max) |_| {
        if (client.pending > 0) break;
        game.world.balance += 1;
        try std.testing.expect(!game.poll(server));
    } else return error.SocketNeverFilled;
    return fd;
}

test "debug commands respect Start Game, reject extra fields and top up while paused" {
    var game: Game = undefined;
    game.init(.{ .paused = true, .playing = false });
    const initial = game.world.balance;
    const play = "{\"command\":\"resume\"}";
    try std.testing.expectError(error.StartGameFirst, game.command(play));
    const seeded = "{\"command\":\"start\",\"seed\":1}";
    try std.testing.expectError(error.InvalidRequest, game.command(seeded));
    try std.testing.expect(!game.playing);
    try std.testing.expectEqual(Action.start, try game.command("{\"command\":\"start\"}"));
    try std.testing.expect(game.playing);
    const amount = "{\"command\":\"add_budget\",\"amount\":99}";
    try std.testing.expectError(error.InvalidRequest, game.command(amount));
    const top_up = "{\"command\":\"add_budget\"}";
    try std.testing.expectEqual(Action.add_budget, try game.command(top_up));
    try std.testing.expectEqual(initial + 1000, game.world.balance);
    try std.testing.expect(game.paused);
    try std.testing.expectEqual(Action.@"resume", try game.command(play));
    try std.testing.expect(!game.paused);
}

test "music commands work on the title screen and preserve volume while muted" {
    var game: Game = undefined;
    game.init(.{ .paused = false, .playing = false });
    const mute_value = "{\"command\":\"mute\",\"value\":null}";
    try std.testing.expectError(error.InvalidRequest, game.command(mute_value));
    _ = try game.command("{\"command\":\"mute\"}");
    _ = try game.command("{\"command\":\"set_volume\",\"value\":37}");
    try std.testing.expectEqual(0, game.music.gain());
    const snapshot = State.capture(&game.world, game.paused, true, game.music);
    try std.testing.expect(snapshot.muted);
    try std.testing.expectEqual(37, snapshot.volume);
    inline for (.{ "-1", "101", "2.5", "true", "\"42\"" }) |bad| {
        const line = "{\"command\":\"set_volume\",\"value\":" ++ bad ++ "}";
        try std.testing.expectError(error.InvalidRequest, game.command(line));
    }
    _ = try game.command("{\"command\":\"unmute\"}");
    try std.testing.expectEqual(37, game.music.gain());
}

test "closing the debug server removes its socket and private directory" {
    var server = try Server.init();
    server.deinit();
    try std.testing.expectEqual(.NOENT, c.errno(c.access(@ptrCast(&server.addr.path), 0)));
    try std.testing.expectEqual(.NOENT, c.errno(c.access(&server.dir, 0)));
}

test "debug stream sends a snapshot before applying a split command" {
    var server = try Server.init();
    defer server.deinit();
    const fd = try connect(&server);
    defer _ = c.close(fd);
    var game: Game = undefined;
    game.init(.{ .paused = false, .playing = true });
    const parts = [_][]const u8{ "{\"command\":\"pa", "use\"}\n" };
    const prefixes = [_][]const u8{
        "{\"state\":",
        "{\"ok\":\"pause\"}\n{\"event\":\"paused\",\"value\":true",
    };
    for (parts, prefixes, 0..) |part, prefix, i| {
        try sendAll(fd, part);
        try std.testing.expect(!game.poll(&server));
        try std.testing.expectEqual(i == 1, game.paused);
        var buf: [1024]u8 = undefined;
        const n = c.recv(fd, &buf, buf.len, c.MSG.DONTWAIT);
        try std.testing.expect(n > 0);
        try std.testing.expect(std.mem.startsWith(u8, buf[0..@intCast(n)], prefix));
    }
}

test "quit works on the title screen, replies and survives the client hanging up" {
    var game: Game = undefined;
    game.init(.{ .paused = false, .playing = false });
    const quit = "{\"command\":\"quit\"}\n";
    for ([_]bool{ false, true }) |hang_up| {
        var server = try Server.init();
        defer server.deinit();
        var fd = try connect(&server);
        defer if (fd >= 0) {
            _ = c.close(fd);
        };
        try std.testing.expect(!game.poll(&server));
        try sendAll(fd, quit);
        if (hang_up) {
            _ = c.close(fd);
            fd = -1;
        }
        try std.testing.expect(game.poll(&server));
        if (hang_up) continue;
        var buf: [1024]u8 = undefined;
        const n = c.recv(fd, &buf, buf.len, c.MSG.DONTWAIT);
        try std.testing.expect(n > 0);
        const reply = "{\"ok\":\"quit\"}\n";
        try std.testing.expect(std.mem.find(u8, buf[0..@intCast(n)], reply) != null);
    }
    try std.testing.expect(!game.playing);
}

// A peer with a full socket asks to quit, then sends another command. The game must keep
// running until the queued reply reaches the peer, and the later command must not apply.
test "quit waits until its queued reply is sent and ignores later commands" {
    var server = try Server.init();
    defer server.deinit();
    var game: Game = undefined;
    game.init(.{ .paused = false, .playing = true });
    const fd = try connectBackedUp(&server, &game);
    defer _ = c.close(fd);
    try sendAll(fd, "{\"command\":\"quit\"}\n{\"command\":\"pause\"}\n");
    try std.testing.expect(!game.poll(&server));
    try std.testing.expect(server.client.?.pending > 0);

    var received: [65536]u8 = undefined;
    var received_size: usize = 0;
    var quit = false;
    for (0..Server.quit_frames_max) |_| {
        const space = received[received_size..];
        try std.testing.expect(space.len > 0);
        const n = c.recv(fd, space.ptr, space.len, c.MSG.DONTWAIT);
        if (n > 0) received_size += @intCast(n);
        quit = game.poll(&server);
        if (quit) break;
    }
    try std.testing.expect(quit);
    try std.testing.expect(server.client.?.pending == 0);
    while (received_size < received.len) {
        const space = received[received_size..];
        const n = c.recv(fd, space.ptr, space.len, c.MSG.DONTWAIT);
        if (n < 0 and c.errno(n) == .AGAIN) break;
        try std.testing.expect(n > 0);
        received_size += @intCast(n);
    }
    const stream = received[0..received_size];
    try std.testing.expect(std.mem.endsWith(u8, stream, "{\"ok\":\"quit\"}\n"));
    try std.testing.expect(std.mem.find(u8, stream, "\"ok\":\"pause\"") == null);
    try std.testing.expect(!game.paused);
    // A new peer cannot take over and undo quit either.
    const late = try connect(&server);
    defer _ = c.close(late);
    try sendAll(late, "{\"command\":\"pause\"}\n");
    try std.testing.expect(game.poll(&server));
    try std.testing.expect(!game.paused);
}

// Quit must end the game within a fixed number of frames that never block, even when the peer
// never reads its reply or disconnects before it is sent.
test "quit ends within a bounded number of frames for a stuck or vanished peer" {
    for ([_]bool{ false, true }) |hang_up| {
        var server = try Server.init();
        defer server.deinit();
        var game: Game = undefined;
        game.init(.{ .paused = false, .playing = true });
        var fd = try connectBackedUp(&server, &game);
        defer if (fd >= 0) {
            _ = c.close(fd);
        };
        try sendAll(fd, "{\"command\":\"quit\"}\n");
        try std.testing.expect(!game.poll(&server));
        if (hang_up) {
            _ = c.close(fd);
            fd = -1;
        }
        var frames: u32 = 1;
        while (!game.poll(&server)) : (frames += 1) {
            try std.testing.expect(frames <= Server.quit_frames_max);
        }
        if (hang_up) {
            try std.testing.expectEqual(1, frames);
            try std.testing.expect(server.client == null);
        } else {
            try std.testing.expectEqual(Server.quit_frames_max, frames);
            try std.testing.expect(server.client.?.pending > 0);
        }
    }
}

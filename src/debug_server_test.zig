const std = @import("std");
const c = std.c;
const World = @import("sim.zig").World;
const Music = @import("Music.zig");
const debug_server = @import("debug_server.zig");
const Action = debug_server.Action;
const State = debug_server.State;
const Server = debug_server.Server;
const command = debug_server.command;

test "debug commands respect Start Game, reject extra fields and top up while paused" {
    var world = World.init(42);
    const initial = world.balance;
    var paused = true;
    var playing = false;
    var music = Music{};
    const play = "{\"command\":\"resume\"}";
    try std.testing.expectError(error.StartGameFirst, command(play, &world, &paused, &playing, &music));
    try std.testing.expectError(error.InvalidRequest, command("{\"command\":\"start\",\"seed\":1}", &world, &paused, &playing, &music));
    try std.testing.expect(!playing);
    try std.testing.expectEqual(Action.start, try command("{\"command\":\"start\"}", &world, &paused, &playing, &music));
    try std.testing.expect(playing);
    try std.testing.expectError(error.InvalidRequest, command("{\"command\":\"add_budget\",\"amount\":99}", &world, &paused, &playing, &music));
    try std.testing.expectEqual(Action.add_budget, try command("{\"command\":\"add_budget\"}", &world, &paused, &playing, &music));
    try std.testing.expectEqual(initial + 1000, world.balance);
    try std.testing.expect(paused);
    try std.testing.expectEqual(Action.@"resume", try command(play, &world, &paused, &playing, &music));
    try std.testing.expect(!paused);
}

test "music commands work on the title screen and preserve volume while muted" {
    var world = World.init(42);
    var paused = false;
    var playing = false;
    var music = Music{};
    try std.testing.expectError(error.InvalidRequest, command("{\"command\":\"mute\",\"value\":null}", &world, &paused, &playing, &music));
    _ = try command("{\"command\":\"mute\"}", &world, &paused, &playing, &music);
    _ = try command("{\"command\":\"set_volume\",\"value\":37}", &world, &paused, &playing, &music);
    try std.testing.expectEqual(0, music.gain());
    const snapshot = State.capture(&world, paused, true, music);
    try std.testing.expect(snapshot.muted);
    try std.testing.expectEqual(37, snapshot.volume);
    inline for (.{ "-1", "101", "2.5", "true", "\"42\"" }) |bad| {
        try std.testing.expectError(error.InvalidRequest, command("{\"command\":\"set_volume\",\"value\":" ++ bad ++ "}", &world, &paused, &playing, &music));
    }
    _ = try command("{\"command\":\"unmute\"}", &world, &paused, &playing, &music);
    try std.testing.expectEqual(37, music.gain());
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
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    try std.testing.expect(fd >= 0);
    defer _ = c.close(fd);
    try std.testing.expectEqual(0, c.connect(fd, @ptrCast(&server.addr), @sizeOf(c.sockaddr.un)));
    var world = World.init(42);
    var paused = false;
    var playing = true;
    var music = Music{};
    for ([_][]const u8{ "{\"command\":\"pa", "use\"}\n" }, 0..) |part, i| {
        try std.testing.expect(c.send(fd, part.ptr, part.len, c.MSG.NOSIGNAL) == part.len);
        try std.testing.expect(!server.poll(&world, &paused, &playing, &music));
        try std.testing.expectEqual(i == 1, paused);
        var buf: [1024]u8 = undefined;
        const n = c.recv(fd, &buf, buf.len, c.MSG.DONTWAIT);
        try std.testing.expect(n > 0);
        const prefix = if (i == 0) "{\"state\":" else "{\"ok\":\"pause\"}\n{\"event\":\"paused\",\"value\":true";
        try std.testing.expect(std.mem.startsWith(u8, buf[0..@intCast(n)], prefix));
    }
}

test "quit works on the title screen, replies and survives the client hanging up" {
    var server = try Server.init();
    defer server.deinit();
    var world = World.init(42);
    var paused = false;
    var playing = false;
    var music = Music{};
    const quit = "{\"command\":\"quit\"}\n";
    for ([_]bool{ false, true }) |hang_up| {
        var fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
        try std.testing.expect(fd >= 0);
        defer if (fd >= 0) {
            _ = c.close(fd);
        };
        try std.testing.expectEqual(0, c.connect(fd, @ptrCast(&server.addr), @sizeOf(c.sockaddr.un)));
        try std.testing.expect(!server.poll(&world, &paused, &playing, &music));
        try std.testing.expect(c.send(fd, quit.ptr, quit.len, c.MSG.NOSIGNAL) == quit.len);
        if (hang_up) {
            _ = c.close(fd);
            fd = -1;
        }
        try std.testing.expect(server.poll(&world, &paused, &playing, &music));
        if (hang_up) continue;
        var buf: [1024]u8 = undefined;
        const n = c.recv(fd, &buf, buf.len, c.MSG.DONTWAIT);
        try std.testing.expect(n > 0);
        try std.testing.expect(std.mem.find(u8, buf[0..@intCast(n)], "{\"ok\":\"quit\"}\n") != null);
    }
    try std.testing.expect(!playing);
}

//! Ordered input: whole gestures and shortcuts that arrive between two frames apply as made.
const std = @import("std");
const testing = std.testing;
const sim = @import("sim.zig");
const input = @import("input.zig");
const Game = @import("Game.zig");

// Seed 42 stations: Pine End, Highmoor and Ridge Mine.
const pine_end = 0;
const highmoor = 2;
const ridge_mine = 3;

fn newGame(game: *Game) void {
    game.* = .{ .world = undefined };
    game.world.init(42);
    // Settle the camera, so board positions below match what the player sees.
    _ = game.applyInput(frame(&.{}, .{ 0, 0 }));
}

fn frame(events: []const input.Event, pointer: sim.Vec2) Game.MapInput {
    return .{
        .events = events,
        .pointer = pointer,
        .panel_captured = false,
        .scroll_steps = 0,
        .now_s = 1,
        .dt_s = 1.0 / 60.0,
        .seed = 42,
    };
}

fn at(game: *const Game, station: usize) sim.Vec2 {
    return game.camera.project(game.world.stations[station].pos);
}

fn left(down: bool, position: sim.Vec2) input.Event {
    return .{ .button = .{ .button = .left, .down = down, .position = position, .shift = false } };
}

fn train(shift: bool) input.Event {
    return .{ .command = .{ .command = .train, .shift = shift } };
}

test "header toggles only on a release over the original control" {
    var playback = @import("ui.zig").Playback{};
    var paused = false;
    var muted = false;
    const pause: sim.Vec2 = .{ 938, 28 };
    const music: sim.Vec2 = .{ 986, 28 };
    playback.update(&.{ left(true, pause), left(false, pause) }, music, &paused, &muted);
    try testing.expect(paused and !muted);
    playback.update(&.{left(true, music)}, music, &paused, &muted);
    playback.update(&.{left(false, pause)}, pause, &paused, &muted);
    try testing.expect(paused and !muted);
    playback.update(&.{ left(true, music), .cancel, left(false, music) }, music, &paused, &muted);
    try testing.expect(!muted);
    playback.update(&.{ left(true, music), left(false, music) }, pause, &paused, &muted);
    try testing.expect(paused and muted);
}

test "Shift+T made between frames retires a train, and plain T buys one" {
    var game: Game = undefined;
    newGame(&game);
    try testing.expect(game.world.connect(pine_end, ridge_mine));
    const balance = game.world.balance;
    try testing.expectEqual(1, game.world.services[0].train_count);

    // By the frame, Shift is up again; only the press remembers it.
    _ = game.applyInput(frame(&.{train(true)}, .{ 0, 0 }));
    try testing.expectEqual(0, game.world.services[0].train_count);
    try testing.expectEqual(balance, game.world.balance);

    _ = game.applyInput(frame(&.{train(false)}, .{ 0, 0 }));
    try testing.expectEqual(1, game.world.services[0].train_count);
    try testing.expectEqual(balance - sim.train_price, game.world.balance);
}

test "a drag resolves where the release happened, not where the pointer is at the frame" {
    var game: Game = undefined;
    newGame(&game);
    const cost = game.world.connectionCost(pine_end, highmoor);
    const balance = game.world.balance;

    // Press over Pine End, release over Highmoor, then move on to Ridge Mine, all before
    // one frame.
    const events = [_]input.Event{
        left(true, at(&game, pine_end)),
        left(false, at(&game, highmoor)),
    };
    _ = game.applyInput(frame(&events, at(&game, ridge_mine)));

    const line = game.world.services[0].line orelse return error.TestExpectedLine;
    try testing.expectEqualSlices(usize, &.{ pine_end, highmoor }, line.stopSlice());
    try testing.expectEqual(balance - cost, game.world.balance);
    try testing.expectEqual(null, game.gesture.drag_from);
}

test "a pan between frames ends at release before the next pick" {
    var game: Game = undefined;
    newGame(&game);
    const start = at(&game, pine_end);
    const shift = sim.Vec2{ 80, -40 };
    const events = [_]input.Event{
        left(true, .{ 640, 400 }),
        left(false, .{ 720, 360 }),
        left(true, start + shift),
    };
    _ = game.applyInput(frame(&events, at(&game, ridge_mine)));
    try testing.expectEqual(start + shift, at(&game, pine_end));
    try testing.expectEqual(pine_end, game.gesture.drag_from);
}

test "a cancel between press and release builds nothing" {
    var game: Game = undefined;
    newGame(&game);
    const balance = game.world.balance;

    // GLFW reports focus loss before the releases it makes up for held buttons.
    const events = [_]input.Event{
        left(true, at(&game, pine_end)),
        .cancel,
        left(false, at(&game, highmoor)),
    };
    _ = game.applyInput(frame(&events, at(&game, highmoor)));

    try testing.expectEqual(null, game.world.services[0].line);
    try testing.expectEqual(balance, game.world.balance);
    try testing.expect(!game.held.get(.left));
}

test "a full queue ends in a cancel and drops later events until a frame takes it" {
    var queue: input.Queue = .{};
    // Wrap the ring first, so order must survive the wrap.
    for (0..5) |_| queue.push(train(false));
    for (0..5) |_| _ = queue.pop().?;

    // A press fits, but its release overflows: the cancel stops the press from completing.
    for (0..input.event_count_max - 2) |_| queue.push(train(false));
    queue.push(left(true, .{ 1, 1 }));
    queue.push(left(false, .{ 2, 2 }));
    queue.push(train(true));

    var buffer: [input.event_count_max]input.Event = undefined;
    const events = queue.take(&buffer);
    try testing.expectEqual(input.event_count_max, events.len);
    try testing.expectEqual(input.Event.cancel, events[events.len - 1]);
    try testing.expect(events[events.len - 2].button.down);
    for (events[0 .. events.len - 2]) |event| try testing.expect(!event.command.shift);
    try testing.expectEqual(null, queue.pop());

    // After the frame takes the queue, new events are recorded again.
    queue.push(train(true));
    try testing.expect(queue.pop().?.command.shift);

    var game: Game = undefined;
    newGame(&game);
    _ = game.applyInput(frame(events, .{ 0, 0 }));
    try testing.expectEqual(null, game.gesture.drag_from);
    try testing.expect(!game.held.get(.left));
}

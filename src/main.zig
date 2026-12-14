//! mini-fever: drag from one station to another to build a line, then watch the train
//! carry passengers back and forth.
const std = @import("std");
const assert = std.debug.assert;
const c = @import("c");
const sim = @import("sim.zig");
const scene = @import("scene.zig");
const board_view = @import("board.zig");
const FixedStep = @import("FixedStep.zig");
const Frame = @import("Frame.zig");
const Layer = @import("Layer.zig");
const Live = @import("Live.zig");
const vk = @import("vk.zig");
const Renderer = vk.Renderer;
const Server = @import("debug_server.zig").Server;
const audio = @import("audio.zig");
const ui = @import("ui.zig");
const title = @import("title.zig");
const panel = @import("panel.zig");
const Music = @import("Music.zig");
const Game = @import("Game.zig");
const input = @import("input.zig");

var player = @import("Player.zig"){};
var vertex_storage: [board_view.vertex_count_max]scene.Vertex = undefined;
var ui_storage: [Layer.vertex_count_max]Layer.Vertex = undefined;
/// Wheel steps the scroll callback collected since a frame last took them.
var scroll_steps: f32 = 0;
/// Button and command key edges the callbacks recorded since a frame last took them.
var queue: input.Queue = .{};
var quitting = std.atomic.Value(bool).init(false);

/// Bounds the wait for events while minimized to one frame at 60 Hz. The debug server takes one
/// command per frame and counts its quit timeout in frames, so both keep their visible timing.
const hidden_wait_s_max = FixedStep.step_s;

comptime {
    // A shorter wait than the step cap means minimized frames still advance in real time.
    assert(hidden_wait_s_max < FixedStep.frame_s_max);
}

fn requestExit(_: std.posix.SIG) callconv(.c) void {
    quitting.store(true, .monotonic);
}

fn onScroll(_: ?*c.GLFWwindow, _: f64, y_steps: f64) callconv(.c) void {
    scroll_steps += @floatCast(y_steps);
}

fn onFocus(_: ?*c.GLFWwindow, focused: c_int) callconv(.c) void {
    // GLFW then releases every held button and key, which is not the player letting go. The
    // cancel comes first, so those releases find nothing to finish.
    if (focused == c.GLFW_FALSE) queue.push(.cancel);
}

fn onCursor(_: ?*c.GLFWwindow, x: f64, y: f64) callconv(.c) void {
    queue.pointer = .{ @floatCast(x), @floatCast(y) };
}

fn onButton(_: ?*c.GLFWwindow, code: c_int, action: c_int, mods: c_int) callconv(.c) void {
    for (std.enums.values(input.Button)) |button| {
        if (button_codes.get(button) == code) {
            queue.push(.{ .button = .{
                .button = button,
                .down = action == c.GLFW_PRESS,
                .position = queue.pointer,
                .shift = mods & c.GLFW_MOD_SHIFT != 0,
            } });
            return;
        }
    }
}

fn onKey(_: ?*c.GLFWwindow, key: c_int, _: c_int, action: c_int, mods: c_int) callconv(.c) void {
    // Commands act once per press, so repeats and releases carry nothing.
    if (action != c.GLFW_PRESS) return;
    for (std.enums.values(input.Command)) |command| {
        if (command_keys.get(command) == key) {
            queue.push(.{ .command = .{
                .command = command,
                .shift = mods & c.GLFW_MOD_SHIFT != 0,
            } });
            return;
        }
    }
}

/// Native startup: opens the window, renderer, audio, and debug socket, then hands them to the
/// frame loop. Each is released here in reverse order once the loop ends.
pub fn main(init: std.process.Init.Minimal) !void {
    if (c.glfwInit() != c.GLFW_TRUE) return error.GlfwInitFailed;
    defer c.glfwTerminate();
    if (c.glfwVulkanSupported() != c.GLFW_TRUE) return error.VulkanNotSupported;

    const window = try createWindow();
    defer c.glfwDestroyWindow(window);

    var renderer = try Renderer.init(window);
    defer renderer.deinit();

    var music = Music{};
    player.target.store(music.gain(), .monotonic);
    if (!audio.init(&player)) std.log.warn("Audio unavailable, continuing without music", .{});
    defer audio.deinit();

    installExitHandlers();

    const debug_setting = init.environ.getPosix("MINI_FEVER_DEBUG") orelse "";
    var server: ?Server = if (std.mem.eql(u8, debug_setting, "0")) null else try Server.init();
    defer if (server) |*debug_server| debug_server.deinit();

    var game: Game = .{ .world = undefined };
    game.world.init(c.glfwGetTimerValue());
    var live = Live{ .dir = init.environ.getPosix("MINI_FEVER_LIVE") orelse "" };
    defer live.close();
    const hand_cursor = c.glfwCreateStandardCursor(c.GLFW_POINTING_HAND_CURSOR);
    defer c.glfwDestroyCursor(hand_cursor);

    try run(.{
        .window = window,
        .renderer = &renderer,
        .server = if (server) |*debug_server| debug_server else null,
        .music = &music,
        .live = &live,
        .hand_cursor = hand_cursor,
    }, &game);
}

fn createWindow() !*c.GLFWwindow {
    c.glfwWindowHint(c.GLFW_CLIENT_API, c.GLFW_NO_API);
    const window = c.glfwCreateWindow(1280, 720, "mini fever", null, null) orelse
        return error.WindowCreationFailed;
    // Report an Escape press even when the key is released again before the next poll.
    c.glfwSetInputMode(window, c.GLFW_STICKY_KEYS, c.GLFW_TRUE);
    _ = c.glfwSetScrollCallback(window, onScroll);
    _ = c.glfwSetWindowFocusCallback(window, onFocus);
    _ = c.glfwSetCursorPosCallback(window, onCursor);
    _ = c.glfwSetMouseButtonCallback(window, onButton);
    _ = c.glfwSetKeyCallback(window, onKey);
    // A click before any motion happens where the pointer already was.
    var x: f64 = 0;
    var y: f64 = 0;
    c.glfwGetCursorPos(window, &x, &y);
    queue.pointer = .{ @floatCast(x), @floatCast(y) };
    return window;
}

/// Signals only ask the loop to stop, leaving cleanup to `main` so terminal exits also remove
/// the socket.
fn installExitHandlers() void {
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = requestExit },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    for ([_]std.posix.SIG{ .INT, .TERM, .HUP }) |sig| std.posix.sigaction(sig, &action, null);
}

/// What the frame loop drives. `main` creates and releases all of it.
const Native = struct {
    window: *c.GLFWwindow,
    renderer: *Renderer,
    server: ?*Server,
    music: *Music,
    live: *Live,
    hand_cursor: ?*c.GLFWcursor,
};

/// Runs frames until the window closes, Escape is pressed, a signal arrives, or the debug
/// client quits.
fn run(native: Native, game: *Game) !void {
    const window = native.window;
    var playing = false;
    var score_shown: ?Score = null;
    var title_ui = ui.Ui{};
    var playback = ui.Playback{};
    var last_time_s = c.glfwGetTime();

    while (!quitting.load(.monotonic) and c.glfwWindowShouldClose(window) == c.GLFW_FALSE) {
        c.glfwPollEvents();
        if (native.server) |debug_server| {
            if (debug_server.poll(&game.world, &game.paused, &playing, native.music)) {
                c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
            }
        }
        defer player.target.store(native.music.gain(), .monotonic);
        const now_s = c.glfwGetTime();
        const dt_s = @min(now_s - last_time_s, FixedStep.frame_s_max);
        last_time_s = now_s;

        if (windowHidden(window)) {
            // Nothing can be seen or clicked, so only the simulation moves on until a restore.
            // Drop input as it arrives so it cannot replay on restore.
            queue.clear();
            game.cancel();
            title_ui.active = null;
            playback = .{};
            scroll_steps = 0;
            if (playing) advance(window, game, &score_shown, dt_s);
            c.glfwWaitEventsTimeout(hidden_wait_s_max);
            continue;
        }

        if (c.glfwGetKey(window, c.GLFW_KEY_ESCAPE) == c.GLFW_PRESS) {
            c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
        }
        if (playing) {
            try playFrame(native, game, &playback, &score_shown, .{ .now_s = now_s, .dt_s = dt_s });
        } else {
            scroll_steps = 0;
            playing = try drawTitle(window, native.renderer, &title_ui, native.hand_cursor, .{
                .left = takeTitleEdge(game, &title_ui),
                .now_s = now_s,
            });
        }
    }
}

/// The title reacts to one left button edge per frame, so a click that starts and ends
/// between two frames still reaches it as a press and then a release. Other events only
/// update what is held.
fn takeTitleEdge(game: *Game, title_ui: *ui.Ui) ?input.ButtonEdge {
    for (0..input.event_count_max) |_| {
        const event = queue.pop() orelse return null;
        switch (event) {
            .cancel => {
                game.cancel();
                title_ui.active = null;
            },
            .command => {},
            .button => |edge| {
                game.held.set(edge.button, edge.down);
                if (edge.button == .left) return edge;
            },
        }
    }
    assert(queue.count == 0);
    return null;
}

/// One frame on the map: input, simulation, then drawing.
fn playFrame(
    native: Native,
    game: *Game,
    playback: *ui.Playback,
    score_shown: *?Score,
    time: struct { now_s: f64, dt_s: f64 },
) !void {
    // Input: the panel claims the pointer first, then the map takes gestures and keys.
    try native.renderer.ensurePanel();
    const pointer = windowPointer(native.window);
    const fit = BoardFit.of(pointer.window_size);
    const panel_captured = panel.frame(fit.header_bottom, &game.world, native.music);
    var events_buffer: [input.event_count_max]input.Event = undefined;
    const events = queue.take(&events_buffer);
    for (events) |*event| {
        switch (event.*) {
            .button => |*edge| edge.position = fit.toBoard(edge.position),
            .cancel, .command => {},
        }
    }
    const board_pointer = fit.toBoard(pointer.position);
    playback.update(events, board_pointer, &game.paused, &native.music.muted);
    if (!panel_captured) {
        c.glfwSetCursor(native.window, if (playback.hot != null) native.hand_cursor else null);
    }
    const pointing = game.applyInput(.{
        .events = events,
        .pointer = board_pointer,
        .panel_captured = panel_captured,
        .scroll_steps = scroll_steps,
        .now_s = time.now_s,
        .dt_s = @floatCast(time.dt_s),
        .seed = c.glfwGetTimerValue(),
    });
    scroll_steps = 0;

    advance(native.window, game, score_shown, time.dt_s);

    // Drawing.
    if (native.live.dir.len != 0) native.live.poll();
    var lettering = Layer{ .data = @import("atlas.zig").embedded, .vertices = &ui_storage };
    var view = Frame{
        .world = &game.world,
        .camera = game.camera,
        .ui = game.overlay(pointing),
        .vertices = &vertex_storage,
        .lettering = &lettering,
        .playback = playback.*,
        .muted = native.music.muted,
    };
    const vertex_count = native.live.draw(&view);
    try native.renderer.draw(
        vertex_storage[0..vertex_count],
        ui_storage[0..lettering.len],
        scene.board_size,
        view.background,
    );
}

/// Steps the simulation unless paused and keeps the score in the window title current.
fn advance(window: *c.GLFWwindow, game: *Game, score_shown: *?Score, dt_s: f64) void {
    assert(dt_s >= 0);
    assert(dt_s <= FixedStep.frame_s_max);
    if (!game.paused) game.fixed_step.advance(&game.world, dt_s);
    showScore(window, score_shown, &game.world);
}

/// A minimized window has nothing to draw. Some platforms shrink its framebuffer to zero.
/// Others, such as X11, keep the size and only flag the window, yet rendering still costs a
/// full frame there.
fn windowHidden(window: *c.GLFWwindow) bool {
    if (c.glfwGetWindowAttrib(window, c.GLFW_ICONIFIED) == c.GLFW_TRUE) return true;
    var width: c_int = 0;
    var height: c_int = 0;
    c.glfwGetFramebufferSize(window, &width, &height);
    if (width == 0) return true;
    return height == 0;
}

const button_codes = std.EnumArray(input.Button, c_int).init(.{
    .left = c.GLFW_MOUSE_BUTTON_LEFT,
    .right = c.GLFW_MOUSE_BUTTON_RIGHT,
    .middle = c.GLFW_MOUSE_BUTTON_MIDDLE,
});
const command_keys = std.EnumArray(input.Command, c_int).init(.{
    .remove_line = c.GLFW_KEY_BACKSPACE,
    .pause = c.GLFW_KEY_SPACE,
    .restart = c.GLFW_KEY_R,
    .train = c.GLFW_KEY_T,
    .fit = c.GLFW_KEY_0,
    .next_line = c.GLFW_KEY_TAB,
});

/// Draws the title screen and reports whether the player started a game.
fn drawTitle(
    window: *c.GLFWwindow,
    renderer: *Renderer,
    title_ui: *ui.Ui,
    hand_cursor: ?*c.GLFWcursor,
    frame: struct { left: ?input.ButtonEdge, now_s: f64 },
) !bool {
    const pointer = windowPointer(window);
    // A click resolves where it happened, even if the pointer moved on before this frame.
    var position = pointer.position;
    var edge: ui.Edge = .none;
    if (frame.left) |left| {
        position = left.position;
        edge = if (left.down) .pressed else .released;
    }
    var lettering = Layer{ .data = @import("atlas.zig").embedded, .vertices = &ui_storage };
    var drawing = scene.Scene{ .vertices = &vertex_storage, .lettering = &lettering };
    const size = title_ui.begin(&drawing, pointer.window_size, title.design, position, edge);
    const playing = title.draw(&drawing, title_ui, size, @floatCast(frame.now_s));
    c.glfwSetCursor(window, if (title_ui.hand and !playing) hand_cursor else null);
    try renderer.draw(drawing.items(), ui_storage[0..lettering.len], size, title.background);
    return playing;
}

const Score = struct { delivered: u32, missed: u32 };

/// Shows the score in the window title, rewriting it only when the score changes.
fn showScore(window: *c.GLFWwindow, score_shown: *?Score, world: *const sim.World) void {
    const score = Score{ .delivered = world.delivered, .missed = world.missed };
    if (score_shown.*) |shown| {
        if (std.meta.eql(shown, score)) return;
    }
    score_shown.* = score;
    // Two u32 values print in at most 20 digits, so the caption always fits.
    var caption: [128]u8 = undefined;
    const text = std.mem.printSentinel(
        &caption,
        "mini fever  |  delivered {d}  |  gave up {d}",
        .{ score.delivered, score.missed },
        0,
    ) catch unreachable;
    c.glfwSetWindowTitle(window, text.ptr);
}

/// The cursor and the window size, both in window coordinates.
const WindowPointer = struct { position: sim.Vec2, window_size: sim.Vec2 };

fn windowPointer(window: *c.GLFWwindow) WindowPointer {
    var x: f64 = 0;
    var y: f64 = 0;
    c.glfwGetCursorPos(window, &x, &y);
    var width: c_int = 0;
    var height: c_int = 0;
    c.glfwGetWindowSize(window, &width, &height);
    return .{
        .position = .{ @floatCast(x), @floatCast(y) },
        .window_size = .{ @floatFromInt(@max(width, 1)), @floatFromInt(@max(height, 1)) },
    };
}

/// How the board fits a window: scaled to fit without cropping, then centered.
const BoardFit = struct {
    scale: f32,
    offset: sim.Vec2,
    /// Where the header ends, in window coordinates.
    header_bottom: f32,

    fn of(window_size: sim.Vec2) BoardFit {
        const scale = @min(
            window_size[0] / scene.board_size[0],
            window_size[1] / scene.board_size[1],
        );
        assert(scale > 0);
        const offset = (window_size - scene.board_size * sim.splat(scale)) * sim.splat(0.5);
        return .{
            .scale = scale,
            .offset = offset,
            .header_bottom = offset[1] + scene.top_bar * scale,
        };
    }

    /// Undoes the window fit and centering; the camera then maps the board to the world.
    fn toBoard(fit: BoardFit, window_position: sim.Vec2) sim.Vec2 {
        return (window_position - fit.offset) / sim.splat(fit.scale);
    }
};

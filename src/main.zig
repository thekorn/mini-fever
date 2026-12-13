//! mini-fever: drag from one station to another to build a line, then watch the train
//! carry passengers back and forth.
const std = @import("std");
const c = @import("c");
const sim = @import("sim.zig");
const scene = @import("scene.zig");
const vk = @import("vk.zig");
const Renderer = vk.Renderer;

var vertex_storage: [vk.max_vertices]scene.Vertex = undefined;

pub fn main() !void {
    if (c.glfwInit() != c.GLFW_TRUE) return error.GlfwInitFailed;
    defer c.glfwTerminate();
    if (c.glfwVulkanSupported() != c.GLFW_TRUE) return error.VulkanNotSupported;

    c.glfwWindowHint(c.GLFW_CLIENT_API, c.GLFW_NO_API);
    const window = c.glfwCreateWindow(1280, 720, "mini-fever", null, null) orelse return error.WindowCreationFailed;
    defer c.glfwDestroyWindow(window);
    // Report a press even when the button is released again before the next poll.
    c.glfwSetInputMode(window, c.GLFW_STICKY_MOUSE_BUTTONS, c.GLFW_TRUE);
    c.glfwSetInputMode(window, c.GLFW_STICKY_KEYS, c.GLFW_TRUE);

    var renderer = try Renderer.init(window);
    defer renderer.deinit();

    var world = sim.World.init(c.glfwGetTimerValue());
    var drawing: scene.Scene = .{ .vertices = &vertex_storage };
    var drag_from: ?usize = null;
    var paused = false;
    var buttons = Edges{};
    var keys = Edges{};
    var shown_score: ?[2]u32 = null;
    var last = c.glfwGetTime();

    while (c.glfwWindowShouldClose(window) == c.GLFW_FALSE) {
        c.glfwPollEvents();
        const now = c.glfwGetTime();
        const dt: f32 = @floatCast(@min(now - last, 0.1));
        last = now;

        const cursor = cursorInWorld(window);
        const hover = world.stationAt(cursor, scene.pick_radius);

        // Drag from a station and release on another to build the line.
        const left = buttons.update(0, c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_LEFT));
        if (left == .pressed) drag_from = hover;
        if (left == .released) {
            if (drag_from) |a| if (hover) |b| {
                _ = world.connect(a, b);
            };
            drag_from = null;
        }
        // Right-click the line, or press Backspace, to remove it.
        if (buttons.update(1, c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_RIGHT)) == .pressed) {
            if (world.line) |line| if (line.route.distanceTo(cursor) < 24) world.disconnect();
        }
        if (keys.update(0, c.glfwGetKey(window, c.GLFW_KEY_BACKSPACE)) == .pressed) world.disconnect();
        if (keys.update(1, c.glfwGetKey(window, c.GLFW_KEY_SPACE)) == .pressed) paused = !paused;
        if (keys.update(3, c.glfwGetKey(window, c.GLFW_KEY_T)) == .pressed) _ = world.addTrain();
        if (keys.update(2, c.glfwGetKey(window, c.GLFW_KEY_R)) == .pressed) {
            world = sim.World.init(c.glfwGetTimerValue());
            drag_from = null;
        }
        if (c.glfwGetKey(window, c.GLFW_KEY_ESCAPE) == c.GLFW_PRESS) c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);

        if (!paused) world.update(dt);

        const score = [2]u32{ world.delivered, world.missed };
        if (shown_score == null or !std.mem.eql(u32, &shown_score.?, &score)) {
            shown_score = score;
            var title: [128]u8 = undefined;
            const text = std.mem.print(title[0 .. title.len - 1], "mini-fever  |  delivered {d}  |  gave up {d}", .{ score[0], score[1] }) catch unreachable;
            title[text.len] = 0;
            c.glfwSetWindowTitle(window, &title);
        }

        drawing.drawWorld(&world, .{ .cursor = cursor, .hover = hover, .drag_from = drag_from, .paused = paused });
        try renderer.draw(drawing.items(), sim.world_size, scene.background);
    }
}

/// Turns polled button states into press and release events.
const Edges = struct {
    down: [4]bool = @splat(false),

    fn update(e: *Edges, slot: usize, state: c_int) enum { none, pressed, released } {
        const was = e.down[slot];
        e.down[slot] = state == c.GLFW_PRESS;
        if (e.down[slot] == was) return .none;
        return if (e.down[slot]) .pressed else .released;
    }
};

/// The cursor in world units, undoing how the renderer fits and centers the world.
fn cursorInWorld(window: *c.GLFWwindow) sim.Vec2 {
    var x: f64 = 0;
    var y: f64 = 0;
    c.glfwGetCursorPos(window, &x, &y);
    var w: c_int = 0;
    var h: c_int = 0;
    c.glfwGetWindowSize(window, &w, &h);
    const size = sim.Vec2{ @floatFromInt(@max(w, 1)), @floatFromInt(@max(h, 1)) };
    const scale = @min(size[0] / sim.world_size[0], size[1] / sim.world_size[1]);
    const offset = (size - sim.world_size * sim.splat(scale)) * sim.splat(0.5);
    return (sim.Vec2{ @floatCast(x), @floatCast(y) } - offset) / sim.splat(scale);
}

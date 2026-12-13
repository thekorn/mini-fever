//! Shared by map input, scene drawing and the renderer. Fixed for a live session.
const std = @import("std");
const assert = std.debug.assert;
const sim = @import("sim.zig");
const Vec2 = sim.Vec2;
const splat = sim.splat;

pub const Vertex = extern struct { pos: [3]f32, color: [4]f32 };

/// Shared by the native, Vulkan and browser buffers. A stress sweep with full trains, queues
/// and four payments per station peaked near 404,000 vertices. The next power of two leaves
/// room for denser maps, and scene_test.zig checks that stress frames leave an eighth free.
pub const vertex_count_max = 1 << 19;

comptime {
    // Draw calls take a 32-bit vertex count.
    assert(vertex_count_max <= std.math.maxInt(u32));
    // Each copy, the static array and the mapped buffer, stays within 16 MiB.
    assert(vertex_count_max * @sizeOf(Vertex) <= 16 << 20);
}

/// How much closer each scene shape is drawn than the one before. The renderer only uses depth
/// formats fine enough to keep every step apart.
pub const layer_depth_step: f32 = 1.0 / 400_000.0;

pub const Color = [4]f32;
pub const pick_radius = 34;
pub const top_bar = 56;
pub const bottom_bar = 52;
pub const board_size: Vec2 = .{ 1280, 720 };
pub const map_size = board_size - Vec2{ 0, top_bar + bottom_bar };
pub const map_center = Vec2{ 0, top_bar } + map_size * splat(0.5);
pub const fit_zoom = @reduce(.Min, map_size / sim.world_size);

pub fn overMap(p: Vec2) bool {
    const inside_x = p[0] >= 0 and p[0] < board_size[0];
    const inside_y = p[1] >= top_bar and p[1] < board_size[1] - bottom_bar;
    return inside_x and inside_y;
}

pub const Camera = struct {
    offset: Vec2 = .{ 0, 0 },
    zoom: f32 = 1,
    target: f32 = 1,
    anchor: Vec2 = .{ 0, 0 },

    pub fn project(cam: Camera, point: Vec2) Vec2 {
        return point * splat(cam.zoom) + cam.offset;
    }

    pub fn unproject(cam: Camera, point: Vec2) Vec2 {
        return (point - cam.offset) / splat(cam.zoom);
    }

    pub fn update(cam: *Camera, dt: f32, pointer: Vec2, scroll: f32, pan: Vec2) void {
        cam.anchor += pan;
        cam.offset += pan;
        if (scroll != 0) {
            cam.anchor = pointer;
            cam.target = std.math.clamp(cam.target * @exp2(scroll / 5), fit_zoom, 5);
        }
        if (cam.zoom != cam.target) {
            const focus = cam.unproject(cam.anchor);
            cam.zoom += (cam.target - cam.zoom) * (1 - @exp(-18 * dt));
            if (@abs(cam.target - cam.zoom) < 0.0001) cam.zoom = cam.target;
            cam.offset = cam.anchor - focus * splat(cam.zoom);
        }
        // Center each axis once the entire region fits between the bars.
        const world_center = sim.world_min + sim.world_size * splat(0.5);
        const centered = map_center - world_center * splat(cam.zoom);
        const travel = @max(splat(0), sim.world_size * splat(cam.zoom) - map_size) * splat(0.5);
        cam.offset = @max(centered - travel, @min(centered + travel, cam.offset));
    }
};

/// What the player is doing with the mouse, for drawing previews and highlights.
pub const Ui = struct {
    cursor: Vec2,
    hover: ?usize,
    drag_from: ?usize,
    paused: bool,
    rejected_cost: ?u64,
    touch_hints: bool = false,
    /// The drag moves the end of the line it started on instead of extending it.
    move_end: bool = false,
};

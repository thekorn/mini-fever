//! Batched UI quads. Positions are already projected, with the same depth as the flat scene.
const std = @import("std");
const atlas = @import("atlas.zig");
const board = @import("board.zig");
const sim = @import("sim.zig");
const Vec2 = sim.Vec2;
const Layer = @This();

data: *const atlas.Data,
vertices: []Vertex,
len: usize = 0,

pub const vertex_count_max = 4096 * 6;
pub const Vertex = extern struct {
    pos: [3]f32,
    color: board.Color,
    // Atlas coordinates in texels, plus the distance threshold (zero for alpha masks).
    sample: [3]f32,
};

pub const Text = struct {
    face: *const atlas.Face,
    bytes: []const u8,
    scale: f32,
    tracking: f32,

    const Target = struct {
        layer: *Layer,
        origin: Vec2,
        z: f32,
        color: board.Color,
        halo: bool,
    };

    /// Measuring and drawing advance exactly the same pen, including spaces and kerning.
    pub fn layout(text: Text, target: ?Target) f32 {
        const view = std.unicode.Utf8View.init(text.bytes) catch
            std.unicode.Utf8View.initUnchecked("?");
        var it = view.iterator();
        var previous: ?usize = null;
        var pen: f32 = 0;
        while (it.nextCodepoint()) |code| {
            const face = text.face;
            const index = if (code < atlas.count and face.glyphs[code].advance > 0) code else '?';
            if (previous) |left| {
                const kern: f32 = @floatFromInt(face.kern[left][index]);
                pen += text.tracking + kern / atlas.kern_units;
            }
            const g = face.glyphs[index];
            if (target) |t| {
                if (g.region.w != 0) {
                    const left: f32 = @floatFromInt(g.left);
                    const offset = Vec2{ pen + left, @floatFromInt(g.top) };
                    t.layer.quad(g.region, .{
                        .origin = t.origin + offset * sim.splat(text.scale),
                        .scale = text.scale,
                        .z = t.z,
                        .color = t.color,
                        .threshold = if (t.halo) 65 else 128,
                    });
                }
            }
            pen += g.advance;
            previous = index;
        }
        return pen * text.scale;
    }
};

const Quad = struct {
    origin: Vec2,
    scale: f32,
    z: f32,
    color: board.Color,
    threshold: f32 = 0,
};

pub fn quad(layer: *Layer, r: atlas.Region, q: Quad) void {
    if (layer.len + 6 > layer.vertices.len) {
        if (@import("builtin").mode.runtimeSafety()) @panic("UI vertex budget exceeded");
        return;
    }
    const w: f32 = @floatFromInt(r.w);
    const h: f32 = @floatFromInt(r.h);
    const uv = Vec2{ @floatFromInt(r.x), @floatFromInt(r.y) };
    const corners = [_]Vec2{ .{ 0, 0 }, .{ w, 0 }, .{ w, h }, .{ 0, h } };
    for ([_]usize{ 0, 1, 2, 0, 2, 3 }) |i| {
        const p = q.origin + corners[i] * sim.splat(q.scale);
        const texel = uv + corners[i];
        layer.vertices[layer.len] = .{
            .pos = .{ p[0], p[1], q.z },
            .color = q.color,
            .sample = .{ texel[0], texel[1], q.threshold },
        };
        layer.len += 1;
    }
}

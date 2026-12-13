//! Immediate controls in centered design coordinates. Only the press owner survives a frame.
const std = @import("std");
const font = @import("font.zig");
const scene = @import("scene.zig");
const sim = @import("sim.zig");
const Vec2 = sim.Vec2;
const splat = sim.splat;

pub const Edge = enum { none, pressed, released };
pub const Rect = struct {
    min: Vec2,
    size: Vec2,

    pub fn center(r: Rect) Vec2 {
        return r.min + r.size * splat(0.5);
    }

    fn contains(r: Rect, p: Vec2) bool {
        return @reduce(.And, p >= r.min) and @reduce(.And, p < r.min + r.size);
    }
};

pub const Button = struct {
    label: []const u8,
    area: Rect,
    face: scene.Color,
    hover: scene.Color,
    ink: scene.Color,
};

pub const Ui = struct {
    active: ?[]const u8 = null,
    pointer: Vec2 = undefined,
    edge: Edge = .none,
    hand: bool = false,

    /// Fit the design without cropping, extending the background into the margins.
    pub fn begin(
        u: *Ui,
        s: *scene.Scene,
        window: Vec2,
        design: Vec2,
        pointer: Vec2,
        edge: Edge,
    ) Vec2 {
        const scale = splat(@reduce(.Min, window / design));
        const size = window / scale;
        s.camera.offset = .{ size[0] / 2, (size[1] - design[1]) / 2 };
        u.pointer = s.camera.unproject(pointer / scale);
        u.edge = edge;
        u.hand = false;
        if (edge == .pressed) u.active = null;
        return size;
    }

    /// Labels identify controls and must be unique and stable for the duration of a press.
    pub fn button(u: *Ui, s: *scene.Scene, b: Button) bool {
        const over = b.area.contains(u.pointer);
        if (over and u.edge == .pressed and u.active == null) u.active = b.label;
        const mine = if (u.active) |id| std.mem.eql(u8, id, b.label) else false;
        const hot = over and (mine or u.active == null);
        if (hot) u.hand = true;
        if (mine and u.edge == .released) u.active = null;

        const half = b.area.size * splat(0.5);
        const center = b.area.center();
        const face = center + Vec2{ 0, if (hot and mine and u.edge != .released) 4 else 0 };
        s.roundRect(center + Vec2{ 0, 6 }, .{ 1, 0 }, half[0], half[1], 14, b.ink);
        s.roundRect(face, .{ 1, 0 }, half[0], half[1], 14, if (hot) b.hover else b.face);
        const width = font.measure(b.label, 0.7);
        const cap = @min(15, (b.area.size[0] - 84) * font.cap_height / width);
        s.text(b.label, face[0] - 18, face[1] - cap / 2, .{
            .size = cap,
            .color = b.ink,
            .bold = true,
            .tracking = 0.7,
            .@"align" = .center,
        });
        const tip = face + Vec2{ half[0] - 27, 0 };
        s.polyline(&.{ tip - Vec2{ 22, 0 }, tip }, 3.5, b.ink);
        s.polyline(&.{ tip - Vec2{ 9, 9 }, tip, tip + Vec2{ -9, 9 } }, 3.5, b.ink);
        return mine and over and u.edge == .released;
    }
};

//! Bake the player UI once, with a clear texel between regions for linear filtering.
const std = @import("std");
const c = @import("raster");
const atlas = @import("atlas.zig");

var data = std.mem.zeroes(atlas.Data);

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const cwd = std.Io.Dir.cwd();
    var shelf = Shelf{};
    for (&data.faces, args[1..3]) |*face, path| {
        const bytes = try cwd.readFileAlloc(init.io, path, arena, .limited(4 << 20));
        try bakeFace(&shelf, face, bytes);
    }
    for (&data.icons, args[3 .. args.len - 1]) |*region, path| {
        region.* = try bakeIcon(&shelf, path);
    }
    try cwd.writeFile(init.io, .{ .sub_path = args[args.len - 1], .data = std.mem.asBytes(&data) });
}

const Shelf = struct {
    x: u16 = 1,
    y: u16 = 1,
    next_y: u16 = 1,

    fn place(s: *Shelf, w: u16, h: u16) !atlas.Region {
        if (s.x + w >= atlas.width) {
            s.x = 1;
            s.y = s.next_y;
        }
        if (s.x + w >= atlas.width or s.y + h >= atlas.height) return error.AtlasFull;
        const region: atlas.Region = .{ .x = s.x, .y = s.y, .w = w, .h = h };
        s.x += w + 1;
        s.next_y = @max(s.next_y, s.y + h + 1);
        return region;
    }
};

fn bakeFace(shelf: *Shelf, face: *atlas.Face, bytes: []const u8) !void {
    var font: c.stbtt_fontinfo = .{};
    if (c.stbtt_InitFont(&font, bytes.ptr, 0) == 0) return error.InvalidFont;
    var cap: c_int = undefined;
    if (c.stbtt_GetCodepointBox(&font, 'H', null, null, null, &cap) == 0) return error.NoCap;
    const scale = atlas.cap_height / @as(f32, @floatFromInt(cap));
    var indices: [atlas.count]c_int = undefined;
    for (&indices, 0..) |*index, i| index.* = c.stbtt_FindGlyphIndex(&font, @intCast(i));
    for (indices, &face.glyphs, &face.kern) |index, *glyph, *row| {
        if (index == 0) continue;
        var advance: c_int = undefined;
        c.stbtt_GetGlyphHMetrics(&font, index, &advance, null);
        glyph.advance = @as(f32, @floatFromInt(advance)) * scale;
        for (indices, row) |right, *adjustment| {
            const kern: f32 = @floatFromInt(c.stbtt_GetGlyphKernAdvance(&font, index, right));
            adjustment.* = @intFromFloat(@round(kern * scale * atlas.kern_units));
        }
        if (c.stbtt_IsGlyphEmpty(&font, index) != 0) continue;
        var w: c_int = undefined;
        var h: c_int = undefined;
        var x: c_int = undefined;
        var y: c_int = undefined;
        // The shader reconstructs the edge at 128 and the halo three texels outside it.
        const bitmap = c.stbtt_GetGlyphSDF(&font, scale, index, 6, 128, 21, &w, &h, &x, &y);
        const pixels = bitmap orelse return error.MissingGlyph;
        defer c.stbtt_FreeSDF(pixels, null);
        glyph.left = @intCast(x);
        glyph.top = @intCast(y + atlas.cap_height);
        const r = try shelf.place(@intCast(w), @intCast(h));
        glyph.region = r;
        for (0..r.h) |line| {
            const start = (r.y + line) * atlas.width + r.x;
            @memcpy(data.pixels[start..][0..r.w], pixels[line * r.w ..][0..r.w]);
        }
    }
}

fn bakeIcon(shelf: *Shelf, path: [:0]const u8) !atlas.Region {
    const image = c.nsvgParseFromFile(path.ptr, "px", 96) orelse return error.InvalidIcon;
    defer c.nsvgDelete(image);
    if (image.*.width != 24 or image.*.height != 24) return error.InvalidIconSize;
    const raster = c.nsvgCreateRasterizer() orelse return error.OutOfMemory;
    defer c.nsvgDeleteRasterizer(raster);
    // At design size each linear texture sample covers exactly two by two source pixels.
    const side = 48;
    var rgba: [side * side * 4]u8 = undefined;
    c.nsvgRasterize(raster, image, 0, 0, 2, &rgba, side, side, side * 4);
    const r = try shelf.place(side, side);
    for (0..side * side) |i| {
        const start = (r.y + i / side) * atlas.width + r.x;
        data.pixels[start + i % side] = rgba[i * 4 + 3];
    }
    return r;
}

//! The host baker and native game share this layout. Live scenes borrow the host's atlas.
const std = @import("std");

pub const width = 1536;
pub const height = 768;
pub const cap_height = 28;
pub const Icon = enum { play, pause, speaker, muted };
pub const Region = extern struct { x: u16, y: u16, w: u16, h: u16 };
pub const Glyph = extern struct {
    region: Region,
    left: i16,
    top: i16,
    advance: f32,
};

// Basic Latin, Latin-1 and Latin Extended-A, indexed by code point.
pub const count = 0x180;
pub const kern_units = 16;
pub const Face = extern struct {
    glyphs: [count]Glyph,
    kern: [count][count]i8,
};

pub const Data = extern struct {
    faces: [2]Face,
    icons: [std.enums.values(Icon).len]Region,
    pixels: [width * height]u8,
};

const bytes: [@sizeOf(Data)]u8 align(@alignOf(Data)) = @embedFile("ui.atlas").*;
pub const embedded: *const Data = @ptrCast(&bytes);

const std = @import("std");
const c = std.c;
const Frame = @import("Frame.zig");
const Live = @This();

dir: []const u8,
generation: usize = 0,
handle: ?*anyopaque = null,
draw: *const @TypeOf(Frame.draw) = Frame.draw,

pub fn close(self: *Live) void {
    if (self.handle) |handle| _ = c.dlclose(handle);
}

/// Called between frames. Vulkan only sees vertex copies, never library memory.
pub fn poll(self: *Live) void {
    var ready_buf: [1024]u8 = undefined;
    var path_buf: [1024]u8 = undefined;
    const ready = std.mem.printSentinel(&ready_buf, "{s}/ready", .{self.dir}, 0) catch return;
    // A fresh filename prevents the dynamic loader from reusing the active image.
    const path = std.mem.printSentinel(
        &path_buf,
        "{s}/scene-{d}",
        .{ self.dir, self.generation },
        0,
    ) catch return;
    if (c.rename(ready, path) != 0) return;
    self.generation += 1;
    defer _ = c.unlink(path);
    var flags = c.RTLD{ .NOW = true };
    if (@hasField(c.RTLD, "LOCAL")) flags.LOCAL = true;
    const handle = c.dlopen(path, flags) orelse {
        std.log.err("Keeping previous scene: {s}", .{c.dlerror() orelse "load failed"});
        return;
    };
    const symbol = c.dlsym(handle, "drawScene") orelse {
        _ = c.dlclose(handle);
        std.log.err("Keeping previous scene: missing drawScene", .{});
        return;
    };
    self.close();
    self.handle = handle;
    self.draw = @ptrCast(@alignCast(symbol));
    std.log.info("Scene reloaded", .{});
}

//! Relay JSON lines unchanged so a terminal and a pipeline use the same protocol.
const std = @import("std");
const c = std.c;

pub fn main(init: std.process.Init.Minimal) !void {
    var args = init.args.iterate();
    _ = args.skip();
    const path = args.next() orelse return error.ExpectedSocketPath;
    var addr: c.sockaddr.un = .{ .path = @splat(0) };
    if (path.len >= addr.path.len) return error.PathTooLong;
    @memcpy(addr.path[0..path.len], path);
    const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
    if (fd < 0) return error.SocketFailed;
    defer _ = c.close(fd);
    if (c.connect(fd, @ptrCast(&addr), @sizeOf(@TypeOf(addr))) != 0) return error.ConnectFailed;

    var inputs = [_]c.pollfd{
        .{ .fd = fd, .events = c.POLL.IN, .revents = 0 },
        .{ .fd = 0, .events = c.POLL.IN, .revents = 0 },
    };
    var buf: [4096]u8 = undefined;
    while (true) {
        if (c.poll(&inputs, inputs.len, -1) < 0) return error.PollFailed;
        for (&inputs, 0..) |*input, i| {
            if (input.revents == 0) continue;
            const n = c.read(input.fd, &buf, buf.len);
            if (n < 0) return error.ReadFailed;
            if (n == 0) {
                if (i == 0) return;
                input.fd = -1;
                _ = c.shutdown(fd, c.SHUT.WR);
                continue;
            }
            var rest = buf[0..@intCast(n)];
            while (rest.len != 0) {
                const sent = if (i == 0)
                    c.write(1, rest.ptr, rest.len)
                else
                    c.send(fd, rest.ptr, rest.len, c.MSG.NOSIGNAL);
                if (sent <= 0) return error.WriteFailed;
                rest = rest[@intCast(sent)..];
            }
        }
    }
}

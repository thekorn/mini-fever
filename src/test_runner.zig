// Zig 0.17 test runner adapted from Karl Seguin:
// https://gist.github.com/karlseguin/c6bea5b35e4e8d26af6f81c22cb5d76b

const std = @import("std");
const Io = std.Io;
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;

const BORDER: [80]u8 = @splat('=');

// use in custom panic handler
var current_test: ?[]const u8 = null;

pub const std_options: std.Options = .{
    .logFn = log,
};

// Like the pinned Zig runner, an error-level log fails the run even when every test passes,
// so the count covers setup, after-each and teardown hooks as well as tests.
var log_err_count: u32 = 0;

pub fn main(init: std.process.Init) !void {
    var mem: [8192]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&mem);

    const allocator = fba.allocator();

    const env = Env.init(init.environ_map);

    std.testing.environ = init.minimal.environ;
    std.testing.io_instance = .init(init.gpa, .{
        .argv0 = .init(init.minimal.args),
        .environ = init.minimal.environ,
    });
    defer std.testing.io_instance.deinit();

    const io = std.testing.io;

    var slowest = SlowTracker.init(allocator, io, 5);
    defer slowest.deinit();

    var pass: usize = 0;
    var fail: usize = 0;
    var skip: usize = 0;
    var leak: usize = 0;
    // Unnamed tests such as tests.test_0 bypass the filter, so they cannot show a match.
    var named_run_count: u32 = 0;

    Printer.fmt("\r\x1b[0K", .{}); // beginning of line and clear to end of line

    var after_each: std.ArrayList(std.lang.TestFn) = .empty;
    defer after_each.deinit(allocator);

    initTestAllocator();
    for (builtin.test_functions) |t| {
        if (isSetup(t)) {
            t.func() catch |err| {
                Printer.status(.fail, "\nsetup \"{s}\" failed: {}\n", .{ t.name, err });
                return err;
            };
        }
        if (isAfterEach(t)) {
            try after_each.append(allocator, t);
        }
    }
    const setup_leaked = hooksLeaked("setup");

    for (builtin.test_functions) |t| {
        if (isSetup(t) or isTeardown(t) or isAfterEach(t)) {
            continue;
        }

        slowest.startTiming(io);

        const is_unnamed_test = isUnnamed(t);
        if (env.filter) |f| {
            if (!is_unnamed_test and std.mem.find(u8, t.name, f) == null) {
                continue;
            }
        }
        if (!is_unnamed_test) named_run_count += 1;

        const friendly_name = blk: {
            const name = t.name;
            var it = std.mem.splitScalar(u8, name, '.');
            while (it.next()) |value| {
                if (std.mem.eql(u8, value, "test")) {
                    const rest = it.rest();
                    break :blk if (rest.len > 0) rest else name;
                }
            }
            break :blk name;
        };

        current_test = friendly_name;
        initTestAllocator();
        // A test may raise the level to see more output; it must not leak into the next test.
        std.testing.log_level = .warn;
        const log_err_count_before = log_err_count;
        const result = t.func();

        for (after_each.items) |ae| {
            try ae.func();
        }

        current_test = null;

        const ns_taken = slowest.endTiming(io, friendly_name);

        // Read before the leak check: SafeAllocator logs each leak as an error, which still
        // fails the run but already has its own report.
        const logged_errors = log_err_count > log_err_count_before;

        const leaked = std.testing.allocator_instance.deinit() > 0;
        if (leaked) {
            leak += 1;
            Printer.status(
                .fail,
                "\n{s}\n\"{s}\" - Memory Leak\n{s}\n",
                .{ BORDER, friendly_name, BORDER },
            );
        }

        if (logged_errors) {
            Printer.status(
                .fail,
                "\n{s}\n\"{s}\" - Logged errors\n{s}\n",
                .{ BORDER, friendly_name, BORDER },
            );
        }

        if (result) |_| {} else |err| switch (err) {
            error.SkipZigTest => {},
            else => {
                Printer.status(
                    .fail,
                    "\n{s}\n\"{s}\" - {s}\n{s}\n",
                    .{ BORDER, friendly_name, @errorName(err), BORDER },
                );
                if (@errorReturnTrace()) |trace| {
                    std.debug.dumpErrorReturnTrace(trace);
                }
            },
        }

        // One status per test drives the counters, the printed line and TEST_FAIL_FIRST, so a
        // test that leaks or logs an error cannot count as passed or skipped.
        const status = testStatus(result, .{ .leaked = leaked, .logged_errors = logged_errors });
        switch (status) {
            .pass => pass += 1,
            .fail => fail += 1,
            .skip => skip += 1,
        }

        if (env.verbose) {
            const ms = @as(f64, @floatFromInt(ns_taken)) / 1_000_000.0;
            Printer.status(status, "{s} ({d:.2}ms)\n", .{ friendly_name, ms });
        } else {
            Printer.status(status, ".", .{});
        }

        if (status == .fail) {
            // Breaking out still runs the teardown hooks and their leak check below.
            if (env.fail_first) break;
        }
    }

    initTestAllocator();
    for (builtin.test_functions) |t| {
        if (isTeardown(t)) {
            t.func() catch |err| {
                Printer.status(.fail, "\nteardown \"{s}\" failed: {}\n", .{ t.name, err });
                return err;
            };
        }
    }
    const teardown_leaked = hooksLeaked("teardown");

    if (env.filter) |f| {
        if (named_run_count == 0) {
            Printer.status(.fail, "\nTEST_FILTER \"{s}\" matched no named tests\n", .{f});
            std.process.exit(1);
        }
    }

    const total_tests = pass + fail;
    const status = if (fail == 0) Status.pass else Status.fail;
    const plural = if (total_tests != 1) "s" else "";
    Printer.status(status, "\n{d} of {d} test{s} passed\n", .{ pass, total_tests, plural });
    if (skip > 0) {
        Printer.status(.skip, "{d} test{s} skipped\n", .{ skip, if (skip != 1) "s" else "" });
    }
    if (leak > 0) {
        Printer.status(.fail, "{d} test{s} leaked\n", .{ leak, if (leak != 1) "s" else "" });
    }
    if (log_err_count > 0) {
        const plural_errors = if (log_err_count != 1) "s" else "";
        Printer.status(.fail, "{d} error{s} logged\n", .{ log_err_count, plural_errors });
    }
    Printer.fmt("\n", .{});
    try slowest.display();
    Printer.fmt("\n", .{});
    const hooks_leaked = setup_leaked or teardown_leaked;
    const passed = fail == 0 and leak == 0 and !hooks_leaked and log_err_count == 0;
    std.process.exit(if (passed) 0 else 1);
}

// Matches the pinned Zig runner's logFn: count error-level messages and print only those at or
// above std.testing.log_level, so tests can raise or lower verbosity the same way.
pub fn log(
    comptime message_level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    if (@backingInt(message_level) <= @backingInt(std.log.Level.err)) {
        log_err_count +|= 1;
    }
    if (@backingInt(message_level) <= @backingInt(std.testing.log_level)) {
        std.debug.print(
            "[" ++ @tagName(scope) ++ "] (" ++ @tagName(message_level) ++ "): " ++ format ++ "\n",
            args,
        );
    }
}

const Printer = struct {
    fn fmt(comptime format: []const u8, args: anytype) void {
        std.debug.print(format, args);
    }

    fn status(s: Status, comptime format: []const u8, args: anytype) void {
        switch (s) {
            .pass => std.debug.print("\x1b[32m", .{}),
            .fail => std.debug.print("\x1b[31m", .{}),
            .skip => std.debug.print("\x1b[33m", .{}),
        }
        std.debug.print(format ++ "\x1b[0m", args);
    }
};

const Status = enum {
    pass,
    fail,
    skip,
};

const SlowTracker = struct {
    max: usize,
    slowest: SlowestQueue,
    start: Io.Timestamp,
    allocator: Allocator,

    const SlowestQueue = std.PriorityDequeue(TestInfo, void, compareTiming);

    fn init(allocator: Allocator, io: Io, count: u32) SlowTracker {
        const timestamp = Io.Clock.awake.now(io);
        var slowest: SlowestQueue = .empty;
        slowest.ensureTotalCapacity(allocator, count) catch @panic("OOM");
        return .{
            .max = count,
            .start = timestamp,
            .slowest = slowest,
            .allocator = allocator,
        };
    }

    const TestInfo = struct {
        ns: u64,
        name: []const u8,
    };

    fn deinit(self: *SlowTracker) void {
        self.slowest.deinit(self.allocator);
    }

    fn startTiming(self: *SlowTracker, io: Io) void {
        self.start = Io.Clock.awake.now(io);
    }

    fn endTiming(self: *SlowTracker, io: Io, test_name: []const u8) u64 {
        const timestamp = Io.Clock.awake.now(io);
        const start = self.start;
        self.start = timestamp;
        const ns: u64 = @intCast(start.durationTo(timestamp).toNanoseconds());

        var slowest = &self.slowest;

        if (slowest.count() < self.max) {
            // Capacity is fixed to the # of slow tests we want to track
            // If we've tracked fewer tests than this capacity, than always add
            const info: TestInfo = .{ .ns = ns, .name = test_name };
            slowest.push(self.allocator, info) catch @panic("failed to track test timing");
            return ns;
        }

        {
            // Optimization to avoid shifting the dequeue for the common case
            // where the test isn't one of our slowest.
            const fastest_of_the_slow = slowest.peekMin().?;
            if (fastest_of_the_slow.ns > ns) {
                // the test was faster than our fastest slow test, don't add
                return ns;
            }
        }

        // the previous fastest of our slow tests, has been pushed off.
        _ = slowest.popMin();
        const info: TestInfo = .{ .ns = ns, .name = test_name };
        slowest.push(self.allocator, info) catch @panic("failed to track test timing");
        return ns;
    }

    fn display(self: *SlowTracker) !void {
        var slowest = self.slowest;
        const count = slowest.count();
        Printer.fmt("Slowest {d} test{s}: \n", .{ count, if (count != 1) "s" else "" });
        while (slowest.popMin()) |info| {
            const ms = @as(f64, @floatFromInt(info.ns)) / 1_000_000.0;
            Printer.fmt("  {d:.2}ms\t{s}\n", .{ ms, info.name });
        }
    }

    fn compareTiming(context: void, a: TestInfo, b: TestInfo) std.math.Order {
        _ = context;
        return std.math.order(a.ns, b.ns);
    }
};

const Env = struct {
    verbose: bool,
    fail_first: bool,
    filter: ?[]const u8,

    fn init(map: *const std.process.Environ.Map) Env {
        return .{
            .verbose = readEnvBool(map, "TEST_VERBOSE", true),
            .fail_first = readEnvBool(map, "TEST_FAIL_FIRST", false),
            .filter = readEnv(map, "TEST_FILTER"),
        };
    }

    fn readEnv(map: *const std.process.Environ.Map, key: []const u8) ?[]const u8 {
        return map.get(key);
    }

    fn readEnvBool(map: *const std.process.Environ.Map, key: []const u8, default: bool) bool {
        const value = readEnv(map, key) orelse return default;
        return std.ascii.eqlIgnoreCase(value, "true");
    }
};

pub const panic = std.debug.FullPanic(struct {
    pub fn panicFn(msg: []const u8, first_trace_addr: ?usize) noreturn {
        if (current_test) |ct| {
            std.debug.print(
                "\x1b[31m{s}\npanic running \"{s}\"\n{s}\x1b[0m\n",
                .{ BORDER, ct, BORDER },
            );
        }
        std.debug.defaultPanic(msg, first_trace_addr);
    }
}.panicFn);

// A leak or an error-level log fails a test whatever it returned, including SkipZigTest.
fn testStatus(
    result: anyerror!void,
    checks: struct { leaked: bool, logged_errors: bool },
) Status {
    if (checks.leaked) return .fail;
    if (checks.logged_errors) return .fail;
    if (result) |_| {
        return .pass;
    } else |err| {
        if (err == error.SkipZigTest) return .skip;
        return .fail;
    }
}

fn isUnnamed(t: std.lang.TestFn) bool {
    const marker = ".test_";
    const test_name = t.name;
    const index = std.mem.find(u8, test_name, marker) orelse return false;
    _ = std.fmt.parseInt(u32, test_name[index + marker.len ..], 10) catch return false;
    return true;
}

// std.testing.allocator_instance is undefined until initialized, and
// beforeAll/afterAll use it too, not just the tests.
fn initTestAllocator() void {
    std.testing.allocator_instance = .init(std.heap.page_allocator, .{
        .canary = 0xc3a701ba,
        .check_write_after_free = true,
    });
}

// Each hook phase gets a fresh test allocator, so whatever it still holds at the end of the
// phase leaked. SafeAllocator logs each leak as an error, but names no phase.
fn hooksLeaked(comptime phase: []const u8) bool {
    if (std.testing.allocator_instance.deinit() == 0) return false;
    Printer.status(.fail, "\n{s}\n" ++ phase ++ " hooks - Memory Leak\n{s}\n", .{ BORDER, BORDER });
    return true;
}

fn isSetup(t: std.lang.TestFn) bool {
    return std.mem.endsWith(u8, t.name, "tests:beforeAll");
}

fn isTeardown(t: std.lang.TestFn) bool {
    return std.mem.endsWith(u8, t.name, "tests:afterAll");
}

fn isAfterEach(t: std.lang.TestFn) bool {
    return std.mem.endsWith(u8, t.name, "tests:afterEach");
}

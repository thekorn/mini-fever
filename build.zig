const std = @import("std");
const zlinter = @import("zlinter");

pub fn build(b: *std.Build) void {
    var lint = zlinter.builder(b, .{});
    lint.addPaths(.{
        .include_dirs = &.{b.path("src")},
        .include_files = &.{b.path("build.zig")},
    });
    lint.addRule(.{ .builtin = .no_unused }, .{});
    lint.addRule(.{ .builtin = .no_deprecated }, .{});
    lint.addRule(.{ .builtin = .no_orelse_unreachable }, .{});
    lint.addRule(.{ .builtin = .require_fmt }, .{});
    b.step("lint", "Lint Zig sources").dependOn(lint.build());

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const web = b.step("web", "Build the browser game in zig-out/web");
    const wasm = b.addExecutable(.{
        .name = "mini-fever",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/web.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
            .optimize = .small,
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    const install_wasm = b.addInstallArtifact(wasm, .{
        .dest_dir = .{ .override = .{ .custom = "web" } },
    });
    web.dependOn(&install_wasm.step);
    web.dependOn(&b.addInstallDirectory(.{
        .source_dir = b.path("web"),
        .install_dir = .prefix,
        .install_subdir = "web",
    }).step);

    // GLFW, Vulkan and SDL3 headers, translated to a Zig module named "c".
    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
        .imports = &.{.{ .name = "c", .module = c.createModule() }},
    });
    exe_mod.linkSystemLibrary("glfw", .{});
    exe_mod.linkSystemLibrary("vulkan", .{});
    exe_mod.linkSystemLibrary("sdl3", .{});

    const imgui = b.dependency("imgui", .{});
    const atlas = bakeAtlas(b, imgui);
    exe_mod.addAnonymousImport("ui.atlas", .{ .root_source_file = atlas });
    exe_mod.addIncludePath(imgui.path(""));
    exe_mod.addCMacro("GLFW_INCLUDE_NONE", "1");
    exe_mod.addCSourceFiles(.{
        .root = imgui.path(""),
        .files = &.{
            "imgui.cpp",
            "imgui_draw.cpp",
            "imgui_tables.cpp",
            "imgui_widgets.cpp",
            "backends/imgui_impl_glfw.cpp",
            "backends/imgui_impl_vulkan.cpp",
        },
    });
    exe_mod.addCSourceFile(.{ .file = b.path("src/imgui_bindings.cpp") });

    // Compile each GLSL shader to SPIR-V with glslc and embed it by name.
    for ([_][]const u8{ "flat.vert", "flat.frag", "ui.vert", "ui.frag" }) |name| {
        const glslc = b.addSystemCommand(&.{ "glslc", "--target-env=vulkan1.3", "-O", "-o" });
        const spv = glslc.addOutputFileArg(b.fmt("{s}.spv", .{name}));
        glslc.addFileArg(b.path(b.fmt("shaders/{s}", .{name})));
        exe_mod.addAnonymousImport(b.fmt("{s}.spv", .{name}), .{ .root_source_file = spv });
    }

    const exe = b.addExecutable(.{ .name = "mini-fever", .root_module = exe_mod });
    b.installArtifact(exe);
    b.installFile("assets/OFL.txt", "share/mini-fever/OFL.txt");

    const client = b.addExecutable(.{
        .name = "mini-fever-debug",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/debug_client.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    b.installArtifact(client);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Play mini-fever").dependOn(&run_cmd.step);

    // The scene and simulation tests run without a GPU or display.
    const coverage = b.option(bool, "coverage", "Instrument tests for zig-cov") orelse false;
    const sim_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
        // The built-in runner supplies the fuzz callbacks required by zig-cov.
        .test_runner = if (coverage) null else .{
            .path = b.path("src/test_runner.zig"),
            .mode = .simple,
        },
    });
    sim_tests.root_module.addAnonymousImport("ui.atlas", .{ .root_source_file = atlas });
    if (coverage) {
        const runtime = b.option([]const u8, "coverage-rt", "Path to zig-cov-rt.o") orelse
            @panic("Run zig-cov test to supply the coverage runtime");
        sim_tests.use_llvm = true;
        sim_tests.root_module.fuzz = true;
        sim_tests.root_module.addObjectFile(.{ .cwd_relative = runtime });
    }
    const test_step = b.step("test", "Run simulation tests");
    test_step.dependOn(&b.addRunArtifact(sim_tests).step);
    if (!coverage) {
        // Like the pinned Zig runner, src/test_runner.zig must fail a run that logs an error,
        // and pass one that only logs a warning, which TEST_FILTER selects here.
        const runner_check = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/test_runner_check.zig"),
                .target = target,
                .optimize = optimize,
            }),
            .test_runner = .{
                .path = b.path("src/test_runner.zig"),
                .mode = .simple,
            },
        });
        const run_error_log = b.addRunArtifact(runner_check);
        run_error_log.removeEnvironmentVariable("TEST_FILTER");
        run_error_log.removeEnvironmentVariable("TEST_FAIL_FIRST");
        run_error_log.expectStdErrMatch("[default] (err): runner check: error-level log");
        run_error_log.expectStdErrMatch("\"logs an error but returns success\" - Logged errors");
        run_error_log.expectStdErrMatch("1 of 2 tests passed");
        run_error_log.expectExitCode(1);
        test_step.dependOn(&run_error_log.step);

        // The test that logs an error counts as failed, so TEST_FAIL_FIRST stops after it.
        const run_fail_first = b.addRunArtifact(runner_check);
        run_fail_first.removeEnvironmentVariable("TEST_FILTER");
        run_fail_first.setEnvironmentVariable("TEST_FAIL_FIRST", "true");
        run_fail_first.expectStdErrMatch("0 of 1 test passed");
        run_fail_first.expectExitCode(1);
        test_step.dependOn(&run_fail_first.step);

        const run_warning_log = b.addRunArtifact(runner_check);
        run_warning_log.setEnvironmentVariable("TEST_FILTER", "logs a warning");
        run_warning_log.expectStdErrMatch("[default] (warn): runner check: warning-level log");
        run_warning_log.expectExitCode(0);
        test_step.dependOn(&run_warning_log.step);

        // The runner must also fail a run whose setup or teardown hooks leak, with every test
        // passing, and pass one whose hooks free what they allocate.
        const hooks_check = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/test_runner_hooks_check.zig"),
                .target = target,
                .optimize = optimize,
            }),
            .test_runner = .{
                .path = b.path("src/test_runner.zig"),
                .mode = .simple,
            },
        });
        for ([_][]const u8{ "none", "setup", "teardown" }) |leak_phase| {
            const run_hooks = b.addRunArtifact(hooks_check);
            run_hooks.removeEnvironmentVariable("TEST_FILTER");
            run_hooks.setEnvironmentVariable("LEAK_PHASE", leak_phase);
            run_hooks.expectStdErrMatch("1 of 1 test passed");
            if (std.mem.eql(u8, leak_phase, "none")) {
                run_hooks.expectExitCode(0);
            } else {
                run_hooks.expectStdErrMatch(b.fmt("{s} hooks - Memory Leak", .{leak_phase}));
                run_hooks.expectExitCode(1);
            }
            test_step.dependOn(&run_hooks.step);
        }
    }
}

/// Only the host tool parses fonts and SVGs. Neither parser ships with the player UI.
fn bakeAtlas(b: *std.Build, imgui: *std.Build.Dependency) std.Build.LazyPath {
    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/bake.h"),
        .target = b.graph.host,
        .optimize = .safe,
    });
    const tool = b.addExecutable(.{
        .name = "bake-atlas",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bake.zig"),
            .target = b.graph.host,
            .optimize = .safe,
            .link_libc = true,
            .imports = &.{.{ .name = "raster", .module = headers.createModule() }},
        }),
    });
    const svg = b.dependency("nanosvg", .{});
    for ([_]std.Build.LazyPath{ imgui.path(""), svg.path("src") }) |path| {
        headers.addIncludePath(path);
        tool.root_module.addIncludePath(path);
    }
    tool.root_module.addCSourceFile(.{ .file = b.path("src/bake.c") });
    const run = b.addRunArtifact(tool);
    run.addFileArg(b.path("assets/AtkinsonHyperlegible-Regular.ttf"));
    run.addFileArg(b.path("assets/AtkinsonHyperlegible-Bold.ttf"));
    for (std.enums.values(@import("src/atlas.zig").Icon)) |icon| {
        run.addFileArg(b.path(b.fmt("assets/{s}.svg", .{@tagName(icon)})));
    }
    return run.addOutputFileArg("ui.atlas");
}

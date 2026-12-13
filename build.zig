const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // GLFW and Vulkan C headers, translated to a Zig module named "c".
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
        .imports = &.{.{ .name = "c", .module = c.createModule() }},
    });
    exe_mod.linkSystemLibrary("glfw", .{});
    exe_mod.linkSystemLibrary("vulkan", .{});

    // Compile each GLSL shader to SPIR-V with glslc and embed it by name.
    for ([_][]const u8{ "flat.vert", "flat.frag" }) |name| {
        const glslc = b.addSystemCommand(&.{ "glslc", "--target-env=vulkan1.3", "-O", "-o" });
        const spv = glslc.addOutputFileArg(b.fmt("{s}.spv", .{name}));
        glslc.addFileArg(b.path(b.fmt("shaders/{s}", .{name})));
        exe_mod.addAnonymousImport(b.fmt("{s}.spv", .{name}), .{ .root_source_file = spv });
    }

    const exe = b.addExecutable(.{ .name = "mini-fever", .root_module = exe_mod });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Play mini-fever").dependOn(&run_cmd.step);

    // The simulation has no C dependencies, so its tests run without a GPU or display.
    const sim_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/sim.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.step("test", "Run simulation tests").dependOn(&b.addRunArtifact(sim_tests).step);
}

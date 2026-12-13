//! Native Developer overlay. Only gameplay frames use Dear ImGui.
const std = @import("std");
const c = @import("c");
const Renderer = @import("vk.zig").Renderer;
const World = @import("sim.zig").World;
const Music = @import("Music.zig");

pub fn init(r: *const Renderer, frames: u32, rendering: c.VkPipelineRenderingCreateInfo) !void {
    c.guiCreateContext();
    errdefer c.guiDestroyContext();
    c.guiSetIniFilename(null);
    c.guiAddFontDefaultVector();
    const title: c.GuiColor = .{ .r = 28, .g = 64, .b = 89, .a = 255 };
    c.guiSetStyle(.{
        .fontSize = 16,
        .rounding = 6,
        .frameX = 6,
        .frameY = 5,
        .windowX = 12,
        .windowY = 6,
        .background = .{ .r = 12, .g = 25, .b = 41, .a = 245 },
        .border = .{ .r = 49, .g = 86, .b = 106, .a = 255 },
        .title = title,
        .titleActive = title,
        .titleCollapsed = title,
    });

    // Install after the game's callbacks so the backend chains to them.
    if (!c.guiGlfwInit(r.window, true)) return error.PanelInitFailed;
    errdefer c.guiGlfwShutdown();
    const vulkan_ready = c.guiVulkanInit(
        c.VK_API_VERSION_1_3,
        r.instance,
        r.physical,
        r.device,
        r.queue_family,
        r.queue,
        frames,
        r.samples,
        &rendering,
    );
    if (!vulkan_ready) return error.PanelInitFailed;
}

/// Rebuilds the overlay pipeline for a new swapchain format. After a failure the overlay
/// must not render again; deinit still releases it.
pub fn setRendering(r: *const Renderer, rendering: c.VkPipelineRenderingCreateInfo) !void {
    if (!c.guiVulkanCreateMainPipeline(r.samples, &rendering)) return error.PanelPipelineFailed;
}

pub fn deinit() void {
    c.guiVulkanShutdown();
    c.guiGlfwShutdown();
    c.guiDestroyContext();
}

/// Return whether the panel owns pointer input, even when collapsed.
pub fn frame(header_bottom: f32, world: *World, music: *Music) bool {
    c.guiVulkanNewFrame();
    c.guiGlfwNewFrame();
    c.guiNewFrame();
    c.guiSetNextWindowPos(c.guiDisplayWidth() - 14, header_bottom + 8, 1, 0);
    c.guiSetNextWindowSize(244, 0);
    if (c.guiBegin("Developer", true, true)) {
        // ImGui averages GLFW frame times even while simulation time is paused.
        var buf: [64]u8 = undefined;
        const framerate = c.guiFramerate();
        const fps = std.mem.printSentinel(&buf, "{d:.1} FPS", .{framerate}, 0) catch unreachable;
        c.guiAlignTextToFramePadding();
        c.guiTextColored(.{ .r = 114, .g = 230, .b = 198, .a = 255 }, fps);
        c.guiSameLine(108);
        if (c.guiButton("Budget +1000")) world.addBudget();
        c.guiSeparator();
        c.guiSetNextItemWidth(148);
        c.guiSliderInt("Volume", &music.volume, 0, 100, "%d%%", true);
        c.guiCheckbox("Mute music", &music.muted);
    }
    c.guiEnd();
    c.guiRender();
    return c.guiWantCaptureMouse();
}

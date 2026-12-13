//! Vulkan renderer for flat 2D geometry: each frame it draws one list of colored triangles,
//! with 4x multisampling for smooth edges. Uses Vulkan 1.3 dynamic rendering.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const panel = @import("panel.zig");
const Vertex = @import("scene.zig").Vertex;

const log = std.log.scoped(.vk);

const frames_in_flight = 2;
pub const max_vertices = 1 << 18;
const max_images = 8;
/// Each shape is drawn at its own depth and the depth test rejects equal depths, so a
/// translucent shape whose triangles overlap still blends only once.
const depth_format = c.VK_FORMAT_D32_SFLOAT;

/// An offscreen image the renderer draws into each frame.
const Attachment = struct {
    image: c.VkImage = null,
    memory: c.VkDeviceMemory = null,
    view: c.VkImageView = null,
};

const vert_spv align(4) = @embedFile("flat.vert.spv").*;
const frag_spv align(4) = @embedFile("flat.frag.spv").*;

const Frame = struct {
    cmd: c.VkCommandBuffer = null,
    image_available: c.VkSemaphore = null,
    in_flight: c.VkFence = null,
    buffer: c.VkBuffer = null,
    memory: c.VkDeviceMemory = null,
    mapped: [*]Vertex = undefined,
};

fn check(result: c.VkResult) !void {
    if (result == c.VK_SUCCESS) return;
    log.err("Vulkan call failed with VkResult {d}", .{result});
    return error.VulkanFailed;
}

pub const Renderer = struct {
    window: *c.GLFWwindow,
    instance: c.VkInstance = null,
    surface: c.VkSurfaceKHR = null,
    physical: c.VkPhysicalDevice = null,
    device: c.VkDevice = null,
    queue: c.VkQueue = null,
    queue_family: u32 = 0,
    samples: c.VkSampleCountFlagBits = c.VK_SAMPLE_COUNT_1_BIT,

    swapchain: c.VkSwapchainKHR = null,
    format: c.VkFormat = c.VK_FORMAT_UNDEFINED,
    extent: c.VkExtent2D = .{ .width = 0, .height = 0 },
    image_count: u32 = 0,
    images: [max_images]c.VkImage = @splat(null),
    views: [max_images]c.VkImageView = @splat(null),
    render_finished: [max_images]c.VkSemaphore = @splat(null),
    msaa: Attachment = .{},
    depth: Attachment = .{},

    layout: c.VkPipelineLayout = null,
    pipeline: c.VkPipeline = null,
    pool: c.VkCommandPool = null,
    frames: [frames_in_flight]Frame = @splat(.{}),
    frame: usize = 0,
    /// Set when the window was resized, so the swapchain is rebuilt before the next frame.
    resized: bool = false,
    panel_ready: bool = false,

    pub fn init(window: *c.GLFWwindow) !Renderer {
        var r: Renderer = .{ .window = window };
        errdefer r.deinit();
        try r.createInstance();
        try check(c.glfwCreateWindowSurface(r.instance, window, null, &r.surface));
        try r.pickDevice();
        try r.createDevice();
        try r.createSwapchain();
        try r.createPipeline();
        try r.createFrames();
        return r;
    }

    /// Wait until play starts so ImGui never queues title screen input.
    pub fn ensurePanel(r: *Renderer) !void {
        if (r.panel_ready) return;
        try panel.init(r, frames_in_flight, r.renderingInfo());
        r.panel_ready = true;
    }

    fn renderingInfo(r: *const Renderer) c.VkPipelineRenderingCreateInfo {
        return .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
            .colorAttachmentCount = 1,
            .pColorAttachmentFormats = &r.format,
            .depthAttachmentFormat = depth_format,
        };
    }

    pub fn deinit(r: *Renderer) void {
        if (r.device) |dev| {
            _ = c.vkDeviceWaitIdle(dev);
            if (r.panel_ready) panel.deinit();
            for (&r.frames) |*f| {
                c.vkDestroySemaphore(dev, f.image_available, null);
                c.vkDestroyFence(dev, f.in_flight, null);
                c.vkDestroyBuffer(dev, f.buffer, null);
                c.vkFreeMemory(dev, f.memory, null);
            }
            c.vkDestroyCommandPool(dev, r.pool, null);
            c.vkDestroyPipeline(dev, r.pipeline, null);
            c.vkDestroyPipelineLayout(dev, r.layout, null);
            r.destroySwapchainResources();
            c.vkDestroySwapchainKHR(dev, r.swapchain, null);
            c.vkDestroyDevice(dev, null);
        }
        if (r.instance) |inst| {
            c.vkDestroySurfaceKHR(inst, r.surface, null);
            c.vkDestroyInstance(inst, null);
        }
        r.* = .{ .window = r.window };
    }

    fn createInstance(r: *Renderer) !void {
        var ext_count: u32 = 0;
        const glfw_exts = c.glfwGetRequiredInstanceExtensions(&ext_count) orelse return error.NoVulkanSurfaceSupport;
        var exts: [16][*c]const u8 = undefined;
        for (0..ext_count) |i| exts[i] = glfw_exts[i];
        var flags: c.VkInstanceCreateFlags = 0;
        if (builtin.os.tag == .macos) {
            // MoltenVK is a "portability" driver that the loader hides unless asked for.
            exts[ext_count] = "VK_KHR_portability_enumeration";
            ext_count += 1;
            flags |= c.VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
        }

        // Debug builds turn on the validation layer when it is installed.
        const validation: [*c]const u8 = "VK_LAYER_KHRONOS_validation";
        var layer_count: u32 = 0;
        if (builtin.mode == .debug and hasLayer(std.mem.span(validation))) layer_count = 1;

        const app: c.VkApplicationInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pApplicationName = "mini-fever",
            .pEngineName = "mini-fever",
            .apiVersion = c.VK_API_VERSION_1_3,
        };
        try check(c.vkCreateInstance(&.{
            .sType = c.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
            .flags = flags,
            .pApplicationInfo = &app,
            .enabledExtensionCount = ext_count,
            .ppEnabledExtensionNames = &exts,
            .enabledLayerCount = layer_count,
            .ppEnabledLayerNames = &validation,
        }, null, &r.instance));
    }

    fn hasLayer(name: []const u8) bool {
        var props: [64]c.VkLayerProperties = undefined;
        var count: u32 = props.len;
        _ = c.vkEnumerateInstanceLayerProperties(&count, &props);
        for (props[0..count]) |p| {
            if (std.mem.eql(u8, std.mem.sliceTo(&p.layerName, 0), name)) return true;
        }
        return false;
    }

    /// Picks a Vulkan 1.3 device that can draw and present to the window, preferring a discrete GPU.
    fn pickDevice(r: *Renderer) !void {
        var devices: [16]c.VkPhysicalDevice = undefined;
        var count: u32 = devices.len;
        _ = c.vkEnumeratePhysicalDevices(r.instance, &count, &devices);
        var best_score: i32 = -1;
        for (devices[0..count]) |pd| {
            var props: c.VkPhysicalDeviceProperties = undefined;
            c.vkGetPhysicalDeviceProperties(pd, &props);
            if (props.apiVersion < c.VK_API_VERSION_1_3) continue;
            const family = r.findQueueFamily(pd) orelse continue;
            const score: i32 = switch (props.deviceType) {
                c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => 3,
                c.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => 2,
                else => 1,
            };
            if (score <= best_score) continue;
            best_score = score;
            r.physical = pd;
            r.queue_family = family;
            const counts = props.limits.framebufferColorSampleCounts;
            r.samples = if (counts & c.VK_SAMPLE_COUNT_4_BIT != 0) c.VK_SAMPLE_COUNT_4_BIT else c.VK_SAMPLE_COUNT_1_BIT;
            log.info("using {s}", .{std.mem.sliceTo(&props.deviceName, 0)});
        }
        if (r.physical == null) return error.NoSuitableGpu;
    }

    fn findQueueFamily(r: *Renderer, pd: c.VkPhysicalDevice) ?u32 {
        var families: [16]c.VkQueueFamilyProperties = undefined;
        var count: u32 = families.len;
        c.vkGetPhysicalDeviceQueueFamilyProperties(pd, &count, &families);
        for (families[0..count], 0..) |f, i| {
            var present: c.VkBool32 = c.VK_FALSE;
            _ = c.vkGetPhysicalDeviceSurfaceSupportKHR(pd, @intCast(i), r.surface, &present);
            if (f.queueFlags & c.VK_QUEUE_GRAPHICS_BIT != 0 and present == c.VK_TRUE) return @intCast(i);
        }
        return null;
    }

    fn createDevice(r: *Renderer) !void {
        const priority: f32 = 1;
        var exts: [2][*c]const u8 = .{ "VK_KHR_swapchain", "VK_KHR_portability_subset" };
        const ext_count: u32 = if (builtin.os.tag == .macos) 2 else 1;
        var features13: c.VkPhysicalDeviceVulkan13Features = .{
            .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
            .dynamicRendering = c.VK_TRUE,
            .synchronization2 = c.VK_TRUE,
        };
        try check(c.vkCreateDevice(r.physical, &.{
            .sType = c.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
            .pNext = &features13,
            .queueCreateInfoCount = 1,
            .pQueueCreateInfos = &.{
                .sType = c.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                .queueFamilyIndex = r.queue_family,
                .queueCount = 1,
                .pQueuePriorities = &priority,
            },
            .enabledExtensionCount = ext_count,
            .ppEnabledExtensionNames = &exts,
        }, null, &r.device));
        c.vkGetDeviceQueue(r.device, r.queue_family, 0, &r.queue);
    }

    fn createSwapchain(r: *Renderer) !void {
        var caps: c.VkSurfaceCapabilitiesKHR = undefined;
        try check(c.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(r.physical, r.surface, &caps));

        // Colors are authored in sRGB and blended as-is, so a UNORM target shows them unchanged.
        var formats: [32]c.VkSurfaceFormatKHR = undefined;
        var format_count: u32 = formats.len;
        _ = c.vkGetPhysicalDeviceSurfaceFormatsKHR(r.physical, r.surface, &format_count, &formats);
        // Other color spaces (MoltenVK lists extended and HDR ones) need VK_EXT_swapchain_colorspace.
        var chosen = formats[0];
        for (formats[0..format_count]) |f| {
            if (f.colorSpace != c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) continue;
            if (f.format == c.VK_FORMAT_B8G8R8A8_UNORM or f.format == c.VK_FORMAT_R8G8B8A8_UNORM) {
                chosen = f;
                break;
            }
        }
        r.format = chosen.format;

        if (caps.currentExtent.width != std.math.maxInt(u32)) {
            r.extent = caps.currentExtent;
        } else {
            var w: c_int = 0;
            var h: c_int = 0;
            c.glfwGetFramebufferSize(r.window, &w, &h);
            r.extent = .{
                .width = std.math.clamp(@as(u32, @intCast(w)), caps.minImageExtent.width, caps.maxImageExtent.width),
                .height = std.math.clamp(@as(u32, @intCast(h)), caps.minImageExtent.height, caps.maxImageExtent.height),
            };
        }

        var image_count = caps.minImageCount + 1;
        if (caps.maxImageCount != 0) image_count = @min(image_count, caps.maxImageCount);
        image_count = @min(image_count, max_images);

        var composite: c.VkCompositeAlphaFlagBitsKHR = c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
        if (caps.supportedCompositeAlpha & composite == 0) {
            composite = caps.supportedCompositeAlpha & (~caps.supportedCompositeAlpha +% 1);
        }

        const old = r.swapchain;
        try check(c.vkCreateSwapchainKHR(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
            .surface = r.surface,
            .minImageCount = image_count,
            .imageFormat = chosen.format,
            .imageColorSpace = chosen.colorSpace,
            .imageExtent = r.extent,
            .imageArrayLayers = 1,
            .imageUsage = c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
            .imageSharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .preTransform = caps.currentTransform,
            .compositeAlpha = composite,
            .presentMode = c.VK_PRESENT_MODE_FIFO_KHR,
            .clipped = c.VK_TRUE,
            .oldSwapchain = old,
        }, null, &r.swapchain));
        if (old != null) c.vkDestroySwapchainKHR(r.device, old, null);

        r.image_count = max_images;
        try check(c.vkGetSwapchainImagesKHR(r.device, r.swapchain, &r.image_count, &r.images));
        for (0..r.image_count) |i| {
            r.views[i] = try r.createView(r.images[i], r.format, c.VK_IMAGE_ASPECT_COLOR_BIT);
            try check(c.vkCreateSemaphore(r.device, &.{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO }, null, &r.render_finished[i]));
        }

        // The multisampled image is drawn into, then resolved into the swapchain image.
        r.msaa = try r.createAttachment(r.format, c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, c.VK_IMAGE_ASPECT_COLOR_BIT);
        r.depth = try r.createAttachment(depth_format, c.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, c.VK_IMAGE_ASPECT_DEPTH_BIT);
    }

    fn createAttachment(r: *Renderer, format: c.VkFormat, usage: c.VkImageUsageFlags, aspect: c.VkImageAspectFlags) !Attachment {
        var a: Attachment = .{};
        errdefer r.destroyAttachment(a);
        try check(c.vkCreateImage(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = r.extent.width, .height = r.extent.height, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = r.samples,
            .tiling = c.VK_IMAGE_TILING_OPTIMAL,
            .usage = usage | c.VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        }, null, &a.image));
        var requirements: c.VkMemoryRequirements = undefined;
        c.vkGetImageMemoryRequirements(r.device, a.image, &requirements);
        a.memory = try r.allocate(requirements, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
        try check(c.vkBindImageMemory(r.device, a.image, a.memory, 0));
        a.view = try r.createView(a.image, format, aspect);
        return a;
    }

    fn destroyAttachment(r: *Renderer, a: Attachment) void {
        c.vkDestroyImageView(r.device, a.view, null);
        c.vkDestroyImage(r.device, a.image, null);
        c.vkFreeMemory(r.device, a.memory, null);
    }

    fn createView(r: *Renderer, image: c.VkImage, format: c.VkFormat, aspect: c.VkImageAspectFlags) !c.VkImageView {
        var view: c.VkImageView = null;
        try check(c.vkCreateImageView(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .image = image,
            .viewType = c.VK_IMAGE_VIEW_TYPE_2D,
            .format = format,
            .subresourceRange = .{ .aspectMask = aspect, .levelCount = 1, .layerCount = 1 },
        }, null, &view));
        return view;
    }

    fn destroySwapchainResources(r: *Renderer) void {
        for (0..r.image_count) |i| {
            c.vkDestroyImageView(r.device, r.views[i], null);
            c.vkDestroySemaphore(r.device, r.render_finished[i], null);
        }
        r.image_count = 0;
        r.destroyAttachment(r.msaa);
        r.destroyAttachment(r.depth);
        r.msaa = .{};
        r.depth = .{};
    }

    fn recreateSwapchain(r: *Renderer) !void {
        try check(c.vkDeviceWaitIdle(r.device));
        r.destroySwapchainResources();
        try r.createSwapchain();
        r.resized = false;
    }

    fn allocate(r: *Renderer, requirements: c.VkMemoryRequirements, props: c.VkMemoryPropertyFlags) !c.VkDeviceMemory {
        var mem_props: c.VkPhysicalDeviceMemoryProperties = undefined;
        c.vkGetPhysicalDeviceMemoryProperties(r.physical, &mem_props);
        for (0..mem_props.memoryTypeCount) |i| {
            const fits = requirements.memoryTypeBits & (@as(u32, 1) << @intCast(i)) != 0;
            if (!fits or mem_props.memoryTypes[i].propertyFlags & props != props) continue;
            var memory: c.VkDeviceMemory = null;
            try check(c.vkAllocateMemory(r.device, &.{
                .sType = c.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                .allocationSize = requirements.size,
                .memoryTypeIndex = @intCast(i),
            }, null, &memory));
            return memory;
        }
        return error.NoSuitableMemory;
    }

    fn createShader(r: *Renderer, code: []align(4) const u8) !c.VkShaderModule {
        var module: c.VkShaderModule = null;
        try check(c.vkCreateShaderModule(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
            .codeSize = code.len,
            .pCode = @ptrCast(code.ptr),
        }, null, &module));
        return module;
    }

    fn createPipeline(r: *Renderer) !void {
        const push_range: c.VkPushConstantRange = .{ .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT, .size = 16 };
        try check(c.vkCreatePipelineLayout(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
            .pushConstantRangeCount = 1,
            .pPushConstantRanges = &push_range,
        }, null, &r.layout));

        const vert = try r.createShader(&vert_spv);
        defer c.vkDestroyShaderModule(r.device, vert, null);
        const frag = try r.createShader(&frag_spv);
        defer c.vkDestroyShaderModule(r.device, frag, null);
        const stages = [_]c.VkPipelineShaderStageCreateInfo{
            .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_VERTEX_BIT, .module = vert, .pName = "main" },
            .{ .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT, .module = frag, .pName = "main" },
        };
        const binding: c.VkVertexInputBindingDescription = .{ .stride = @sizeOf(Vertex), .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX };
        const attributes = [_]c.VkVertexInputAttributeDescription{
            .{ .location = 0, .format = c.VK_FORMAT_R32G32B32_SFLOAT, .offset = @offsetOf(Vertex, "pos") },
            .{ .location = 1, .format = c.VK_FORMAT_R32G32B32A32_SFLOAT, .offset = @offsetOf(Vertex, "color") },
        };
        const blend: c.VkPipelineColorBlendAttachmentState = .{
            .blendEnable = c.VK_TRUE,
            .srcColorBlendFactor = c.VK_BLEND_FACTOR_SRC_ALPHA,
            .dstColorBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
            .colorBlendOp = c.VK_BLEND_OP_ADD,
            .srcAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE,
            .dstAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
            .alphaBlendOp = c.VK_BLEND_OP_ADD,
            .colorWriteMask = c.VK_COLOR_COMPONENT_R_BIT | c.VK_COLOR_COMPONENT_G_BIT | c.VK_COLOR_COMPONENT_B_BIT | c.VK_COLOR_COMPONENT_A_BIT,
        };
        const dynamic = [_]c.VkDynamicState{ c.VK_DYNAMIC_STATE_VIEWPORT, c.VK_DYNAMIC_STATE_SCISSOR };
        const rendering = r.renderingInfo();
        try check(c.vkCreateGraphicsPipelines(r.device, null, 1, &.{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = &rendering,
            .stageCount = stages.len,
            .pStages = &stages,
            .pVertexInputState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
                .vertexBindingDescriptionCount = 1,
                .pVertexBindingDescriptions = &binding,
                .vertexAttributeDescriptionCount = attributes.len,
                .pVertexAttributeDescriptions = &attributes,
            },
            .pInputAssemblyState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
                .topology = c.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
            },
            .pViewportState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
                .viewportCount = 1,
                .scissorCount = 1,
            },
            .pRasterizationState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
                .polygonMode = c.VK_POLYGON_MODE_FILL,
                .cullMode = c.VK_CULL_MODE_NONE,
                .lineWidth = 1,
            },
            .pMultisampleState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
                .rasterizationSamples = r.samples,
            },
            .pDepthStencilState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
                .depthTestEnable = c.VK_TRUE,
                .depthWriteEnable = c.VK_TRUE,
                .depthCompareOp = c.VK_COMPARE_OP_LESS,
            },
            .pColorBlendState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
                .attachmentCount = 1,
                .pAttachments = &blend,
            },
            .pDynamicState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
                .dynamicStateCount = dynamic.len,
                .pDynamicStates = &dynamic,
            },
            .layout = r.layout,
        }, null, &r.pipeline));
    }

    fn createFrames(r: *Renderer) !void {
        try check(c.vkCreateCommandPool(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            .flags = c.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
            .queueFamilyIndex = r.queue_family,
        }, null, &r.pool));
        for (&r.frames) |*f| {
            try check(c.vkAllocateCommandBuffers(r.device, &.{
                .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                .commandPool = r.pool,
                .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
                .commandBufferCount = 1,
            }, &f.cmd));
            try check(c.vkCreateSemaphore(r.device, &.{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO }, null, &f.image_available));
            try check(c.vkCreateFence(r.device, &.{
                .sType = c.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
                .flags = c.VK_FENCE_CREATE_SIGNALED_BIT,
            }, null, &f.in_flight));

            // Each frame owns a persistently mapped vertex buffer that the CPU refills.
            try check(c.vkCreateBuffer(r.device, &.{
                .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
                .size = max_vertices * @sizeOf(Vertex),
                .usage = c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,
                .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            }, null, &f.buffer));
            var requirements: c.VkMemoryRequirements = undefined;
            c.vkGetBufferMemoryRequirements(r.device, f.buffer, &requirements);
            f.memory = try r.allocate(requirements, c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
            try check(c.vkBindBufferMemory(r.device, f.buffer, f.memory, 0));
            var ptr: ?*anyopaque = null;
            try check(c.vkMapMemory(r.device, f.memory, 0, c.VK_WHOLE_SIZE, 0, &ptr));
            f.mapped = @ptrCast(@alignCast(ptr));
        }
    }

    /// Draws `vertices`, given in world units, scaled to fit `world_size` centered in the window.
    pub fn draw(r: *Renderer, vertices: []const Vertex, world_size: [2]f32, clear: [4]f32) !void {
        var fb_w: c_int = 0;
        var fb_h: c_int = 0;
        c.glfwGetFramebufferSize(r.window, &fb_w, &fb_h);
        if (fb_w == 0 or fb_h == 0) return; // minimized
        if (r.resized or fb_w != r.extent.width or fb_h != r.extent.height) try r.recreateSwapchain();

        const f = &r.frames[r.frame];
        try check(c.vkWaitForFences(r.device, 1, &f.in_flight, c.VK_TRUE, std.math.maxInt(u64)));

        var image_index: u32 = 0;
        const acquired = c.vkAcquireNextImageKHR(r.device, r.swapchain, std.math.maxInt(u64), f.image_available, null, &image_index);
        if (acquired == c.VK_ERROR_OUT_OF_DATE_KHR) return r.recreateSwapchain();
        if (acquired != c.VK_SUBOPTIMAL_KHR) try check(acquired);
        try check(c.vkResetFences(r.device, 1, &f.in_flight));

        const count = @min(vertices.len, max_vertices);
        @memcpy(f.mapped[0..count], vertices[0..count]);

        const cmd = f.cmd;
        try check(c.vkResetCommandBuffer(cmd, 0));
        try check(c.vkBeginCommandBuffer(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        }));

        const color_stage = c.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;
        const color_write = c.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT;
        const depth_stage = c.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT | c.VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT;
        const depth_write = c.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        var depth_barrier = barrier(r.depth.image, depth_stage, depth_write, depth_stage, depth_write | c.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT, c.VK_IMAGE_LAYOUT_UNDEFINED, c.VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL);
        depth_barrier.subresourceRange.aspectMask = c.VK_IMAGE_ASPECT_DEPTH_BIT;
        const to_attachment = [_]c.VkImageMemoryBarrier2{
            barrier(r.msaa.image, color_stage, color_write, color_stage, color_write, c.VK_IMAGE_LAYOUT_UNDEFINED, c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL),
            barrier(r.images[image_index], color_stage, 0, color_stage, color_write, c.VK_IMAGE_LAYOUT_UNDEFINED, c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL),
            depth_barrier,
        };
        c.vkCmdPipelineBarrier2(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = to_attachment.len,
            .pImageMemoryBarriers = &to_attachment,
        });

        const msaa = r.samples != c.VK_SAMPLE_COUNT_1_BIT;
        const attachment: c.VkRenderingAttachmentInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = if (msaa) r.msaa.view else r.views[image_index],
            .imageLayout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .resolveMode = if (msaa) c.VK_RESOLVE_MODE_AVERAGE_BIT else c.VK_RESOLVE_MODE_NONE,
            .resolveImageView = if (msaa) r.views[image_index] else null,
            .resolveImageLayout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp = c.VK_ATTACHMENT_LOAD_OP_CLEAR,
            .storeOp = if (msaa) c.VK_ATTACHMENT_STORE_OP_DONT_CARE else c.VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue = .{ .color = .{ .float32 = clear } },
        };
        const depth_attachment: c.VkRenderingAttachmentInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = r.depth.view,
            .imageLayout = c.VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL,
            .loadOp = c.VK_ATTACHMENT_LOAD_OP_CLEAR,
            .storeOp = c.VK_ATTACHMENT_STORE_OP_DONT_CARE,
            .clearValue = .{ .depthStencil = .{ .depth = 1, .stencil = 0 } },
        };
        c.vkCmdBeginRendering(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_RENDERING_INFO,
            .renderArea = .{ .extent = r.extent },
            .layerCount = 1,
            .colorAttachmentCount = 1,
            .pColorAttachments = &attachment,
            .pDepthAttachment = &depth_attachment,
        });
        const w: f32 = @floatFromInt(r.extent.width);
        const h: f32 = @floatFromInt(r.extent.height);
        c.vkCmdSetViewport(cmd, 0, 1, &.{ .width = w, .height = h, .minDepth = 0, .maxDepth = 1 });
        c.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_GRAPHICS, r.pipeline);

        // Fit the world into the framebuffer and convert to clip space (-1..1).
        const scale = @min(w / world_size[0], h / world_size[1]);
        // Keep zoomed geometry out of the letterbox margins.
        c.vkCmdSetScissor(cmd, 0, 1, &.{
            .offset = .{ .x = @intFromFloat((w - world_size[0] * scale) / 2), .y = @intFromFloat((h - world_size[1] * scale) / 2) },
            .extent = .{ .width = @intFromFloat(@round(world_size[0] * scale)), .height = @intFromFloat(@round(world_size[1] * scale)) },
        });
        const push = [4]f32{
            2 * scale / w,
            2 * scale / h,
            (w - world_size[0] * scale) / w - 1,
            (h - world_size[1] * scale) / h - 1,
        };
        c.vkCmdPushConstants(cmd, r.layout, c.VK_SHADER_STAGE_VERTEX_BIT, 0, @sizeOf(@TypeOf(push)), &push);
        const offset: c.VkDeviceSize = 0;
        c.vkCmdBindVertexBuffers(cmd, 0, 1, &f.buffer, &offset);
        c.vkCmdDraw(cmd, @intCast(count), 1, 0, 0);
        if (r.panel_ready) c.guiVulkanRenderDrawData(cmd);
        c.vkCmdEndRendering(cmd);

        const to_present = barrier(r.images[image_index], color_stage, color_write, c.VK_PIPELINE_STAGE_2_NONE, 0, c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, c.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
        c.vkCmdPipelineBarrier2(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = 1,
            .pImageMemoryBarriers = &to_present,
        });
        try check(c.vkEndCommandBuffer(cmd));

        const wait_stage: c.VkPipelineStageFlags = c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        try check(c.vkQueueSubmit(r.queue, 1, &.{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &f.image_available,
            .pWaitDstStageMask = &wait_stage,
            .commandBufferCount = 1,
            .pCommandBuffers = &cmd,
            .signalSemaphoreCount = 1,
            .pSignalSemaphores = &r.render_finished[image_index],
        }, f.in_flight));

        const presented = c.vkQueuePresentKHR(r.queue, &.{
            .sType = c.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &r.render_finished[image_index],
            .swapchainCount = 1,
            .pSwapchains = &r.swapchain,
            .pImageIndices = &image_index,
        });
        if (presented == c.VK_ERROR_OUT_OF_DATE_KHR or presented == c.VK_SUBOPTIMAL_KHR) {
            r.resized = true;
        } else try check(presented);
        r.frame = (r.frame + 1) % frames_in_flight;
    }

    fn barrier(
        image: c.VkImage,
        src_stage: c.VkPipelineStageFlags2,
        src_access: c.VkAccessFlags2,
        dst_stage: c.VkPipelineStageFlags2,
        dst_access: c.VkAccessFlags2,
        old: c.VkImageLayout,
        new: c.VkImageLayout,
    ) c.VkImageMemoryBarrier2 {
        return .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
            .srcStageMask = src_stage,
            .srcAccessMask = src_access,
            .dstStageMask = dst_stage,
            .dstAccessMask = dst_access,
            .oldLayout = old,
            .newLayout = new,
            .srcQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = c.VK_QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresourceRange = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 },
        };
    }
};

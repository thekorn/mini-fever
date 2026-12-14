//! Vulkan renderer for flat 2D geometry and a second batch of textured UI quads,
//! with 4x multisampling for smooth edges where the device supports it. Uses Vulkan 1.3
//! dynamic rendering.
const std = @import("std");
const assert = std.debug.assert;
const builtin = @import("builtin");
const c = @import("c");
const panel = @import("panel.zig");
const board = @import("board.zig");
const Vertex = board.Vertex;
const Layer = @import("Layer.zig");
const atlas = @import("atlas.zig");

const log = std.log.scoped(.vk);

const frames_in_flight = 2;
const max_images = 8;
/// Each shape is drawn at its own depth and the depth test rejects equal depths, so a
/// translucent shape whose triangles overlap still blends only once. These are the depth
/// formats in order of preference, and Vulkan requires every device to support at least one
/// of them as an attachment. The only other required format, D16_UNORM, steps by 1/65535,
/// which is coarser than a scene layer, so later shapes would tie with earlier ones and fail
/// the depth test.
const depth_formats = [_]c.VkFormat{ c.VK_FORMAT_D32_SFLOAT, c.VK_FORMAT_X8_D24_UNORM_PACK32 };
comptime {
    // Both formats step by about 2^-24 near a depth of 1. Two steps per layer keep rounding
    // of the f32 depth from merging neighboring layers.
    const unorm24_step = 1.0 / @as(f32, (1 << 24) - 1);
    assert(board.layer_depth_step >= 2 * unorm24_step);
}

/// The multisampled color image and the depth image. Both are only drawn into and never
/// stored, so they can stay in transient memory.
const msaa_usage = c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT |
    c.VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT;
const depth_usage = c.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT |
    c.VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT;

/// What the scene and ImGui pipelines bake in. Each swapchain picks it again, since its
/// color format decides which sample counts are possible.
const AttachmentSetup = struct {
    color_format: c.VkFormat,
    depth_format: c.VkFormat,
    samples: c.VkSampleCountFlagBits,
};

const Depth = struct {
    format: c.VkFormat,
    samples: c.VkSampleCountFlagBits,
};

/// Prefers 4x multisampling with any depth format to 1x with the first one: smooth edges are
/// visible, and both formats resolve every layer. `color_counts` and `depth_counts` are the
/// sample counts that the color image and each of depth_formats support; 0 means unsupported.
fn pickDepth(
    color_counts: c.VkSampleCountFlags,
    depth_counts: [depth_formats.len]c.VkSampleCountFlags,
) ?Depth {
    const preferred = [_]c.VkSampleCountFlagBits{
        c.VK_SAMPLE_COUNT_4_BIT,
        c.VK_SAMPLE_COUNT_1_BIT,
    };
    for (preferred) |samples| {
        for (depth_formats, depth_counts) |format, counts| {
            if (color_counts & counts & samples != 0) {
                return .{ .format = format, .samples = samples };
            }
        }
    }
    return null;
}

/// An offscreen image the renderer draws into each frame.
const Attachment = struct {
    image: c.VkImage = null,
    memory: c.VkDeviceMemory = null,
    view: c.VkImageView = null,
};

const vert_spv align(4) = @embedFile("flat.vert.spv").*;
const frag_spv align(4) = @embedFile("flat.frag.spv").*;
const ui_vert_spv align(4) = @embedFile("ui.vert.spv").*;
const ui_frag_spv align(4) = @embedFile("ui.frag.spv").*;

/// Pipeline configuration that never changes. Only the shader modules, sample count and
/// attachment formats are chosen at run time, in createPipeline.
const pipeline_state = struct {
    const push_range: c.VkPushConstantRange = .{
        .stageFlags = c.VK_SHADER_STAGE_VERTEX_BIT,
        .size = 16,
    };
    const binding: c.VkVertexInputBindingDescription = .{
        .stride = @sizeOf(Vertex),
        .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX,
    };
    const attributes = [_]c.VkVertexInputAttributeDescription{ .{
        .location = 0,
        .format = c.VK_FORMAT_R32G32B32_SFLOAT,
        .offset = @offsetOf(Vertex, "pos"),
    }, .{
        .location = 1,
        .format = c.VK_FORMAT_R32G32B32A32_SFLOAT,
        .offset = @offsetOf(Vertex, "color"),
    } };
    const vertex_input: c.VkPipelineVertexInputStateCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        .vertexBindingDescriptionCount = 1,
        .pVertexBindingDescriptions = &binding,
        .vertexAttributeDescriptionCount = attributes.len,
        .pVertexAttributeDescriptions = &attributes,
    };
    const ui_binding: c.VkVertexInputBindingDescription = .{
        .stride = @sizeOf(Layer.Vertex),
        .inputRate = c.VK_VERTEX_INPUT_RATE_VERTEX,
    };
    const ui_attributes = attributes ++ [_]c.VkVertexInputAttributeDescription{.{
        .location = 2,
        .format = c.VK_FORMAT_R32G32B32_SFLOAT,
        .offset = @offsetOf(Layer.Vertex, "sample"),
    }};
    const ui_input: c.VkPipelineVertexInputStateCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        .vertexBindingDescriptionCount = 1,
        .pVertexBindingDescriptions = &ui_binding,
        .vertexAttributeDescriptionCount = ui_attributes.len,
        .pVertexAttributeDescriptions = &ui_attributes,
    };
    comptime {
        assert(@offsetOf(Layer.Vertex, "pos") == @offsetOf(Vertex, "pos"));
        assert(@offsetOf(Layer.Vertex, "color") == @offsetOf(Vertex, "color"));
    }
    const input_assembly: c.VkPipelineInputAssemblyStateCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .topology = c.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
    };
    const viewport: c.VkPipelineViewportStateCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        .viewportCount = 1,
        .scissorCount = 1,
    };
    const rasterization: c.VkPipelineRasterizationStateCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        .polygonMode = c.VK_POLYGON_MODE_FILL,
        .cullMode = c.VK_CULL_MODE_NONE,
        .lineWidth = 1,
    };
    const depth_stencil: c.VkPipelineDepthStencilStateCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
        .depthTestEnable = c.VK_TRUE,
        .depthWriteEnable = c.VK_TRUE,
        .depthCompareOp = c.VK_COMPARE_OP_LESS,
    };
    const blend: c.VkPipelineColorBlendAttachmentState = .{
        .blendEnable = c.VK_TRUE,
        .srcColorBlendFactor = c.VK_BLEND_FACTOR_SRC_ALPHA,
        .dstColorBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .colorBlendOp = c.VK_BLEND_OP_ADD,
        .srcAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE,
        .dstAlphaBlendFactor = c.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        .alphaBlendOp = c.VK_BLEND_OP_ADD,
        .colorWriteMask = c.VK_COLOR_COMPONENT_R_BIT | c.VK_COLOR_COMPONENT_G_BIT |
            c.VK_COLOR_COMPONENT_B_BIT | c.VK_COLOR_COMPONENT_A_BIT,
    };
    const color_blend: c.VkPipelineColorBlendStateCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .attachmentCount = 1,
        .pAttachments = &blend,
    };
    const dynamic_states = [_]c.VkDynamicState{
        c.VK_DYNAMIC_STATE_VIEWPORT,
        c.VK_DYNAMIC_STATE_SCISSOR,
    };
    const dynamic: c.VkPipelineDynamicStateCreateInfo = .{
        .sType = c.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        .dynamicStateCount = dynamic_states.len,
        .pDynamicStates = &dynamic_states,
    };
};

const Buffers = extern struct {
    flat: [board.vertex_count_max]Vertex,
    ui: [Layer.vertex_count_max]Layer.Vertex,
};

const Counts = struct { flat: u32, ui: u32 };

const Frame = struct {
    cmd: c.VkCommandBuffer = null,
    image_available: c.VkSemaphore = null,
    in_flight: c.VkFence = null,
    buffer: c.VkBuffer = null,
    memory: c.VkDeviceMemory = null,
    mapped: *Buffers = undefined,
};

fn check(result: c.VkResult) !void {
    if (result == c.VK_SUCCESS) return;
    log.err("Vulkan call failed with VkResult {d}", .{result});
    return error.VulkanFailed;
}

/// Returns how many entries an enumeration wrote into an array of `capacity` entries.
/// VK_INCOMPLETE means more entries exist than fit; the ones written are valid, so the
/// renderer works with them instead of failing.
fn checkEnumeration(result: c.VkResult, count: u32, capacity: usize, what: []const u8) !u32 {
    if (result == c.VK_INCOMPLETE) {
        log.warn("considering only the first {d} {s}", .{ count, what });
    } else {
        try check(result);
    }
    assert(count <= capacity);
    return count;
}

fn createSemaphore(device: c.VkDevice) !c.VkSemaphore {
    var semaphore: c.VkSemaphore = null;
    const info: c.VkSemaphoreCreateInfo = .{ .sType = c.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
    try check(c.vkCreateSemaphore(device, &info, null, &semaphore));
    return semaphore;
}

pub const Renderer = struct {
    window: *c.GLFWwindow,
    instance: c.VkInstance = null,
    surface: c.VkSurfaceKHR = null,
    physical: c.VkPhysicalDevice = null,
    device: c.VkDevice = null,
    queue: c.VkQueue = null,
    queue_family: u32 = 0,
    /// Chosen together for each swapchain, so that the color and depth images both support
    /// the sample count. Unset until the first swapchain exists.
    samples: c.VkSampleCountFlagBits = 0,
    depth_format: c.VkFormat = c.VK_FORMAT_UNDEFINED,

    /// The device can view an sRGB swapchain image as UNORM (VK_KHR_swapchain_mutable_format).
    mutable_format: bool = false,

    swapchain: c.VkSwapchainKHR = null,
    /// A rebuild keeps this format while the surface still offers it.
    surface_format: c.VkSurfaceFormatKHR = .{
        .format = c.VK_FORMAT_UNDEFINED,
        .colorSpace = c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
    },
    /// The format the swapchain views, the multisampled image and the pipelines use. Colors
    /// are authored and blended as sRGB-encoded values, so an sRGB swapchain is drawn
    /// through a UNORM view: an sRGB attachment would encode them a second time.
    draw_format: c.VkFormat = c.VK_FORMAT_UNDEFINED,
    extent: c.VkExtent2D = .{ .width = 0, .height = 0 },
    image_count: u32 = 0,
    images: [max_images]c.VkImage = @splat(null),
    views: [max_images]c.VkImageView = @splat(null),
    render_finished: [max_images]c.VkSemaphore = @splat(null),
    /// Only needed when the swapchain cannot expose a UNORM view directly.
    resolved: Attachment = .{},
    msaa: Attachment = .{},
    depth: Attachment = .{},

    layout: c.VkPipelineLayout = null,
    pipeline: c.VkPipeline = null,
    ui_pipeline: c.VkPipeline = null,
    texture: Attachment = .{},
    sampler: c.VkSampler = null,
    set_layout: c.VkDescriptorSetLayout = null,
    descriptors: c.VkDescriptorPool = null,
    texture_set: c.VkDescriptorSet = null,
    pool: c.VkCommandPool = null,
    frames: [frames_in_flight]Frame = @splat(.{}),
    frame: usize = 0,
    /// Set when the window was resized, so the swapchain is rebuilt before the next frame.
    resized: bool = false,
    panel_ready: bool = false,

    // Vulkan leaves a create call's output undefined when it fails, so every handle is
    // created into a local and stored only on success. A partial init then holds only real
    // handles or null, and deinit destroys exactly what exists.
    pub fn init(window: *c.GLFWwindow) !Renderer {
        var r: Renderer = .{ .window = window };
        errdefer r.deinit();
        try r.createInstance();
        var surface: c.VkSurfaceKHR = null;
        try check(c.glfwCreateWindowSurface(r.instance, window, null, &surface));
        r.surface = surface;
        try r.pickDevice();
        try r.createDevice();
        try r.createSwapchain();
        try r.createFrames();
        try r.uploadAtlas();
        try r.createDescriptors();
        try r.createPipelineLayout();
        try r.createPipelines();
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
            .pColorAttachmentFormats = &r.draw_format,
            .depthAttachmentFormat = r.depth_format,
        };
    }

    fn attachmentSetup(r: *const Renderer) AttachmentSetup {
        return .{
            .color_format = r.draw_format,
            .depth_format = r.depth_format,
            .samples = r.samples,
        };
    }

    pub fn deinit(r: *Renderer) void {
        if (r.device) |dev| {
            // Teardown cannot fail, so a device that never goes idle is only reported.
            check(c.vkDeviceWaitIdle(dev)) catch log.warn("destroying a busy device", .{});
            if (r.panel_ready) panel.deinit();
            for (&r.frames) |*f| {
                c.vkDestroySemaphore(dev, f.image_available, null);
                c.vkDestroyFence(dev, f.in_flight, null);
                c.vkDestroyBuffer(dev, f.buffer, null);
                c.vkFreeMemory(dev, f.memory, null);
            }
            c.vkDestroyCommandPool(dev, r.pool, null);
            c.vkDestroyPipeline(dev, r.pipeline, null);
            c.vkDestroyPipeline(dev, r.ui_pipeline, null);
            c.vkDestroyPipelineLayout(dev, r.layout, null);
            c.vkDestroyDescriptorPool(dev, r.descriptors, null);
            c.vkDestroyDescriptorSetLayout(dev, r.set_layout, null);
            c.vkDestroySampler(dev, r.sampler, null);
            r.destroyAttachment(&r.texture);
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
        const glfw_exts = c.glfwGetRequiredInstanceExtensions(&ext_count) orelse
            return error.NoVulkanSurfaceSupport;
        var exts: [16][*c]const u8 = undefined;
        // Leave room for the portability extension below.
        if (ext_count + 1 > exts.len) return error.TooManyInstanceExtensions;
        for (0..ext_count) |i| exts[i] = glfw_exts[i];
        var flags: c.VkInstanceCreateFlags = 0;
        if (builtin.target.os.tag == .macos) {
            // MoltenVK is a "portability" driver that the loader hides unless asked for.
            exts[ext_count] = "VK_KHR_portability_enumeration";
            ext_count += 1;
            flags |= c.VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
        }

        // Debug builds turn on the validation layer when it is installed.
        const validation: [*c]const u8 = "VK_LAYER_KHRONOS_validation";
        var layer_count: u32 = 0;
        if (builtin.mode == .debug) {
            if (try hasLayer(std.mem.span(validation))) layer_count = 1;
        }

        const app: c.VkApplicationInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pApplicationName = "mini-fever",
            .pEngineName = "mini-fever",
            .apiVersion = c.VK_API_VERSION_1_3,
        };
        var instance: c.VkInstance = null;
        try check(c.vkCreateInstance(&.{
            .sType = c.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
            .flags = flags,
            .pApplicationInfo = &app,
            .enabledExtensionCount = ext_count,
            .ppEnabledExtensionNames = &exts,
            .enabledLayerCount = layer_count,
            .ppEnabledLayerNames = &validation,
        }, null, &instance));
        r.instance = instance;
    }

    fn hasLayer(name: []const u8) !bool {
        var props: [64]c.VkLayerProperties = undefined;
        var count: u32 = props.len;
        const result = c.vkEnumerateInstanceLayerProperties(&count, &props);
        count = try checkEnumeration(result, count, props.len, "instance layers");
        for (props[0..count]) |p| {
            if (std.mem.eql(u8, std.mem.sliceTo(&p.layerName, 0), name)) return true;
        }
        return false;
    }

    /// Picks a Vulkan 1.3 device that can draw and present to the window,
    /// preferring a discrete GPU.
    fn pickDevice(r: *Renderer) !void {
        var devices: [16]c.VkPhysicalDevice = undefined;
        var count: u32 = devices.len;
        const result = c.vkEnumeratePhysicalDevices(r.instance, &count, &devices);
        count = try checkEnumeration(result, count, devices.len, "GPUs");
        var best_score: i32 = -1;
        for (devices[0..count]) |pd| {
            var props: c.VkPhysicalDeviceProperties = undefined;
            c.vkGetPhysicalDeviceProperties(pd, &props);
            if (props.apiVersion < c.VK_API_VERSION_1_3) continue;
            const family = try r.findQueueFamily(pd) orelse continue;
            const score: i32 = switch (props.deviceType) {
                c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => 3,
                c.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => 2,
                else => 1,
            };
            if (score <= best_score) continue;
            best_score = score;
            r.physical = pd;
            r.queue_family = family;
            log.info("using {s}", .{std.mem.sliceTo(&props.deviceName, 0)});
        }
        if (r.physical == null) return error.NoSuitableGpu;
    }

    fn findQueueFamily(r: *Renderer, pd: c.VkPhysicalDevice) !?u32 {
        var families: [16]c.VkQueueFamilyProperties = undefined;
        var count: u32 = families.len;
        // This query cannot fail: it writes as many families as fit and reports that count.
        c.vkGetPhysicalDeviceQueueFamilyProperties(pd, &count, &families);
        assert(count <= families.len);
        for (families[0..count], 0..) |f, i| {
            const index: u32 = @intCast(i);
            if (f.queueFlags & c.VK_QUEUE_GRAPHICS_BIT == 0) continue;
            var supported: c.VkBool32 = c.VK_FALSE;
            try check(c.vkGetPhysicalDeviceSurfaceSupportKHR(pd, index, r.surface, &supported));
            if (supported == c.VK_TRUE) return index;
        }
        return null;
    }

    fn hasDeviceExtension(r: *const Renderer, name: []const u8) !bool {
        // Mesa's software driver lists 185 device extensions; leave room for larger drivers.
        var props: [512]c.VkExtensionProperties = undefined;
        var count: u32 = props.len;
        const result = c.vkEnumerateDeviceExtensionProperties(r.physical, null, &count, &props);
        count = try checkEnumeration(result, count, props.len, "device extensions");
        for (props[0..count]) |p| {
            if (std.mem.eql(u8, std.mem.sliceTo(&p.extensionName, 0), name)) return true;
        }
        return false;
    }

    fn createDevice(r: *Renderer) !void {
        const priority: f32 = 1;
        var exts: [3][*c]const u8 = .{ "VK_KHR_swapchain", undefined, undefined };
        var ext_count: u32 = 1;
        if (builtin.target.os.tag == .macos) {
            exts[ext_count] = "VK_KHR_portability_subset";
            ext_count += 1;
        }
        // Its other requirements, maintenance2 and image_format_list, are core in 1.3.
        const mutable_format = "VK_KHR_swapchain_mutable_format";
        const mutable_format_supported = try r.hasDeviceExtension(mutable_format);
        if (mutable_format_supported) {
            exts[ext_count] = mutable_format;
            ext_count += 1;
        }
        assert(ext_count <= exts.len);
        var features13: c.VkPhysicalDeviceVulkan13Features = .{
            .sType = c.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
            .dynamicRendering = c.VK_TRUE,
            .synchronization2 = c.VK_TRUE,
        };
        var device: c.VkDevice = null;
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
        }, null, &device));
        r.device = device;
        r.mutable_format = mutable_format_supported;
        c.vkGetDeviceQueue(r.device, r.queue_family, 0, &r.queue);
    }

    fn createSwapchain(r: *Renderer) !void {
        // Rebuilding starts from released resources, so no slot can be overwritten while live.
        assert(r.image_count == 0);
        assert(r.msaa.image == null);
        assert(r.depth.image == null);
        assert(r.resolved.image == null);
        var caps: c.VkSurfaceCapabilitiesKHR = undefined;
        try check(c.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(r.physical, r.surface, &caps));
        const transfer_dst = caps.supportedUsageFlags & c.VK_IMAGE_USAGE_TRANSFER_DST_BIT != 0;
        const chosen = try r.chooseSurfaceFormat(r.mutable_format or transfer_dst);
        const draw_format = unormEquivalent(chosen.format) orelse chosen.format;
        const mutable = draw_format != chosen.format and r.mutable_format;
        const copy = draw_format != chosen.format and !r.mutable_format;
        if (copy) assert(transfer_dst);
        if (chosen.format != r.surface_format.format) {
            log.info("swapchain format {d}, drawn as {d}", .{ chosen.format, draw_format });
        }
        r.surface_format = chosen;
        r.draw_format = draw_format;
        const depth = try r.chooseDepth();
        if (depth.format != r.depth_format or depth.samples != r.samples) {
            log.info("depth format {d} at {d}x", .{ depth.format, depth.samples });
        }
        r.depth_format = depth.format;
        r.samples = depth.samples;
        r.extent = r.chooseExtent(caps);

        if (caps.minImageCount > max_images) return error.TooManySwapchainImages;
        var image_count = caps.minImageCount + 1;
        if (caps.maxImageCount != 0) image_count = @min(image_count, caps.maxImageCount);
        image_count = @min(image_count, max_images);

        var composite: c.VkCompositeAlphaFlagBitsKHR = c.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
        if (caps.supportedCompositeAlpha & composite == 0) {
            composite = caps.supportedCompositeAlpha & (~caps.supportedCompositeAlpha +% 1);
        }

        // Creation retires the old swapchain even when it fails, but the old one still has
        // to be destroyed, so it stays in r.swapchain until its replacement exists.
        const old = r.swapchain;
        // A view in another format needs the swapchain to list both formats.
        const view_formats = [2]c.VkFormat{ chosen.format, draw_format };
        const format_list: c.VkImageFormatListCreateInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_FORMAT_LIST_CREATE_INFO,
            .viewFormatCount = view_formats.len,
            .pViewFormats = &view_formats,
        };
        var swapchain: c.VkSwapchainKHR = null;
        try check(c.vkCreateSwapchainKHR(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
            .pNext = if (mutable) &format_list else null,
            .flags = if (mutable) c.VK_SWAPCHAIN_CREATE_MUTABLE_FORMAT_BIT_KHR else 0,
            .surface = r.surface,
            .minImageCount = image_count,
            .imageFormat = chosen.format,
            .imageColorSpace = chosen.colorSpace,
            .imageExtent = r.extent,
            .imageArrayLayers = 1,
            .imageUsage = if (copy)
                c.VK_IMAGE_USAGE_TRANSFER_DST_BIT
            else
                c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
            .imageSharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .preTransform = caps.currentTransform,
            .compositeAlpha = composite,
            .presentMode = c.VK_PRESENT_MODE_FIFO_KHR,
            .clipped = c.VK_TRUE,
            .oldSwapchain = old,
        }, null, &swapchain));
        if (old != null) c.vkDestroySwapchainKHR(r.device, old, null);
        r.swapchain = swapchain;

        if (copy) {
            r.resolved = try r.createAttachment(
                r.extent,
                draw_format,
                c.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | c.VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
                c.VK_IMAGE_ASPECT_COLOR_BIT,
                c.VK_SAMPLE_COUNT_1_BIT,
            );
        }
        try r.createSwapchainImages();
        r.msaa = try r.createAttachment(
            r.extent,
            r.draw_format,
            msaa_usage,
            c.VK_IMAGE_ASPECT_COLOR_BIT,
            r.samples,
        );
        r.depth = try r.createAttachment(
            r.extent,
            r.depth_format,
            depth_usage,
            c.VK_IMAGE_ASPECT_DEPTH_BIT,
            r.samples,
        );
    }

    /// Picks for the current color format, since a rebuild can change it and with it the
    /// sample counts the multisampled color image allows.
    fn chooseDepth(r: *const Renderer) !Depth {
        const color_counts = try r.attachmentSampleCounts(r.draw_format, msaa_usage);
        var depth_counts: [depth_formats.len]c.VkSampleCountFlags = undefined;
        for (depth_formats, &depth_counts) |format, *counts| {
            counts.* = try r.attachmentSampleCounts(format, depth_usage);
        }
        return pickDepth(color_counts, depth_counts) orelse error.NoDepthFormat;
    }

    /// Returns the sample counts of a 2D attachment image in `format`, or 0 when the device
    /// cannot create one with `usage`.
    fn attachmentSampleCounts(
        r: *const Renderer,
        format: c.VkFormat,
        usage: c.VkImageUsageFlags,
    ) !c.VkSampleCountFlags {
        var props: c.VkImageFormatProperties = undefined;
        const result = c.vkGetPhysicalDeviceImageFormatProperties(
            r.physical,
            format,
            c.VK_IMAGE_TYPE_2D,
            c.VK_IMAGE_TILING_OPTIMAL,
            usage,
            0,
            &props,
        );
        if (result == c.VK_ERROR_FORMAT_NOT_SUPPORTED) return 0;
        try check(result);
        // Vulkan allows single sampling in every supported attachment format.
        assert(props.sampleCounts & c.VK_SAMPLE_COUNT_1_BIT != 0);
        return props.sampleCounts;
    }

    /// An sRGB image needs a mutable view or a byte copy to avoid encoding the colors twice.
    fn chooseSurfaceFormat(r: *const Renderer, can_use_srgb: bool) !c.VkSurfaceFormatKHR {
        // MoltenVK lists every format in every color space, 60 on an M-series Mac.
        var formats: [128]c.VkSurfaceFormatKHR = undefined;
        var count: u32 = formats.len;
        const result =
            c.vkGetPhysicalDeviceSurfaceFormatsKHR(r.physical, r.surface, &count, &formats);
        count = try checkEnumeration(result, count, formats.len, "surface formats");
        if (count == 0) return error.NoSurfaceFormat;
        return pickSurfaceFormat(formats[0..count], r.surface_format, can_use_srgb) orelse
            error.NoUnormPresentationPath;
    }

    /// Prefer the current format only while it remains usable. A rebuild can lose transfer
    /// support without dropping the old format from the list.
    fn pickSurfaceFormat(
        formats: []const c.VkSurfaceFormatKHR,
        current: c.VkSurfaceFormatKHR,
        can_use_srgb: bool,
    ) ?c.VkSurfaceFormatKHR {
        assert(formats.len > 0);
        var unorm: ?c.VkSurfaceFormatKHR = null;
        var srgb: ?c.VkSurfaceFormatKHR = null;
        var fallback: ?c.VkSurfaceFormatKHR = null;
        for (formats) |f| {
            // Other color spaces require VK_EXT_swapchain_colorspace.
            if (f.colorSpace != c.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) continue;
            if (f.format == c.VK_FORMAT_UNDEFINED) continue;
            if (unormEquivalent(f.format) != null) {
                if (!can_use_srgb) continue;
                if (srgb == null) srgb = f;
            } else if (f.format == c.VK_FORMAT_B8G8R8A8_UNORM or
                f.format == c.VK_FORMAT_R8G8B8A8_UNORM)
            {
                if (unorm == null) unorm = f;
            } else if (fallback == null) {
                fallback = f;
            }
            if (f.format == current.format and f.colorSpace == current.colorSpace) return f;
        }
        return unorm orelse srgb orelse fallback;
    }

    /// Returns the UNORM format with the same layout as an sRGB swapchain format, or null for
    /// a format that stores values unchanged.
    fn unormEquivalent(format: c.VkFormat) ?c.VkFormat {
        return switch (format) {
            c.VK_FORMAT_B8G8R8A8_SRGB => c.VK_FORMAT_B8G8R8A8_UNORM,
            c.VK_FORMAT_R8G8B8A8_SRGB => c.VK_FORMAT_R8G8B8A8_UNORM,
            c.VK_FORMAT_A8B8G8R8_SRGB_PACK32 => c.VK_FORMAT_A8B8G8R8_UNORM_PACK32,
            else => null,
        };
    }

    /// Surfaces that leave the size to the swapchain get the framebuffer size, within limits.
    fn chooseExtent(r: *const Renderer, caps: c.VkSurfaceCapabilitiesKHR) c.VkExtent2D {
        if (caps.currentExtent.width != std.math.maxInt(u32)) return caps.currentExtent;
        var w: c_int = 0;
        var h: c_int = 0;
        c.glfwGetFramebufferSize(r.window, &w, &h);
        const min = caps.minImageExtent;
        const max = caps.maxImageExtent;
        return .{
            .width = std.math.clamp(@as(u32, @intCast(w)), min.width, max.width),
            .height = std.math.clamp(@as(u32, @intCast(h)), min.height, max.height),
        };
    }

    fn createSwapchainImages(r: *Renderer) !void {
        var count: u32 = 0;
        try check(c.vkGetSwapchainImagesKHR(r.device, r.swapchain, &count, null));
        // Acquire may return any of the images, so each needs a slot: dropping the extra
        // ones would leave indices without a view or semaphore.
        if (count > max_images) return error.TooManySwapchainImages;
        try check(c.vkGetSwapchainImagesKHR(r.device, r.swapchain, &count, &r.images));
        const format = r.draw_format;
        for (0..count) |i| {
            if (r.resolved.image == null) {
                r.views[i] = try r.createView(r.images[i], format, c.VK_IMAGE_ASPECT_COLOR_BIT);
            }
            r.render_finished[i] = try createSemaphore(r.device);
        }
        r.image_count = count;
    }

    fn createAttachment(
        r: *Renderer,
        extent: c.VkExtent2D,
        format: c.VkFormat,
        usage: c.VkImageUsageFlags,
        aspect: c.VkImageAspectFlags,
        samples: c.VkSampleCountFlagBits,
    ) !Attachment {
        var a: Attachment = .{};
        errdefer r.destroyAttachment(&a);
        var image: c.VkImage = null;
        try check(c.vkCreateImage(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = c.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = extent.width, .height = extent.height, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = samples,
            .tiling = c.VK_IMAGE_TILING_OPTIMAL,
            .usage = usage,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
            .initialLayout = c.VK_IMAGE_LAYOUT_UNDEFINED,
        }, null, &image));
        a.image = image;
        var requirements: c.VkMemoryRequirements = undefined;
        c.vkGetImageMemoryRequirements(r.device, a.image, &requirements);
        a.memory = try r.allocate(requirements, c.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
        try check(c.vkBindImageMemory(r.device, a.image, a.memory, 0));
        a.view = try r.createView(a.image, format, aspect);
        return a;
    }

    fn destroyAttachment(r: *Renderer, a: *Attachment) void {
        c.vkDestroyImageView(r.device, a.view, null);
        c.vkDestroyImage(r.device, a.image, null);
        c.vkFreeMemory(r.device, a.memory, null);
        a.* = .{};
    }

    fn createView(
        r: *Renderer,
        image: c.VkImage,
        format: c.VkFormat,
        aspect: c.VkImageAspectFlags,
    ) !c.VkImageView {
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

    /// Clears every slot as it goes, so a rebuild that fails partway leaves only new handles
    /// or null behind, and deinit never destroys a handle twice.
    fn destroySwapchainResources(r: *Renderer) void {
        for (&r.images, &r.views, &r.render_finished) |*image, *view, *semaphore| {
            c.vkDestroyImageView(r.device, view.*, null);
            c.vkDestroySemaphore(r.device, semaphore.*, null);
            view.* = null;
            semaphore.* = null;
            image.* = null; // Owned by the swapchain.
        }
        r.image_count = 0;
        r.destroyAttachment(&r.resolved);
        r.destroyAttachment(&r.msaa);
        r.destroyAttachment(&r.depth);
    }

    /// A failure leaves every handle live or null, so deinit stays safe, but the renderer
    /// must not draw again.
    fn recreateSwapchain(r: *Renderer) !void {
        try check(c.vkDeviceWaitIdle(r.device));
        const previous = r.attachmentSetup();
        r.destroySwapchainResources();
        try r.createSwapchain();
        if (!std.meta.eql(r.attachmentSetup(), previous)) try r.changeAttachments(previous);
        r.resized = false;
    }

    /// The pipelines bake in the attachment formats and sample count, so a change replaces
    /// them. Runs on an idle device.
    fn changeAttachments(r: *Renderer, previous: AttachmentSetup) !void {
        assert(!std.meta.eql(r.attachmentSetup(), previous));
        try r.createPipelines();
        if (!r.panel_ready) return; // ensurePanel builds it for the current attachments.
        panel.setRendering(r, r.renderingInfo()) catch |err| {
            // The overlay has no pipeline now, so release it rather than leave it drawable.
            panel.deinit();
            r.panel_ready = false;
            return err;
        };
    }

    fn allocate(
        r: *Renderer,
        requirements: c.VkMemoryRequirements,
        props: c.VkMemoryPropertyFlags,
    ) !c.VkDeviceMemory {
        var mem_props: c.VkPhysicalDeviceMemoryProperties = undefined;
        c.vkGetPhysicalDeviceMemoryProperties(r.physical, &mem_props);
        assert(mem_props.memoryTypeCount <= mem_props.memoryTypes.len);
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

    /// The first frame is idle at startup, so its mapped buffer doubles as staging memory.
    fn uploadAtlas(r: *Renderer) !void {
        r.texture = try r.createAttachment(
            .{ .width = atlas.width, .height = atlas.height },
            c.VK_FORMAT_R8_UNORM,
            c.VK_IMAGE_USAGE_SAMPLED_BIT | c.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
            c.VK_IMAGE_ASPECT_COLOR_BIT,
            c.VK_SAMPLE_COUNT_1_BIT,
        );
        const f = &r.frames[0];
        const pixels = &atlas.embedded.pixels;
        @memcpy(std.mem.asBytes(f.mapped)[0..pixels.len], pixels);
        const cmd = f.cmd;
        try check(c.vkBeginCommandBuffer(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        }));
        const image = r.texture.image;
        const write = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
        const to_copy = barrier(
            image,
            c.VK_PIPELINE_STAGE_2_NONE,
            0,
            copy_stage,
            c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            c.VK_IMAGE_LAYOUT_UNDEFINED,
            write,
        );
        c.vkCmdPipelineBarrier2(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = 1,
            .pImageMemoryBarriers = &to_copy,
        });
        c.vkCmdCopyBufferToImage(cmd, f.buffer, image, write, 1, &.{
            .imageSubresource = .{ .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = 1 },
            .imageExtent = .{ .width = atlas.width, .height = atlas.height, .depth = 1 },
        });
        const to_read = barrier(
            image,
            copy_stage,
            c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
            c.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT,
            c.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT,
            write,
            c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        );
        c.vkCmdPipelineBarrier2(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = 1,
            .pImageMemoryBarriers = &to_read,
        });
        try check(c.vkEndCommandBuffer(cmd));
        try check(c.vkQueueSubmit(r.queue, 1, &.{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .commandBufferCount = 1,
            .pCommandBuffers = &cmd,
        }, null));
        try check(c.vkQueueWaitIdle(r.queue));
    }

    fn createDescriptors(r: *Renderer) !void {
        var sampler: c.VkSampler = null;
        try check(c.vkCreateSampler(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
            .magFilter = c.VK_FILTER_LINEAR,
            .minFilter = c.VK_FILTER_LINEAR,
        }, null, &sampler));
        r.sampler = sampler;
        const kind = c.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
        var layout: c.VkDescriptorSetLayout = null;
        try check(c.vkCreateDescriptorSetLayout(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
            .bindingCount = 1,
            .pBindings = &.{
                .descriptorType = kind,
                .descriptorCount = 1,
                .stageFlags = c.VK_SHADER_STAGE_FRAGMENT_BIT,
            },
        }, null, &layout));
        r.set_layout = layout;
        var pool: c.VkDescriptorPool = null;
        try check(c.vkCreateDescriptorPool(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
            .maxSets = 1,
            .poolSizeCount = 1,
            .pPoolSizes = &.{ .type = kind, .descriptorCount = 1 },
        }, null, &pool));
        r.descriptors = pool;
        var set: c.VkDescriptorSet = null;
        try check(c.vkAllocateDescriptorSets(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = pool,
            .descriptorSetCount = 1,
            .pSetLayouts = &layout,
        }, &set));
        r.texture_set = set;
        c.vkUpdateDescriptorSets(r.device, 1, &.{
            .sType = c.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = set,
            .descriptorCount = 1,
            .descriptorType = kind,
            .pImageInfo = &.{
                .sampler = sampler,
                .imageView = r.texture.view,
                .imageLayout = c.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            },
        }, 0, null);
    }

    /// Both pipelines share the same projection and layout across resizes.
    fn createPipelineLayout(r: *Renderer) !void {
        assert(r.layout == null);
        var layout: c.VkPipelineLayout = null;
        try check(c.vkCreatePipelineLayout(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
            .setLayoutCount = 1,
            .pSetLayouts = &r.set_layout,
            .pushConstantRangeCount = 1,
            .pPushConstantRanges = &pipeline_state.push_range,
        }, null, &layout));
        r.layout = layout;
    }

    fn createPipelines(r: *Renderer) !void {
        const flat = try r.createPipeline(false);
        errdefer c.vkDestroyPipeline(r.device, flat, null);
        const ui = try r.createPipeline(true);
        c.vkDestroyPipeline(r.device, r.pipeline, null);
        c.vkDestroyPipeline(r.device, r.ui_pipeline, null);
        r.pipeline = flat;
        r.ui_pipeline = ui;
    }

    fn createPipeline(r: *Renderer, comptime textured: bool) !c.VkPipeline {
        assert(r.layout != null);
        assert(r.depth_format != c.VK_FORMAT_UNDEFINED);
        assert(r.samples != 0);
        const vert = try r.createShader(if (textured) &ui_vert_spv else &vert_spv);
        defer c.vkDestroyShaderModule(r.device, vert, null);
        const frag = try r.createShader(if (textured) &ui_frag_spv else &frag_spv);
        defer c.vkDestroyShaderModule(r.device, frag, null);
        const stages = [_]c.VkPipelineShaderStageCreateInfo{ .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = c.VK_SHADER_STAGE_VERTEX_BIT,
            .module = vert,
            .pName = "main",
        }, .{
            .sType = c.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = c.VK_SHADER_STAGE_FRAGMENT_BIT,
            .module = frag,
            .pName = "main",
        } };
        const rendering = r.renderingInfo();
        // Flat geometry can hide labels. Glyph padding must never occlude adjacent glyphs.
        var depth = pipeline_state.depth_stencil;
        if (textured) depth.depthWriteEnable = c.VK_FALSE;
        const input = if (textured) &pipeline_state.ui_input else &pipeline_state.vertex_input;
        var pipeline: c.VkPipeline = null;
        try check(c.vkCreateGraphicsPipelines(r.device, null, 1, &.{
            .sType = c.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = &rendering,
            .stageCount = stages.len,
            .pStages = &stages,
            .pVertexInputState = input,
            .pInputAssemblyState = &pipeline_state.input_assembly,
            .pViewportState = &pipeline_state.viewport,
            .pRasterizationState = &pipeline_state.rasterization,
            .pMultisampleState = &.{
                .sType = c.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
                .rasterizationSamples = r.samples,
            },
            .pDepthStencilState = &depth,
            .pColorBlendState = &pipeline_state.color_blend,
            .pDynamicState = &pipeline_state.dynamic,
            .layout = r.layout,
        }, null, &pipeline));
        return pipeline;
    }

    fn createFrames(r: *Renderer) !void {
        var pool: c.VkCommandPool = null;
        try check(c.vkCreateCommandPool(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            .flags = c.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
            .queueFamilyIndex = r.queue_family,
        }, null, &pool));
        r.pool = pool;
        for (&r.frames) |*f| try r.createFrame(f);
    }

    fn createFrame(r: *Renderer, f: *Frame) !void {
        // Command buffers are freed with the pool, so a partial frame needs no cleanup here.
        var cmd: c.VkCommandBuffer = null;
        try check(c.vkAllocateCommandBuffers(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
            .commandPool = r.pool,
            .level = c.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
            .commandBufferCount = 1,
        }, &cmd));
        f.cmd = cmd;
        f.image_available = try createSemaphore(r.device);
        var fence: c.VkFence = null;
        try check(c.vkCreateFence(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            .flags = c.VK_FENCE_CREATE_SIGNALED_BIT,
        }, null, &fence));
        f.in_flight = fence;

        // Each frame owns a persistently mapped vertex buffer that the CPU refills.
        var buffer: c.VkBuffer = null;
        try check(c.vkCreateBuffer(r.device, &.{
            .sType = c.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .size = @sizeOf(Buffers),
            .usage = c.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT | c.VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
            .sharingMode = c.VK_SHARING_MODE_EXCLUSIVE,
        }, null, &buffer));
        f.buffer = buffer;
        var requirements: c.VkMemoryRequirements = undefined;
        c.vkGetBufferMemoryRequirements(r.device, f.buffer, &requirements);
        const host_memory = c.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
            c.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
        f.memory = try r.allocate(requirements, host_memory);
        try check(c.vkBindBufferMemory(r.device, f.buffer, f.memory, 0));
        var ptr: ?*anyopaque = null;
        try check(c.vkMapMemory(r.device, f.memory, 0, c.VK_WHOLE_SIZE, 0, &ptr));
        f.mapped = @ptrCast(@alignCast(ptr));
    }

    /// Draws `vertices`, given in world units, scaled to fit `world_size` centered in the
    /// window.
    pub fn draw(
        r: *Renderer,
        vertices: []const Vertex,
        ui: []const Layer.Vertex,
        world_size: [2]f32,
        clear: [4]f32,
    ) !void {
        // Callers fill a buffer of the shared budget, so more would be a programming error.
        assert(vertices.len <= board.vertex_count_max);
        assert(ui.len <= Layer.vertex_count_max);
        var fb_w: c_int = 0;
        var fb_h: c_int = 0;
        c.glfwGetFramebufferSize(r.window, &fb_w, &fb_h);
        if (fb_w == 0 or fb_h == 0) return; // minimized
        const resized = fb_w != r.extent.width or fb_h != r.extent.height;
        if (r.resized or resized) try r.recreateSwapchain();

        const f = &r.frames[r.frame];
        try check(c.vkWaitForFences(r.device, 1, &f.in_flight, c.VK_TRUE, std.math.maxInt(u64)));
        const image_index = try r.acquire(f) orelse return r.recreateSwapchain();
        try check(c.vkResetFences(r.device, 1, &f.in_flight));

        @memcpy(f.mapped.flat[0..vertices.len], vertices);
        @memcpy(f.mapped.ui[0..ui.len], ui);
        const counts: Counts = .{ .flat = @intCast(vertices.len), .ui = @intCast(ui.len) };
        try r.record(f, image_index, counts, world_size, clear);
        try r.submit(f, image_index);
        try r.present(image_index);
        r.frame = (r.frame + 1) % frames_in_flight;
    }

    /// Returns the acquired swapchain image, or null when the swapchain is out of date.
    fn acquire(r: *Renderer, f: *const Frame) !?u32 {
        var image_index: u32 = 0;
        const acquired = c.vkAcquireNextImageKHR(
            r.device,
            r.swapchain,
            std.math.maxInt(u64),
            f.image_available,
            null,
            &image_index,
        );
        if (acquired == c.VK_ERROR_OUT_OF_DATE_KHR) return null;
        if (acquired != c.VK_SUBOPTIMAL_KHR) try check(acquired);
        assert(image_index < r.image_count);
        return image_index;
    }

    fn record(
        r: *Renderer,
        f: *const Frame,
        image_index: u32,
        counts: Counts,
        world_size: [2]f32,
        clear: [4]f32,
    ) !void {
        const cmd = f.cmd;
        try check(c.vkResetCommandBuffer(cmd, 0));
        try check(c.vkBeginCommandBuffer(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = c.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        }));
        r.recordToAttachment(cmd, image_index);
        r.recordBeginRendering(cmd, image_index, clear);
        r.recordGeometry(cmd, f.buffer, counts, world_size);
        if (r.panel_ready) c.guiVulkanRenderDrawData(cmd);
        c.vkCmdEndRendering(cmd);

        const copy = r.resolved.image != null;
        if (copy) r.copyToSwapchain(cmd, image_index);
        const to_present = barrier(
            r.images[image_index],
            if (copy) copy_stage else color_stage,
            if (copy) c.VK_ACCESS_2_TRANSFER_WRITE_BIT else color_write,
            c.VK_PIPELINE_STAGE_2_NONE,
            0,
            if (copy)
                c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL
            else
                c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            c.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
        );
        c.vkCmdPipelineBarrier2(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = 1,
            .pImageMemoryBarriers = &to_present,
        });
        try check(c.vkEndCommandBuffer(cmd));
    }

    const color_stage = c.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;
    const color_write = c.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT;
    const copy_stage = c.VK_PIPELINE_STAGE_2_COPY_BIT;

    /// A copy preserves the encoded bytes. A blit would convert them to sRGB again.
    fn copyToSwapchain(r: *const Renderer, cmd: c.VkCommandBuffer, image_index: u32) void {
        const src = r.resolved.image;
        const dst = r.images[image_index];
        const read = c.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
        const write = c.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
        const barriers = [_]c.VkImageMemoryBarrier2{
            barrier(
                src,
                color_stage,
                color_write,
                copy_stage,
                c.VK_ACCESS_2_TRANSFER_READ_BIT,
                c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                read,
            ),
            barrier(
                dst,
                copy_stage,
                0,
                copy_stage,
                c.VK_ACCESS_2_TRANSFER_WRITE_BIT,
                c.VK_IMAGE_LAYOUT_UNDEFINED,
                write,
            ),
        };
        c.vkCmdPipelineBarrier2(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = barriers.len,
            .pImageMemoryBarriers = &barriers,
        });
        const layer: c.VkImageSubresourceLayers = .{
            .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
            .layerCount = 1,
        };
        c.vkCmdCopyImage(cmd, src, read, dst, write, 1, &.{
            .srcSubresource = layer,
            .dstSubresource = layer,
            .extent = .{ .width = r.extent.width, .height = r.extent.height, .depth = 1 },
        });
    }

    /// Moves the color, swapchain and depth images into their attachment layouts.
    fn recordToAttachment(r: *const Renderer, cmd: c.VkCommandBuffer, image_index: u32) void {
        const depth_stage = c.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT |
            c.VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT;
        const depth_write = c.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        const depth_access = depth_write | c.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT;
        var depth_barrier = barrier(
            r.depth.image,
            depth_stage,
            depth_write,
            depth_stage,
            depth_access,
            c.VK_IMAGE_LAYOUT_UNDEFINED,
            c.VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL,
        );
        depth_barrier.subresourceRange.aspectMask = c.VK_IMAGE_ASPECT_DEPTH_BIT;
        const to_attachment = [_]c.VkImageMemoryBarrier2{
            barrier(
                r.msaa.image,
                color_stage,
                color_write,
                color_stage,
                color_write,
                c.VK_IMAGE_LAYOUT_UNDEFINED,
                c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            ),
            barrier(
                r.resolved.image orelse r.images[image_index],
                if (r.resolved.image != null) copy_stage else color_stage,
                0,
                color_stage,
                color_write,
                c.VK_IMAGE_LAYOUT_UNDEFINED,
                c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            ),
            depth_barrier,
        };
        c.vkCmdPipelineBarrier2(cmd, &.{
            .sType = c.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .imageMemoryBarrierCount = to_attachment.len,
            .pImageMemoryBarriers = &to_attachment,
        });
    }

    fn recordBeginRendering(
        r: *const Renderer,
        cmd: c.VkCommandBuffer,
        image_index: u32,
        clear: [4]f32,
    ) void {
        const msaa = r.samples != c.VK_SAMPLE_COUNT_1_BIT;
        const target = r.resolved.view orelse r.views[image_index];
        const attachment: c.VkRenderingAttachmentInfo = .{
            .sType = c.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = if (msaa) r.msaa.view else target,
            .imageLayout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .resolveMode = if (msaa) c.VK_RESOLVE_MODE_AVERAGE_BIT else c.VK_RESOLVE_MODE_NONE,
            .resolveImageView = if (msaa) target else null,
            .resolveImageLayout = c.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp = c.VK_ATTACHMENT_LOAD_OP_CLEAR,
            .storeOp = if (msaa)
                c.VK_ATTACHMENT_STORE_OP_DONT_CARE
            else
                c.VK_ATTACHMENT_STORE_OP_STORE,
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
    }

    /// Fits the world into the framebuffer between letterbox margins and draws the triangles.
    fn recordGeometry(
        r: *const Renderer,
        cmd: c.VkCommandBuffer,
        buffer: c.VkBuffer,
        counts: Counts,
        world_size: [2]f32,
    ) void {
        const w: f32 = @floatFromInt(r.extent.width);
        const h: f32 = @floatFromInt(r.extent.height);
        c.vkCmdSetViewport(cmd, 0, 1, &.{ .width = w, .height = h, .minDepth = 0, .maxDepth = 1 });
        c.vkCmdBindPipeline(cmd, c.VK_PIPELINE_BIND_POINT_GRAPHICS, r.pipeline);

        const scale = @min(w / world_size[0], h / world_size[1]);
        const fit_w = world_size[0] * scale;
        const fit_h = world_size[1] * scale;
        // Keep zoomed geometry out of the letterbox margins.
        c.vkCmdSetScissor(cmd, 0, 1, &.{
            .offset = .{
                .x = @intFromFloat((w - fit_w) / 2),
                .y = @intFromFloat((h - fit_h) / 2),
            },
            .extent = .{
                .width = @intFromFloat(@round(fit_w)),
                .height = @intFromFloat(@round(fit_h)),
            },
        });
        // Converts world units to clip space (-1..1).
        const push = [4]f32{
            2 * scale / w,
            2 * scale / h,
            (w - fit_w) / w - 1,
            (h - fit_h) / h - 1,
        };
        const stage = c.VK_SHADER_STAGE_VERTEX_BIT;
        c.vkCmdPushConstants(cmd, r.layout, stage, 0, @sizeOf(@TypeOf(push)), &push);
        const offset: c.VkDeviceSize = 0;
        c.vkCmdBindVertexBuffers(cmd, 0, 1, &buffer, &offset);
        c.vkCmdDraw(cmd, counts.flat, 1, 0, 0);
        if (counts.ui == 0) return;
        const graphics = c.VK_PIPELINE_BIND_POINT_GRAPHICS;
        c.vkCmdBindPipeline(cmd, graphics, r.ui_pipeline);
        c.vkCmdBindDescriptorSets(cmd, graphics, r.layout, 0, 1, &r.texture_set, 0, null);
        const ui_offset: c.VkDeviceSize = @offsetOf(Buffers, "ui");
        c.vkCmdBindVertexBuffers(cmd, 0, 1, &buffer, &ui_offset);
        c.vkCmdDraw(cmd, counts.ui, 1, 0, 0);
    }

    fn submit(r: *Renderer, f: *const Frame, image_index: u32) !void {
        const wait_stage: c.VkPipelineStageFlags = if (r.resolved.image != null)
            c.VK_PIPELINE_STAGE_TRANSFER_BIT
        else
            c.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        try check(c.vkQueueSubmit(r.queue, 1, &.{
            .sType = c.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &f.image_available,
            .pWaitDstStageMask = &wait_stage,
            .commandBufferCount = 1,
            .pCommandBuffers = &f.cmd,
            .signalSemaphoreCount = 1,
            .pSignalSemaphores = &r.render_finished[image_index],
        }, f.in_flight));
    }

    fn present(r: *Renderer, image_index: u32) !void {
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
        } else {
            try check(presented);
        }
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
            .subresourceRange = .{
                .aspectMask = c.VK_IMAGE_ASPECT_COLOR_BIT,
                .levelCount = 1,
                .layerCount = 1,
            },
        };
    }
};

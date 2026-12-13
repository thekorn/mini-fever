#include "c.h"
#include "imgui.h"
#include "backends/imgui_impl_glfw.h"
#include "backends/imgui_impl_vulkan.h"

static ImVec4 rgba(GuiColor c) { return ImColor(c.r, c.g, c.b, c.a); }

void guiCreateContext() {
    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
}
void guiSetIniFilename(const char *filename) { ImGui::GetIO().IniFilename = filename; }
void guiAddFontDefaultVector() { ImGui::GetIO().Fonts->AddFontDefaultVector(); }
void guiSetStyle(GuiStyle s) {
    auto &style = ImGui::GetStyle();
    style.FontSizeBase = s.fontSize;
    style.WindowRounding = s.rounding;
    style.FramePadding = {s.frameX, s.frameY};
    style.WindowPadding = {s.windowX, s.windowY};
    style.Colors[ImGuiCol_WindowBg] = rgba(s.background);
    style.Colors[ImGuiCol_Border] = rgba(s.border);
    style.Colors[ImGuiCol_TitleBg] = rgba(s.title);
    style.Colors[ImGuiCol_TitleBgActive] = rgba(s.titleActive);
    style.Colors[ImGuiCol_TitleBgCollapsed] = rgba(s.titleCollapsed);
}

// The Vulkan backend reports failed calls only through CheckVkResultFn and otherwise carries
// on, so each step that must succeed clears this, runs, and then reads it.
static VkResult vulkanError = VK_SUCCESS;
static void recordVulkanResult(VkResult result) {
    if (result < 0 && vulkanError == VK_SUCCESS) vulkanError = result;
}
static ImGui_ImplVulkan_PipelineInfo pipelineInfo(VkSampleCountFlagBits samples,
                                                  const VkPipelineRenderingCreateInfo *rendering) {
    ImGui_ImplVulkan_PipelineInfo info{};
    info.MSAASamples = samples;
    info.PipelineRenderingCreateInfo = *rendering;
    return info;
}

bool guiGlfwInit(GLFWwindow *window, bool installCallbacks) {
    return ImGui_ImplGlfw_InitForVulkan(window, installCallbacks);
}
bool guiVulkanInit(uint32_t apiVersion, VkInstance instance, VkPhysicalDevice physical, VkDevice device,
                   uint32_t family, VkQueue queue, uint32_t frames, VkSampleCountFlagBits samples,
                   const VkPipelineRenderingCreateInfo *rendering) {
    ImGui_ImplVulkan_InitInfo info{};
    info.ApiVersion = apiVersion;
    info.Instance = instance;
    info.PhysicalDevice = physical;
    info.Device = device;
    info.QueueFamily = family;
    info.Queue = queue;
    info.DescriptorPoolSize = IMGUI_IMPL_VULKAN_MINIMUM_SAMPLED_IMAGE_POOL_SIZE;
    // The backend rotates vertex buffers by frame, independently of swapchain image order.
    info.MinImageCount = info.ImageCount = frames;
    info.UseDynamicRendering = true;
    info.PipelineInfoMain = pipelineInfo(samples, rendering);
    info.CheckVkResultFn = recordVulkanResult;
    vulkanError = VK_SUCCESS;
    if (!ImGui_ImplVulkan_Init(&info)) return false;
    if (vulkanError == VK_SUCCESS) return true;
    // A failed pipeline is VK_NULL_HANDLE, so shutting down destroys only what exists.
    ImGui_ImplVulkan_Shutdown();
    return false;
}
// Replaces the pipeline when the swapchain format changes; a failure leaves it null.
bool guiVulkanCreateMainPipeline(VkSampleCountFlagBits samples,
                                 const VkPipelineRenderingCreateInfo *rendering) {
    ImGui_ImplVulkan_PipelineInfo info = pipelineInfo(samples, rendering);
    vulkanError = VK_SUCCESS;
    ImGui_ImplVulkan_CreateMainPipeline(&info);
    return vulkanError == VK_SUCCESS;
}

void guiVulkanNewFrame() { ImGui_ImplVulkan_NewFrame(); }
void guiGlfwNewFrame() { ImGui_ImplGlfw_NewFrame(); }
void guiNewFrame() { ImGui::NewFrame(); }
float guiDisplayWidth() { return ImGui::GetIO().DisplaySize.x; }
float guiFramerate() { return ImGui::GetIO().Framerate; }
bool guiWantCaptureMouse() { return ImGui::GetIO().WantCaptureMouse; }
void guiSetNextWindowPos(float x, float y, float pivotX, float pivotY) {
    ImGui::SetNextWindowPos({x, y}, ImGuiCond_Always, {pivotX, pivotY});
}
void guiSetNextWindowSize(float width, float height) { ImGui::SetNextWindowSize({width, height}); }
bool guiBegin(const char *name, bool noMove, bool noResize) {
    return ImGui::Begin(name, nullptr, (noMove ? ImGuiWindowFlags_NoMove : 0) |
                                       (noResize ? ImGuiWindowFlags_NoResize : 0));
}
void guiAlignTextToFramePadding() { ImGui::AlignTextToFramePadding(); }
void guiTextColored(GuiColor color, const char *text) { ImGui::TextColored(rgba(color), "%s", text); }
void guiSameLine(float offset) { ImGui::SameLine(offset); }
bool guiButton(const char *label) { return ImGui::Button(label); }
void guiSeparator() { ImGui::Separator(); }
void guiSetNextItemWidth(float width) { ImGui::SetNextItemWidth(width); }
void guiSliderInt(const char *label, int *value, int minValue, int maxValue, const char *format, bool noInput) {
    ImGui::SliderInt(label, value, minValue, maxValue, format, noInput ? ImGuiSliderFlags_NoInput : 0);
}
void guiCheckbox(const char *label, bool *value) { ImGui::Checkbox(label, value); }
void guiEnd() { ImGui::End(); }
void guiRender() { ImGui::Render(); }
void guiVulkanRenderDrawData(VkCommandBuffer cmd) { ImGui_ImplVulkan_RenderDrawData(ImGui::GetDrawData(), cmd); }
void guiVulkanShutdown() { ImGui_ImplVulkan_Shutdown(); }
void guiGlfwShutdown() { ImGui_ImplGlfw_Shutdown(); }
void guiDestroyContext() { ImGui::DestroyContext(); }

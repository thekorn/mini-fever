#include "c.h"
#include "imgui.h"
#include "backends/imgui_impl_glfw.h"
#include "backends/imgui_impl_vulkan.h"

bool panelInit(GLFWwindow *window, VkInstance instance, VkPhysicalDevice physical, VkDevice device,
               uint32_t family, VkQueue queue, uint32_t frames, VkFormat color, VkFormat depth,
               VkSampleCountFlagBits samples) {
    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGui::GetIO().IniFilename = nullptr;
    ImGui::GetIO().Fonts->AddFontDefaultVector();
    auto &style = ImGui::GetStyle();
    style.FontSizeBase = 16;
    style.WindowRounding = 6;
    style.FramePadding = {6, 5};
    style.WindowPadding = {12, 6};
    style.Colors[ImGuiCol_WindowBg] = ImColor(12, 25, 41, 245);
    style.Colors[ImGuiCol_Border] = ImColor(49, 86, 106);
    style.Colors[ImGuiCol_TitleBg] = style.Colors[ImGuiCol_TitleBgActive] =
        style.Colors[ImGuiCol_TitleBgCollapsed] = ImColor(28, 64, 89);

    // Install after the game's callbacks so the backend chains to them.
    if (!ImGui_ImplGlfw_InitForVulkan(window, true)) return false;
    ImGui_ImplVulkan_InitInfo info{};
    info.ApiVersion = VK_API_VERSION_1_3;
    info.Instance = instance;
    info.PhysicalDevice = physical;
    info.Device = device;
    info.QueueFamily = family;
    info.Queue = queue;
    info.DescriptorPoolSize = IMGUI_IMPL_VULKAN_MINIMUM_SAMPLED_IMAGE_POOL_SIZE;
    // The backend rotates vertex buffers by frame, independently of swapchain image order.
    info.MinImageCount = info.ImageCount = frames;
    info.UseDynamicRendering = true;
    info.PipelineInfoMain.MSAASamples = samples;
    auto &rendering = info.PipelineInfoMain.PipelineRenderingCreateInfo;
    rendering.sType = VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO;
    rendering.colorAttachmentCount = 1;
    rendering.pColorAttachmentFormats = &color;
    rendering.depthAttachmentFormat = depth;
    return ImGui_ImplVulkan_Init(&info);
}

static void beginFrame() {
    ImGui_ImplVulkan_NewFrame();
    ImGui_ImplGlfw_NewFrame();
    ImGui::NewFrame();
}

bool drawTitle();

bool titleFrame() {
    beginFrame();
    bool start = drawTitle();
    ImGui::Render();
    return start;
}

bool panelFrame(float headerBottom, bool *addBudget, int *volume, bool *muted) {
    beginFrame();
    const auto &io = ImGui::GetIO();
    ImGui::SetNextWindowPos({io.DisplaySize.x - 14, headerBottom + 8}, ImGuiCond_Always, {1, 0});
    ImGui::SetNextWindowSize({244, 0});
    if (ImGui::Begin("Developer", nullptr, ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoResize)) {
        // ImGui averages frame times from the GLFW clock, including while paused.
        ImGui::AlignTextToFramePadding();
        ImGui::TextColored(ImColor(114, 230, 198), "%.1f FPS", io.Framerate);
        ImGui::SameLine(108);
        *addBudget = ImGui::Button("Budget +1000");
        ImGui::Separator();
        ImGui::SetNextItemWidth(148);
        ImGui::SliderInt("Volume", volume, 0, 100, "%d%%", ImGuiSliderFlags_NoInput);
        ImGui::Checkbox("Mute music", muted);
    }
    ImGui::End();
    ImGui::Render();
    return io.WantCaptureMouse;
}

void panelDraw(VkCommandBuffer cmd) {
    ImGui_ImplVulkan_RenderDrawData(ImGui::GetDrawData(), cmd);
}

void panelShutdown() {
    if (!ImGui::GetCurrentContext()) return;
    if (ImGui::GetIO().BackendRendererUserData) ImGui_ImplVulkan_Shutdown();
    if (ImGui::GetIO().BackendPlatformUserData) ImGui_ImplGlfw_Shutdown();
    ImGui::DestroyContext();
}

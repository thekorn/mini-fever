#define GLFW_INCLUDE_VULKAN
#include <GLFW/glfw3.h>
#include <stdbool.h>
#ifndef __cplusplus
#include <SDL3/SDL_audio.h>
#include <SDL3/SDL_hints.h>
#include <SDL3/SDL_init.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif
typedef struct { int r, g, b, a; } GuiColor;
typedef struct {
    float fontSize, rounding, frameX, frameY, windowX, windowY;
    GuiColor background, border, title, titleActive, titleCollapsed;
} GuiStyle;
void guiCreateContext(void);
void guiSetIniFilename(const char *filename);
void guiAddFontDefaultVector(void);
void guiSetStyle(GuiStyle style);
bool guiGlfwInit(GLFWwindow *window, bool installCallbacks);
bool guiVulkanInit(uint32_t apiVersion, VkInstance instance, VkPhysicalDevice physical, VkDevice device,
                   uint32_t family, VkQueue queue, uint32_t frames, VkSampleCountFlagBits samples,
                   const VkPipelineRenderingCreateInfo *rendering);
bool guiVulkanCreateMainPipeline(VkSampleCountFlagBits samples,
                                 const VkPipelineRenderingCreateInfo *rendering);
void guiVulkanNewFrame(void);
void guiGlfwNewFrame(void);
void guiNewFrame(void);
float guiDisplayWidth(void);
float guiFramerate(void);
bool guiWantCaptureMouse(void);
void guiSetNextWindowPos(float x, float y, float pivotX, float pivotY);
void guiSetNextWindowSize(float width, float height);
bool guiBegin(const char *name, bool noMove, bool noResize);
void guiAlignTextToFramePadding(void);
void guiTextColored(GuiColor color, const char *text);
void guiSameLine(float offset);
bool guiButton(const char *label);
void guiSeparator(void);
void guiSetNextItemWidth(float width);
void guiSliderInt(const char *label, int *value, int minValue, int maxValue, const char *format, bool noInput);
void guiCheckbox(const char *label, bool *value);
void guiEnd(void);
void guiRender(void);
void guiVulkanRenderDrawData(VkCommandBuffer cmd);
void guiVulkanShutdown(void);
void guiGlfwShutdown(void);
void guiDestroyContext(void);
#ifdef __cplusplus
}
#endif

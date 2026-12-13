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
bool panelInit(GLFWwindow *window, VkInstance instance, VkPhysicalDevice physical, VkDevice device,
               uint32_t family, VkQueue queue, uint32_t frames, VkFormat color, VkFormat depth,
               VkSampleCountFlagBits samples);
bool titleFrame(void);
bool panelFrame(float headerBottom, bool *addBudget, int *volume, bool *muted);
void panelDraw(VkCommandBuffer cmd);
void panelShutdown(void);
#ifdef __cplusplus
}
#endif

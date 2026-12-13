#define GLFW_INCLUDE_VULKAN
#include <GLFW/glfw3.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif
bool panelInit(GLFWwindow *window, VkInstance instance, VkPhysicalDevice physical, VkDevice device,
               uint32_t family, VkQueue queue, uint32_t frames, VkFormat color, VkFormat depth,
               VkSampleCountFlagBits samples);
bool titleFrame(void);
bool panelFrame(float headerBottom, bool *addBudget);
void panelDraw(VkCommandBuffer cmd);
void panelShutdown(void);
#ifdef __cplusplus
}
#endif

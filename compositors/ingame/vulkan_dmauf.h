#pragma once

#include <libdrm/drm_fourcc.h>
#include <vulkan/vulkan.h>
#include <godot_cpp/variant/rid.hpp>
#include <godot_cpp/classes/texture2drd.hpp>
#include <godot_cpp/classes/rendering_device.hpp>
#include <vector>

struct wlr_buffer; // wlroots, opaque ici (défini dans wlroots headers)

namespace godot {

// Holds all Vulkan resources for a single DMA-BUF-imported texture.
// Must be released via VulkanDmaBufImport::release_texture() before
// the backing wlr_buffer is destroyed.
struct VulkanDmaBufTexture {
    RID rid;
    Ref<Texture2DRD> texture;
    VkImage vk_image = VK_NULL_HANDLE;
    VkDeviceMemory vk_memory = VK_NULL_HANDLE;
    VkFence fence = VK_NULL_HANDLE;
    // Buffer client verrouillé (wlr_buffer_lock) dont ce VkImage est le
    // zéro-copy. Déverrouillé (wlr_buffer_unlock) seulement au flush, une
    // fois que le GPU de Godot a fini de l'échantillonner. nullptr pour les
    // buffers offscreen alloués par le compositeur (pas de lock à relâcher).
    wlr_buffer *source = nullptr;
};

// Holds deferred-release resources that must not be destroyed yet
// because Godot may still reference them in in-flight GPU commands.
// A VkFence tracks when the GPU is done with this resource, allowing
// non-blocking checks in flush_pending() instead of a full device stall.
struct PendingRelease {
    RID rid;
    VkImage vk_image = VK_NULL_HANDLE;
    VkDeviceMemory vk_memory = VK_NULL_HANDLE;
    VkFence fence = VK_NULL_HANDLE;
    // Buffer client à déverrouiller quand la texture associée est détruite
    // (voir VulkanDmaBufTexture::source). Nullptr pour les offscreen.
    wlr_buffer *source = nullptr;
};

// Imports DMA-BUF file descriptors into Godot's Vulkan renderer as
// texture RIDs, enabling zero-copy GPU→GPU transfer from the wlroots
// compositor to Godot's rendering pipeline.
//
// The flow is:
//   1. wlroots renders a Wayland surface into a DMA-BUF offscreen buffer
//      (GPU, via EGL/GLES2).
//   2. This class imports the DMA-BUF fd into Vulkan as a VkImage, using
//      VK_KHR_external_memory_fd.
//   3. The VkImage is wrapped in a Godot RID via
//      RenderingDevice::texture_create_from_extension, then in a
//      Texture2DRD which can be used as a standard Texture2D in the scene.
//
// Falls back gracefully: is_available() returns false if the Vulkan device
// or extension is not supported, and import_dma_buf() returns a failed
// VulkanDmaBufTexture on any runtime error.
class VulkanDmaBufImport {
    bool available = false;

    // Vulkan handles obtained from Godot's RenderingDevice.
    // We do NOT own these — Godot manages their lifetime.
    VkInstance vk_instance = VK_NULL_HANDLE;
    VkPhysicalDevice vk_physical_device = VK_NULL_HANDLE;
    VkDevice vk_device = VK_NULL_HANDLE;
    VkQueue vk_queue = VK_NULL_HANDLE;

    // Function pointers loaded via dlopen/dlsym + vkGetDeviceProcAddr.
    PFN_vkGetInstanceProcAddr p_vkGetInstanceProcAddr = nullptr;
    PFN_vkGetDeviceProcAddr p_vkGetDeviceProcAddr = nullptr;

    // Instance-level.
    PFN_vkGetPhysicalDeviceMemoryProperties p_GetPhysicalDeviceMemoryProperties = nullptr;

    // Device-level (core).
    PFN_vkCreateImage p_CreateImage = nullptr;
    PFN_vkDestroyImage p_DestroyImage = nullptr;
    PFN_vkGetImageMemoryRequirements p_GetImageMemoryRequirements = nullptr;
    // Vulkan 1.1 / VK_KHR_get_memory_requirements2 (optionnel) : sert à savoir
    // si le driver exige une allocation dédiée pour l'import (NVIDIA).
    PFN_vkGetImageMemoryRequirements2 p_GetImageMemoryRequirements2 = nullptr;
    PFN_vkAllocateMemory p_AllocateMemory = nullptr;
    PFN_vkFreeMemory p_FreeMemory = nullptr;
    PFN_vkBindImageMemory p_BindImageMemory = nullptr;
    PFN_vkQueueWaitIdle p_QueueWaitIdle = nullptr;
    PFN_vkDeviceWaitIdle p_DeviceWaitIdle = nullptr;
    PFN_vkCreateFence p_CreateFence = nullptr;
    PFN_vkDestroyFence p_DestroyFence = nullptr;
    PFN_vkGetFenceStatus p_GetFenceStatus = nullptr;
    PFN_vkResetFences p_ResetFences = nullptr;
    PFN_vkQueueSubmit p_QueueSubmit = nullptr;

    // Extension: VK_KHR_external_memory_fd.
    PFN_vkGetMemoryFdPropertiesKHR p_GetMemoryFdPropertiesKHR = nullptr;

    VkPhysicalDeviceMemoryProperties mem_properties = {};

    RenderingDevice *rd = nullptr;

    // Resources awaiting deferred destruction (one frame behind).
    std::vector<PendingRelease> pending;

    bool load_function_pointers();
    uint32_t find_memory_type(uint32_t type_bits, uint32_t fd_type_bits);

public:
    // Call once after Godot's RenderingDevice is ready. Returns true if
    // VK_KHR_external_memory_fd is available and all function pointers
    // loaded.
    bool initialize(RenderingDevice *p_rd);

    bool is_available() const { return available; }

    // Import a single-plane DMA-BUF fd into Vulkan and wrap it in a
    // Godot Texture2DRD.  Vulkan takes ownership of a dup() of `fd`.
    // Returns a VulkanDmaBufTexture with vk_image == VK_NULL_HANDLE on
    // failure.
    //
    // `modifier` / `plane_offset` / `plane_stride` proviennent du
    // wlr_dmabuf_attributes du buffer client (chemin zéro-copy). Avec un
    // modifier tiled, l'image est créée en VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
    // (VK_EXT_image_drm_format_modifier) ; les valeurs par défaut (LINEAR + 0)
    // préservent l'ancien comportement pour les buffers offscreen alloués par
    // le compositeur.
    VulkanDmaBufTexture import_dma_buf(int fd, uint32_t width,
                                       uint32_t height, uint32_t drm_format,
                                       uint64_t modifier = DRM_FORMAT_MOD_LINEAR,
                                       uint32_t plane_offset = 0,
                                       uint32_t plane_stride = 0);

    // Release a previously imported texture (RID + VkImage + VkDeviceMemory).
    // Safe to call with a failed/empty VulkanDmaBufTexture.
    // Resources are queued for deferred destruction (one frame behind)
    // to avoid stalling the main thread.
    void release_texture(VulkanDmaBufTexture &tex);

    // Actually destroy resources that were queued for deferred release.
    // Call once per frame, ideally at the start of the frame before
    // any new captures.  Uses per-fence non-blocking checks instead of
    // a global vkDeviceWaitIdle to avoid stalling the main thread.
    void flush_pending();

    // Release all state.  Call during extension shutdown.
    void cleanup();

    // DRM fourcc → Godot RenderingDevice::DataFormat.
    static uint32_t drm_to_rd_format(uint32_t drm_format);
    static bool drm_format_has_undefined_alpha(uint32_t drm_format);
};

} // namespace godot

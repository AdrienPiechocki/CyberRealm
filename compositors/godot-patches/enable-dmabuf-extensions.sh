#!/usr/bin/env bash
# Godot 4.7.2 (Vulkan) : le device n'active que VK_KHR_external_memory_fd.
# L'import zéro-copie de la GDExtension (compositors/ingame/vulkan_dmauf.cpp)
# importe des DMA-BUF (VK_EXT_external_memory_dma_buf) et, pour les buffers
# clients tiled, crée des VkImage en VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT
# (VK_EXT_image_drm_format_modifier). Sans ces extensions activées, ces usages
# sont hors spec : RADV refuse les imports tiled, un pilote strict (NVIDIA)
# peut refuser l'import DMA-BUF tout court. On les demande en optionnel.
# Idempotent. Usage : enable-dmabuf-extensions.sh <godot-src>
set -euo pipefail
f="$1/drivers/vulkan/rendering_device_driver_vulkan.cpp"
anchor='_register_requested_device_extension(VK_KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME, false);'
grep -qF "$anchor" "$f" || { echo "dmabuf-ext: ancre introuvable dans $f — fichier inattendu" >&2; exit 1; }
if ! grep -qF 'VK_EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME' "$f"; then
    perl -0pi -e 's/^([ \t]*)(\Q'"$anchor"'\E)\n/$1$2\n$1\/\/ CyberRealm : import DMA-BUF zéro-copie de la GDExtension (enable-dmabuf-extensions.sh).\n$1_register_requested_device_extension(VK_EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME, false);\n$1_register_requested_device_extension(VK_EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME, false);\n/m' "$f"
fi
n=$(grep -cE '_register_requested_device_extension\(VK_EXT_(EXTERNAL_MEMORY_DMA_BUF|IMAGE_DRM_FORMAT_MODIFIER)_EXTENSION_NAME' "$f")
[[ "$n" -eq 2 ]] || { echo "dmabuf-ext: $n/2 extensions enregistrées — fichier inattendu" >&2; exit 1; }

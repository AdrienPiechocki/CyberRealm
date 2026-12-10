#include "wlr_compositor.h"
#include "wlr_layer_shell_helpers.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/classes/rendering_device.hpp>
#include <godot_cpp/classes/viewport.hpp>
#include <godot_cpp/classes/os.hpp>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fstream>
#include <algorithm>
#include <cmath>
#include <thread>
#include <cctype>
#include <vector>
#include <sys/file.h>
#include <errno.h>
#include <unistd.h>
#include <vulkan/vulkan.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/wait.h>
#ifdef HAVE_DBUS
#include <dbus/dbus.h>
#endif
#include <sys/mman.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/prctl.h>
#include <dirent.h>
#include <map>
#include <poll.h>
#include <linux/dma-buf.h>

extern "C" {
#include <wlr/types/wlr_buffer.h>
#include <wlr/interfaces/wlr_buffer.h>
#include <wlr/render/dmabuf.h>
#include <wlr/render/swapchain.h>
#include <wlr/render/pass.h>
#include <wlr/render/wlr_renderer.h>
#include <wlr/interfaces/wlr_ext_image_capture_source_v1.h>
#include <wlr/util/log.h>
#include <wlr/util/box.h>
#include <libdrm/drm_fourcc.h>
#include <wlr/types/wlr_subcompositor.h>
#include <wlr/types/wlr_linux_dmabuf_v1.h>
#include <wlr/types/wlr_viewporter.h>
#include <wlr/types/wlr_fractional_scale_v1.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_xcursor_manager.h>
#include <wlr/types/wlr_output.h>
}

#include "ext-image-capture-source-v1-protocol.h"

using namespace godot;

// =====================================================================
// Capture de fenêtres pour xdg-desktop-portal-wlr
// (ext_foreign_toplevel_image_capture_source_manager_v1 — manager absent
// de wlroots 0.19.3, voir ext_foreign_toplevel_image_capture_source.c)
// =====================================================================













// ---------------------------------------------------------------------
// Table de correspondance Key (Godot, physical_keycode) -> evdev keycode
// ---------------------------------------------------------------------

// Numpad evdev codes when location == 3 but physical_keycode is a regular key

// ---------------------------------------------------------------------
// Impl minimal pour un wlr_keyboard non rattaché à un backend matériel.
// ---------------------------------------------------------------------
static void waylandgodot_keyboard_led_update(wlr_keyboard *keyboard, uint32_t leds) {
    (void)keyboard;
    (void)leds;
}

static const wlr_keyboard_impl waylandgodot_KEYBOARD_IMPL = {
    .name = "waylandgodot-vkbd",
    .led_update = waylandgodot_keyboard_led_update,
};

void WlrCompositor::_bind_methods() {
    ClassDB::bind_method(D_METHOD("start_headless"), &WlrCompositor::start_headless);
    ClassDB::bind_method(D_METHOD("forward_pointer_motion", "window_id", "surface_x", "surface_y"),
        &WlrCompositor::forward_pointer_motion);
    ClassDB::bind_method(D_METHOD("forward_pointer_motion_popup", "popup_id", "surface_x", "surface_y"),
        &WlrCompositor::forward_pointer_motion_popup);
    ClassDB::bind_method(D_METHOD("forward_pointer_button", "window_id", "button", "pressed"),
        &WlrCompositor::forward_pointer_button);
    ClassDB::bind_method(D_METHOD("forward_pointer_button_popup", "popup_id", "button", "pressed"),
        &WlrCompositor::forward_pointer_button_popup);
    ClassDB::bind_method(D_METHOD("forward_pointer_axis", "window_id", "delta_x", "delta_y"),
        &WlrCompositor::forward_pointer_axis);
    ClassDB::bind_method(D_METHOD("forward_pointer_axis_popup", "popup_id", "delta_x", "delta_y"),
        &WlrCompositor::forward_pointer_axis_popup);
    ClassDB::bind_method(D_METHOD("forward_pointer_leave"), &WlrCompositor::forward_pointer_leave);
    ClassDB::bind_method(D_METHOD("forward_keyboard_key", "godot_physical_keycode", "key_location", "pressed"),
        &WlrCompositor::forward_keyboard_key);
    ClassDB::bind_method(D_METHOD("set_window_keyboard_focus", "window_id"),
        &WlrCompositor::set_window_keyboard_focus);
    // Fenêtre qui a le focus clavier du seat (un popup compte pour sa fenêtre), -1 sinon.
    ClassDB::bind_method(D_METHOD("get_keyboard_focus_window_id"), &WlrCompositor::keyboard_focus_window_id);
    ClassDB::bind_method(D_METHOD("set_focus_capture_priority_window", "window_id"),
        &WlrCompositor::set_focus_capture_priority_window);
    ClassDB::bind_method(D_METHOD("set_pin_capture_priority_window", "window_id", "active"),
        &WlrCompositor::set_pin_capture_priority_window);
    ClassDB::bind_method(D_METHOD("add_screen_output", "name", "width", "height"), &WlrCompositor::add_screen_output);
    ClassDB::bind_method(D_METHOD("get_screen_output_name", "index"), &WlrCompositor::get_screen_output_name);
    ClassDB::bind_method(D_METHOD("present_screen_frame", "index", "rgba", "width", "height"), &WlrCompositor::present_screen_frame);
    ClassDB::bind_method(D_METHOD("screen_output_has_active_capture", "index"), &WlrCompositor::screen_output_has_active_capture);
    ClassDB::bind_method(D_METHOD("set_background_layer_capture", "enabled"),
        &WlrCompositor::set_background_layer_capture);
    ClassDB::bind_method(D_METHOD("set_screen_capture_priority_windows", "window_ids"),
        &WlrCompositor::set_screen_capture_priority_windows);
    ClassDB::bind_method(D_METHOD("notify_activity"), &WlrCompositor::notify_activity);
    ClassDB::bind_method(D_METHOD("set_keyboard_layout", "layout", "variant"),
        &WlrCompositor::set_keyboard_layout);
    ClassDB::bind_method(D_METHOD("get_keyboard_layout"), &WlrCompositor::get_keyboard_layout);
    ClassDB::bind_method(D_METHOD("get_keyboard_variant"), &WlrCompositor::get_keyboard_variant);
    ClassDB::bind_method(D_METHOD("forward_pointer_relative_motion", "window_id", "dx", "dy", "dx_unaccel", "dy_unaccel"),
        &WlrCompositor::forward_pointer_relative_motion);
    ClassDB::bind_method(D_METHOD("forward_pointer_motion_layer", "layer_id", "surface_x", "surface_y"),
        &WlrCompositor::forward_pointer_motion_layer);
    ClassDB::bind_method(D_METHOD("forward_pointer_button_layer", "layer_id", "button", "pressed"),
        &WlrCompositor::forward_pointer_button_layer);
    ClassDB::bind_method(D_METHOD("forward_pointer_axis_layer", "layer_id", "delta_x", "delta_y"),
        &WlrCompositor::forward_pointer_axis_layer);
    ClassDB::bind_method(D_METHOD("forward_pointer_motion_lock", "surface_x", "surface_y"),
        &WlrCompositor::forward_pointer_motion_lock);
    ClassDB::bind_method(D_METHOD("forward_pointer_button_lock", "button", "pressed"),
        &WlrCompositor::forward_pointer_button_lock);
    ClassDB::bind_method(D_METHOD("forward_pointer_axis_lock", "delta_x", "delta_y"),
        &WlrCompositor::forward_pointer_axis_lock);
    ClassDB::bind_method(D_METHOD("forward_pointer_pinch", "factor", "dx", "dy"),
        &WlrCompositor::forward_pointer_pinch);
    ClassDB::bind_method(D_METHOD("forward_pointer_pinch_end", "cancelled"),
        &WlrCompositor::forward_pointer_pinch_end);
    ClassDB::bind_method(D_METHOD("forward_pointer_axis_finger", "delta_x", "delta_y"),
        &WlrCompositor::forward_pointer_axis_finger);
    ClassDB::bind_method(D_METHOD("get_wayland_socket_name"), &WlrCompositor::get_wayland_socket_name);
    ClassDB::bind_method(D_METHOD("launch_app", "command"), &WlrCompositor::launch_app);
    ClassDB::bind_method(D_METHOD("shutdown_apps"), &WlrCompositor::shutdown_apps);
    ClassDB::bind_method(D_METHOD("set_window_size", "window_id", "width", "height"), &WlrCompositor::set_window_size);
    ClassDB::bind_method(D_METHOD("set_window_fullscreen", "window_id", "fullscreen"), &WlrCompositor::set_window_fullscreen);
    ClassDB::bind_method(D_METHOD("set_window_maximized", "window_id", "maximized"), &WlrCompositor::set_window_maximized);
    ClassDB::bind_method(D_METHOD("is_window_maximized", "window_id"), &WlrCompositor::is_window_maximized);
    ClassDB::bind_method(D_METHOD("is_window_fullscreen_requested", "window_id"), &WlrCompositor::is_window_fullscreen_requested);
    ClassDB::bind_method(D_METHOD("set_deny_maximize", "deny"), &WlrCompositor::set_deny_maximize);
    ClassDB::bind_method(D_METHOD("set_cursor_theme", "theme", "size"), &WlrCompositor::set_cursor_theme);
    ClassDB::bind_static_method("WlrCompositor", D_METHOD("list_drm_outputs"), &WlrCompositor::list_drm_outputs);
    ClassDB::bind_method(D_METHOD("kms_foreign_screens"), &WlrCompositor::kms_foreign_screens);
    ClassDB::bind_method(D_METHOD("kms_foreign_present", "name", "rgba", "width", "height", "degrees"), &WlrCompositor::kms_foreign_present);
    ClassDB::bind_method(D_METHOD("get_window_parent_id", "window_id"), &WlrCompositor::get_window_parent_id);
    ClassDB::bind_method(D_METHOD("get_process_info", "pid"), &WlrCompositor::get_process_info);
    ClassDB::bind_method(D_METHOD("voice_start", "target"), &WlrCompositor::voice_start);
    ClassDB::bind_method(D_METHOD("voice_stop"), &WlrCompositor::voice_stop);
    ClassDB::bind_method(D_METHOD("voice_is_active"), &WlrCompositor::voice_is_active);
    ClassDB::bind_method(D_METHOD("voice_poll"), &WlrCompositor::voice_poll);
    ClassDB::bind_method(D_METHOD("voice_decode", "peer", "seq", "data"), &WlrCompositor::voice_decode);
    ClassDB::bind_method(D_METHOD("voice_forget", "peer"), &WlrCompositor::voice_forget);
    ClassDB::bind_method(D_METHOD("voice_poll_raw"), &WlrCompositor::voice_poll_raw);
    ClassDB::bind_method(D_METHOD("voice_encode", "pcm"), &WlrCompositor::voice_encode);
    ClassDB::bind_method(D_METHOD("voice_set_gain_db", "db"), &WlrCompositor::voice_set_gain_db);
    ClassDB::bind_method(D_METHOD("voice_get_gain_db"), &WlrCompositor::voice_get_gain_db);
    ClassDB::bind_method(D_METHOD("voice_set_auto_gain", "on"), &WlrCompositor::voice_set_auto_gain);
    ClassDB::bind_method(D_METHOD("voice_get_applied_gain_db"), &WlrCompositor::voice_get_applied_gain_db);
    ClassDB::bind_method(D_METHOD("voice_feed_samples", "samples"), &WlrCompositor::voice_feed_samples);
    ClassDB::bind_method(D_METHOD("get_terminal_jobs", "pid"), &WlrCompositor::get_terminal_jobs);
    ClassDB::bind_method(D_METHOD("set_x11_display", "display_name"), &WlrCompositor::set_x11_display);
    ClassDB::bind_method(D_METHOD("get_window_geometry", "window_id"), &WlrCompositor::get_window_geometry);
    ClassDB::bind_method(D_METHOD("get_window_min_size", "window_id"), &WlrCompositor::get_window_min_size);
    ClassDB::bind_method(D_METHOD("set_window_scale", "window_id", "scale"), &WlrCompositor::set_window_scale);
    ClassDB::bind_method(D_METHOD("get_window_scale", "window_id"), &WlrCompositor::get_window_scale);
    ClassDB::bind_method(D_METHOD("get_capture_pressure"), &WlrCompositor::get_capture_pressure);
    ClassDB::bind_method(D_METHOD("ime_commit_string", "text"), &WlrCompositor::ime_commit_string);
    ClassDB::bind_method(D_METHOD("has_input_method"), &WlrCompositor::has_input_method);
    ClassDB::bind_method(D_METHOD("get_text_input_state"), &WlrCompositor::get_text_input_state);
    ClassDB::bind_method(D_METHOD("get_explicit_sync_info"), &WlrCompositor::get_explicit_sync_info);
    ClassDB::bind_method(D_METHOD("get_window_cpu_image", "window_id"), &WlrCompositor::get_window_cpu_image);
    ClassDB::bind_method(D_METHOD("get_popup_cpu_image", "popup_id"), &WlrCompositor::get_popup_cpu_image);
    ClassDB::bind_method(D_METHOD("set_cpu_capture_requested", "requested"), &WlrCompositor::set_cpu_capture_requested);
    ClassDB::bind_method(D_METHOD("start_audio_share"), &WlrCompositor::start_audio_share);
    ClassDB::bind_method(D_METHOD("audio_set_spatial_sink", "on"), &WlrCompositor::audio_set_spatial_sink);
    ClassDB::bind_method(D_METHOD("audio_drain_pcm"), &WlrCompositor::audio_drain_pcm);
    ClassDB::bind_method(D_METHOD("audio_pids"), &WlrCompositor::audio_pids);
    ClassDB::bind_method(D_METHOD("audio_routed_pids"), &WlrCompositor::audio_routed_pids);
    ClassDB::bind_method(D_METHOD("audio_encode", "key", "pcm"), &WlrCompositor::audio_encode);
    ClassDB::bind_method(D_METHOD("audio_decode_window", "key", "packet"), &WlrCompositor::audio_decode_window);
    ClassDB::bind_method(D_METHOD("audio_forget", "key"), &WlrCompositor::audio_forget);
    ClassDB::bind_method(D_METHOD("audio_forget_encoder", "key"), &WlrCompositor::audio_forget_encoder);
    ClassDB::bind_method(D_METHOD("set_app_env", "name", "value"), &WlrCompositor::set_app_env);
    ClassDB::bind_method(D_METHOD("unset_app_env", "name"), &WlrCompositor::unset_app_env);
    ClassDB::bind_method(D_METHOD("stop_audio_share"), &WlrCompositor::stop_audio_share);
    ClassDB::bind_method(D_METHOD("poll_audio_packet"), &WlrCompositor::poll_audio_packet);
    ClassDB::bind_method(D_METHOD("audio_decode", "packet", "sender_id"), &WlrCompositor::audio_decode);
    ClassDB::bind_method(D_METHOD("video_share_start", "codec", "bitrate", "fps"), &WlrCompositor::video_share_start);
    ClassDB::bind_method(D_METHOD("video_share_stop"), &WlrCompositor::video_share_stop);
    ClassDB::bind_method(D_METHOD("video_share_active"), &WlrCompositor::video_share_active);
    ClassDB::bind_method(D_METHOD("video_share_hardware"), &WlrCompositor::video_share_hardware);
    ClassDB::bind_method(D_METHOD("video_share_codec"), &WlrCompositor::video_share_codec);
    ClassDB::bind_method(D_METHOD("set_video_share_windows", "wids"), &WlrCompositor::set_video_share_windows);
    ClassDB::bind_method(D_METHOD("video_share_poll"), &WlrCompositor::video_share_poll);
    ClassDB::bind_method(D_METHOD("video_share_request_keyframe", "window_id"), &WlrCompositor::video_share_request_keyframe);
    ClassDB::bind_method(D_METHOD("video_share_pending"), &WlrCompositor::video_share_pending);
    ClassDB::bind_method(D_METHOD("video_decoder_configure", "key", "codec", "width", "height"),
        &WlrCompositor::video_decoder_configure);
    ClassDB::bind_method(D_METHOD("video_decoder_feed", "key", "packet", "keyframe"),
        &WlrCompositor::video_decoder_feed);
    ClassDB::bind_method(D_METHOD("video_decoder_reset", "key"), &WlrCompositor::video_decoder_reset);
    ClassDB::bind_method(D_METHOD("video_decoder_submit", "key", "packet", "keyframe", "seq"),
        &WlrCompositor::video_decoder_submit);
    ClassDB::bind_method(D_METHOD("video_decoder_poll"), &WlrCompositor::video_decoder_poll);
    ClassDB::bind_method(D_METHOD("video_decoder_clear_all"), &WlrCompositor::video_decoder_clear_all);
    ClassDB::bind_method(D_METHOD("is_window_pointer_locked", "window_id"), &WlrCompositor::is_window_pointer_locked);
    ClassDB::bind_method(D_METHOD("is_window_xwayland", "window_id"), &WlrCompositor::is_window_xwayland);
    ClassDB::bind_method(D_METHOD("get_window_pid", "window_id"), &WlrCompositor::get_window_pid);
    ClassDB::bind_method(D_METHOD("set_audio_share_pids", "pids"), &WlrCompositor::set_audio_share_pids);
    ClassDB::bind_method(D_METHOD("is_drag_active"), &WlrCompositor::is_drag_active);
    ClassDB::bind_method(D_METHOD("get_window_cursor", "window_id"), &WlrCompositor::get_window_cursor);
    ClassDB::bind_method(D_METHOD("get_window_pointer", "window_id"), &WlrCompositor::get_window_pointer);
    ClassDB::bind_method(D_METHOD("popup_accepts_input", "popup_id"), &WlrCompositor::popup_accepts_input);
    ClassDB::bind_method(D_METHOD("get_popup_geometry", "popup_id"), &WlrCompositor::get_popup_geometry);

    ClassDB::bind_method(D_METHOD("set_output_size", "width", "height"), &WlrCompositor::set_output_size);
    ClassDB::bind_method(D_METHOD("present_viewport_frame", "rgba", "width", "height"), &WlrCompositor::present_viewport_frame);
    ClassDB::bind_method(D_METHOD("set_capture_masks", "polygons"), &WlrCompositor::set_capture_masks);
    ClassDB::bind_method(D_METHOD("set_window_capture_private", "window_id", "on"), &WlrCompositor::set_window_capture_private);
    ClassDB::bind_method(D_METHOD("set_capture_overlay_window", "window_id"), &WlrCompositor::set_capture_overlay_window);
    ClassDB::bind_method(D_METHOD("has_active_capture"), &WlrCompositor::has_active_capture);
    ClassDB::bind_method(D_METHOD("get_layer_surface_info", "layer_id"), &WlrCompositor::get_layer_surface_info);
    ClassDB::bind_method(D_METHOD("get_keyboard_focus_layer_id"), &WlrCompositor::get_keyboard_focus_layer_id);
    ClassDB::bind_method(D_METHOD("close_layer_surface", "layer_id"), &WlrCompositor::close_layer_surface);

    ClassDB::bind_method(D_METHOD("get_window_list"), &WlrCompositor::get_window_list);
    ClassDB::bind_method(D_METHOD("close_window", "window_id"), &WlrCompositor::close_window);
    ClassDB::bind_method(D_METHOD("clipboard_set_image_png", "png"), &WlrCompositor::clipboard_set_image_png);
    ClassDB::bind_method(D_METHOD("set_toplevel_minimized", "window_id", "minimized"), &WlrCompositor::set_toplevel_minimized);
    ClassDB::bind_method(D_METHOD("set_toplevel_fullscreen", "window_id", "fullscreen"), &WlrCompositor::set_toplevel_fullscreen);
    ClassDB::bind_method(D_METHOD("set_shortcuts_inhibit_window", "window_id"), &WlrCompositor::set_shortcuts_inhibit_window);
    ClassDB::bind_method(D_METHOD("is_shortcuts_inhibited"), &WlrCompositor::is_shortcuts_inhibited);
    ClassDB::bind_method(D_METHOD("window_requests_shortcuts_inhibit", "window_id"), &WlrCompositor::window_requests_shortcuts_inhibit);

    ClassDB::bind_method(D_METHOD("release_all_keys"), &WlrCompositor::release_all_keys);

    ClassDB::bind_method(D_METHOD("set_portal_backend", "backend"), &WlrCompositor::set_portal_backend);
    ClassDB::bind_method(D_METHOD("get_portal_backend"), &WlrCompositor::get_portal_backend);

    ClassDB::bind_method(D_METHOD("set_polkit_agent", "path"), &WlrCompositor::set_polkit_agent);
    ClassDB::bind_method(D_METHOD("get_polkit_agent"), &WlrCompositor::get_polkit_agent);
    ClassDB::bind_method(D_METHOD("launch_portals"), &WlrCompositor::launch_portals);

    ClassDB::bind_method(D_METHOD("set_cursor_position", "x", "y"), &WlrCompositor::set_cursor_position);
    ClassDB::bind_method(D_METHOD("set_cursor_visible", "visible"), &WlrCompositor::set_cursor_visible);
    ClassDB::bind_method(D_METHOD("set_output_cursor_enabled", "enabled"), &WlrCompositor::set_output_cursor_enabled);
    ClassDB::bind_method(D_METHOD("set_window_pointer", "window_id", "x", "y", "inside"), &WlrCompositor::set_window_pointer);


    ADD_SIGNAL(MethodInfo("window_mapped",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::STRING, "title"),
        PropertyInfo(Variant::STRING, "app_id")));
    ADD_SIGNAL(MethodInfo("window_unmapped", PropertyInfo(Variant::INT, "id")));
    // Requête d'une barre de tâches (zwlr_foreign_toplevel_management_v1) :
    // action = "activate" | "minimize" | "maximize" | "fullscreen" | "close".
    ADD_SIGNAL(MethodInfo("toplevel_request",
        PropertyInfo(Variant::INT, "window_id"),
        PropertyInfo(Variant::STRING, "action"),
        PropertyInfo(Variant::BOOL, "value")));
    // Inhibiteur de raccourcis (zwp_keyboard_shortcuts_inhibit_v1) activé /
    // désactivé pour une fenêtre.
    ADD_SIGNAL(MethodInfo("shortcuts_inhibit_changed",
        PropertyInfo(Variant::INT, "window_id"),
        PropertyInfo(Variant::BOOL, "active")));
    ADD_SIGNAL(MethodInfo("window_decorations_changed",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::BOOL, "server_side")));
    ADD_SIGNAL(MethodInfo("window_title_changed",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::STRING, "title")));
    // Champ de texte (text_input_v3) actif / inactif dans une fenêtre (text_input.cpp).
    ADD_SIGNAL(MethodInfo("text_input_changed",
        PropertyInfo(Variant::INT, "window_id"),
        PropertyInfo(Variant::BOOL, "active"),
        PropertyInfo(Variant::INT, "content_hint"),
        PropertyInfo(Variant::INT, "content_purpose"),
        PropertyInfo(Variant::RECT2I, "cursor_rect")));
    ADD_SIGNAL(MethodInfo("window_texture_updated",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::OBJECT, "texture"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height")));

    ADD_SIGNAL(MethodInfo("popup_mapped",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::INT, "parent_window_id"),
        PropertyInfo(Variant::INT, "parent_popup_id"),
        PropertyInfo(Variant::INT, "x"),
        PropertyInfo(Variant::INT, "y"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height")));
    ADD_SIGNAL(MethodInfo("popup_unmapped", PropertyInfo(Variant::INT, "id")));
    ADD_SIGNAL(MethodInfo("popup_texture_updated",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::OBJECT, "texture"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height")));

    ADD_SIGNAL(MethodInfo("pointer_lock_changed",
        PropertyInfo(Variant::INT, "window_id"),
        PropertyInfo(Variant::BOOL, "locked")));

    ADD_SIGNAL(MethodInfo("window_fullscreen_changed",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::BOOL, "fullscreen")));

    ADD_SIGNAL(MethodInfo("drag_icon_updated",
        PropertyInfo(Variant::OBJECT, "texture"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height")));
    ADD_SIGNAL(MethodInfo("drag_icon_removed"));
    ADD_SIGNAL(MethodInfo("file_drop_received",
        PropertyInfo(Variant::PACKED_STRING_ARRAY, "paths")));

    ClassDB::bind_method(D_METHOD("_finish_file_drop", "paths", "time_msec", "button"),
        &WlrCompositor::_finish_file_drop);

    ADD_SIGNAL(MethodInfo("layer_surface_mapped",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::STRING, "namespace"),
        PropertyInfo(Variant::INT, "layer"),
        PropertyInfo(Variant::INT, "anchor"),
        PropertyInfo(Variant::INT, "x"),
        PropertyInfo(Variant::INT, "y"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height"),
        PropertyInfo(Variant::INT, "keyboard_interactive")));
    ADD_SIGNAL(MethodInfo("layer_surface_unmapped", PropertyInfo(Variant::INT, "id")));
    ADD_SIGNAL(MethodInfo("layer_surface_texture_updated",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::OBJECT, "texture"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height")));
    // Position/taille (layout) recalculées par arrange_layer_surfaces.
    // Émis UNIQUEMENT quand la boîte change (pas à chaque commit) : le
    // script positionne le TextureRect sans avoir à re-requérir
    // get_layer_surface_info (allocation d'un Dictionary) à chaque frame.
    ADD_SIGNAL(MethodInfo("layer_surface_layout_changed",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::INT, "x"),
        PropertyInfo(Variant::INT, "y"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height")));
    // Changement de keyboard_interactive d'une layer surface, APRÈS le map.
    // Émis seulement quand la valeur change (pas à chaque frame) : le client
    // peut la modifier n'importe quand (set_keyboard_interactivity), pas
    // uniquement au moment du map. Permet au script de garder layer_rects[kb]
    // synchronisé pour le tie-break du hit-testing à z égal.
    ADD_SIGNAL(MethodInfo("layer_surface_keyboard_interactive_changed",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::INT, "keyboard_interactive")));
    ADD_SIGNAL(MethodInfo("layer_popup_mapped",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::INT, "parent_layer_id"),
        PropertyInfo(Variant::INT, "x"),
        PropertyInfo(Variant::INT, "y"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height")));

    ADD_SIGNAL(MethodInfo("session_lock_locked"));
    ADD_SIGNAL(MethodInfo("session_lock_unlocked"));
    ADD_SIGNAL(MethodInfo("session_lock_surface_texture_updated",
        PropertyInfo(Variant::INT, "id"),
        PropertyInfo(Variant::OBJECT, "texture"),
        PropertyInfo(Variant::INT, "width"),
        PropertyInfo(Variant::INT, "height")));

}

WlrCompositor::WlrCompositor() {
    alive_guard = std::make_shared<std::atomic_bool>(true);
    const char *env = getenv("XDG_CURRENT_DESKTOP");
    if (env) {
        portal_backend = String(env);
    }
    // Adopte les orphelins de nos descendants : sans quoi les apps lancées par
    // un script (ex. `dms run`) qui se détachent (setsid / double fork) sont
    // réparées vers init et échappent à shutdown_apps(). Avec ce subreaper,
    // tout ce qui descend du jeu reste dans son arbre /proc tant que le jeu
    // vit, et shutdown_apps() peut le tuer.
    prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0);
}

WlrCompositor::~WlrCompositor() {
    // Les threads lecteurs de drop vérifient ce garde avant de toucher au
    // cycle de messages Godot (call_deferred) : après destruction, silence.
    if (alive_guard) {
        alive_guard->store(false);
    }
    // Libérer les ressources Vulkan tant que RenderingDevice est encore
    // valide (avant que les maps windows/popups ne détruisent les
    // CaptureCache via leurs destructeurs).
    RenderingDevice *rd = RenderingServer::get_singleton()->get_rendering_device();
    for (auto &pair : windows) {
        pair.second.capture_cache.reset(rd);
    }
    for (auto &pair : popups) {
        pair.second.capture_cache.reset(rd);
    }
    for (auto &pair : layer_surfaces) {
        pair.second.capture_cache.reset(rd);
    }
    for (auto &pair : session_lock.surfaces) {
        pair.second.capture_cache.reset(rd);
    }
    drag_icon_cache.reset(rd);
    vulkan_import.flush_pending();
    vulkan_import.cleanup();

    if (present_buffer) {
        wlr_buffer_drop(present_buffer);
        present_buffer = nullptr;
    }
    for (ScreenOutput &so : screen_outputs) {
        if (so.buffer) {
            wlr_buffer_drop(so.buffer);
            so.buffer = nullptr;
        }
    }
    if (cursor_image_buffer) {
        wlr_buffer_drop(cursor_image_buffer);
        cursor_image_buffer = nullptr;
    }

    destroy_obs_cursor_sessions();
    if (display) {
        clipboard_shutdown();
        // Retirer TOUS les listeners attachés aux objets wlr AVANT de
        // détruire le display. wlroots exige que les signaux de
        // xdg_shell (new_surface/new_toplevel/new_popup/destroy) soient
        // sans listener à la destruction : wlr_xdg_shell_destroy() fait
        // assert(wl_list_empty(...)) et abort() sinon (crash 23:08).
        // Les listeners per-objets (toplevel/popup/layer/drag/constraint)
        // sont retirés par leurs propres handlers lors de
        // wl_display_destroy_clients() ci-dessous, il ne faut donc pas
        // les toucher ici.
        if (!wl_list_empty(&new_toplevel_listener.link))
            wl_list_remove(&new_toplevel_listener.link);
        if (!wl_list_empty(&new_toplevel_decoration_listener.link))
            wl_list_remove(&new_toplevel_decoration_listener.link);
        if (!wl_list_empty(&new_layer_surface_listener.link))
            wl_list_remove(&new_layer_surface_listener.link);
        if (!wl_list_empty(&new_session_lock_listener.link))
            wl_list_remove(&new_session_lock_listener.link);
        if (!wl_list_empty(&new_idle_inhibitor_listener.link))
            wl_list_remove(&new_idle_inhibitor_listener.link);
        if (!wl_list_empty(&request_start_drag_listener.link))
            wl_list_remove(&request_start_drag_listener.link);
        if (!wl_list_empty(&start_drag_listener.link))
            wl_list_remove(&start_drag_listener.link);
        if (!wl_list_empty(&request_set_selection_listener.link))
            wl_list_remove(&request_set_selection_listener.link);
        if (!wl_list_empty(&request_set_primary_selection_listener.link))
            wl_list_remove(&request_set_primary_selection_listener.link);
        if (!wl_list_empty(&new_constraint_listener.link))
            wl_list_remove(&new_constraint_listener.link);
        if (!wl_list_empty(&keyboard_key_listener.link))
            wl_list_remove(&keyboard_key_listener.link);
        if (!wl_list_empty(&keyboard_modifiers_listener.link))
            wl_list_remove(&keyboard_modifiers_listener.link);
        if (!wl_list_empty(&pointer_grab_begin_listener.link))
            wl_list_remove(&pointer_grab_begin_listener.link);
        if (!wl_list_empty(&pointer_grab_end_listener.link))
            wl_list_remove(&pointer_grab_end_listener.link);
        if (!wl_list_empty(&request_set_cursor_listener.link))
            wl_list_remove(&request_set_cursor_listener.link);
        if (cursor_shape_listening) {
            wl_list_remove(&cursor_shape_request_listener.link);
            cursor_shape_listening = false;
        }
        if (keyboard_focus_listening) {
            wl_list_remove(&keyboard_focus_change_listener.link);
            keyboard_focus_listening = false;
        }
        if (shortcuts_inhibit_listening) {
            wl_list_remove(&new_shortcuts_inhibitor_listener.link);
            shortcuts_inhibit_listening = false;
        }
        if (xdg_activation_listening) {
            wl_list_remove(&xdg_activation_request_listener.link);
            xdg_activation_listening = false;
        }
        teardown_text_input_listeners();
        teardown_explicit_sync_listeners();

        // Détruire le curseur AVANT le display (wlr_cursor/wlr_cursor_manager
        // dépendent du display pour leurs ressources internes).
        if (cursor_manager) {
            wlr_xcursor_manager_destroy(cursor_manager);
            cursor_manager = nullptr;
        }
        if (cursor) {
            wlr_cursor_destroy(cursor);
            cursor = nullptr;
        }

        wl_display_destroy_clients(display);
        wl_display_destroy(display);
        destroy_text_input_relay();
    }

    // Tuer tous les processus enfants lancés par launch_app() : SIGTERM,
    // période de grâce puis SIGKILL aux survivants (voir shutdown_apps()).
    shutdown_apps();

    // Terminer le bus D-Bus privé de la session du jeu
    if (dbus_daemon_pid > 0) {
        kill(dbus_daemon_pid, SIGTERM);
        waitpid(dbus_daemon_pid, nullptr, WNOHANG);
        dbus_daemon_pid = -1;
    }

    // Nettoyer le fichier d'adresse D-Bus utilisé par les apps lancées dans
    // le jeu (cyberrealm-launch, compositors/cyberrealm-launch)
    {
        const char *rt = getenv("XDG_RUNTIME_DIR");
        if (rt) {
            std::string path = std::string(rt) + "/cyberrealm-session-bus";
            unlink(path.c_str());
        }
    }


}

uint32_t WlrCompositor::get_time_msec() {
    using namespace std::chrono;
    return (uint32_t)duration_cast<milliseconds>(
        steady_clock::now().time_since_epoch()).count();
}

WindowState *WlrCompositor::find_window(int id) {
    auto it = windows.find(id);
    return it == windows.end() ? nullptr : &it->second;
}

int WlrCompositor::find_window_id_by_surface(wlr_surface *surface) {
    for (auto &pair : windows) {
        if (pair.second.toplevel && pair.second.toplevel->base->surface == surface) {
            return pair.first;
        }
    }
    return -1;
}

PopupState *WlrCompositor::find_popup(int id) {
    auto it = popups.find(id);
    return it == popups.end() ? nullptr : &it->second;
}

LayerSurfaceState *WlrCompositor::find_layer_surface(int id) {
    auto it = layer_surfaces.find(id);
    return it == layer_surfaces.end() ? nullptr : &it->second;
}

// =====================================================================
// check_dmabuf_linear_available — Teste si le renderer + allocateur
// supportent l'export dmabuf avec modifier linéaire.
// =====================================================================


// =====================================================================
// probe_dmabuf_vulkan_import — Valide le pipeline complet
// dmabuf → import Vulkan avant de l'activer.
// =====================================================================
// `check_dmabuf_linear_available()` ne fait que QUERY les formats annoncés
// par le renderer. Certains drivers annoncent le dmabuf mais échouent à
// l'utilisation réelle — typiquement les VMs sans accélération 3D
// (virtio-gpu sans virgl/venus) ou les pilotes logiciels (lavapipe) :
// gbm_bo_create échoue, et l'import dans le Vulkan de Godot renvoie
// VK_ERROR_INCOMPATIBLE_DRIVER. Sans sonde, le jeu démarre alors sur le
// pipeline GPU cassé et boucle sur ces erreurs, sans jamais afficher de
// fenêtre (les fallbacks dmabuf/mmap et data_ptr échouent aussi car le
// buffer reste un dmabuf GPU).
//
// La sonde alloue ici un petit buffer LINEAR ABGR8888 via l'allocateur et
// tente un vrai import Vulkan dessus. Si ça échoue, le renderer GPU est
// abandonné au profit du renderer Pixman (CPU, fallback).
// =====================================================================


// =====================================================================
// CaptureCache — libération du buffer/mapping mis en cache
// =====================================================================


// Arrondit une dimension au palier supérieur pour l'allocation du buffer
// offscreen. Évite de réallouer le buffer GPU/dmabuf à chaque frame
// pendant un resize continu (drag de bordure) - tant que la nouvelle
// taille tient dans le palier déjà alloué, on réutilise le buffer existant
// et on ne rend/copie que la sous-région w x h réellement utile.

// Filet de sécurité pour la recapture des layer surfaces : même sans commit
// de la surface racine, une sous-surface peut committer (bloc clock, module
// avec son propre wl_surface...). On re-capture alors périodiquement les
// surfaces non-dirty. 20 ≈ une fois par seconde à 60 FPS.
static constexpr int LAYER_SAFETY_RECAPTURE_INTERVAL = 20;

// Filet de sécurité pour la recapture des fenêtres. En temps normal une
// fenêtre n'est recapturée QUE si une de ses surfaces a committé
// (on_surface_commit + trackers de sous-surfaces). Ce filet très lent
// (60 ≈ une fois par seconde à 60 FPS) couvre les cas où une sous-surface
// apparaît et committe entre deux sync_window_subsurfaces : à défaut son
// contenu resterait figé jusqu'au prochain commit racine.
static constexpr int WINDOW_SAFETY_RECAPTURE_INTERVAL = 60;

// Intervalle minimum entre deux recaptures d'une fenêtre dirty. Une vidéo
// est dirty à CHAQUE frame : la recapturer à chaque frame coûte un render
// pass GL + une sync GPU bloquante + un import Vulkan par frame sur le
// thread principal → surcharge (lag du partage LAN, risque de déconnexion
// ENet). En mode partage vidéo inter-frame, la copie CPU est supprimée (le
// worker encode le DMA-BUF en mmap) : le coût par capture est un render pass
// + une sync (poll court) + un submit, tenable à 60/s pour un stream fluide.
//
// DEUX cadences : 60/s (16 667 µs) pour les fenêtres ACTUELLEMENT partagées
// en vidéo (le stream en a besoin pour être fluide), 30/s (33 333 µs) pour
// les autres fenêtres dirty — elles ne servent qu'à rafraîchir leurs quads
// 3D, 30/s est suffisant et moitié moins de render passes libère le GPU et
// la mémoire (des captures non partagées à 60/s saturaient le GPU : sws
// lents → encodeur à ~6 ips au lieu de 60). Ce sont des intervalles de TEMPS
// (pas un décompte de frames) : le taux reste ~60/s (resp. ~30/s) quel que
// soit le max_fps du jeu. Si une fenêtre est en backpressure (réseau/encodeur
// en retard), window_ready renvoie false et on saute la capture → la cadence
// réelle retombe sans accumuler de retard, jamais plus vite que la vidéo ne
// peut être livrée.
//
// Cadence adaptative : sur un iGPU, chaque capture (render pass EGL + poll
// DMA-BUF jusqu'à 25 ms) se met en file derrière le rendu du jeu. Quand
// plusieurs fenêtres se redessinent en continu (systemmonitor, vidéo,
// curseur de terminal), la somme sature le GPU et les FPS du jeu s'effondrent
// — chaque poll atteint alors son plafond de 25 ms (visible dans les logs
// [diag] vulkan capture wait_gpu=25.x). On mesure donc l'EMA du temps de
// frame principal et on allonge les intervalles par paliers : moins de
// captures → GPU libéré → le temps de frame redescend. Les fenêtres
// partagées en vidéo sont dégradées aussi, mais moins (le stream doit rester
// fluide) ; CYBERREALM_CAPTURE_UNTHROTTLED=1 force le niveau 0 pour comparer.
static constexpr double CAPTURE_PRESSURE_FRAME_MS = 25.0;   // < ~40 fps
static constexpr double CAPTURE_CRITICAL_FRAME_MS = 40.0;   // < ~25 fps
// Plafond de l'échantillon qui entre dans l'EMA de pression. Un frame unique
// très long est un hitch (ouverture de fenêtre, compilation de shader, pause
// GC), PAS une mesure de charge soutenue. Sans ce plafond, un seul frame de
// 150 ms suffit à porter l'EMA de 16.7 à 31 ms — pressure 1 puis 2, et il faut
// ensuite 2 s par palier pour redescendre : une ouverture de fenêtre dégrade
// les cadences de capture pendant plusieurs secondes.
//
// Le plafond porte sur l'ÉCHANTILLON, pas sur l'EMA calculée : clamper l'EMA
// après coup ne servirait à rien, un spike de 250 ms l'a déjà portée à 40 ms.
// 60 ms (≈16.7 fps) préserve la détection de charge soutenue : tout ce qui est
// durablement plus lent reste ≥ 40 ms, donc palier 2.
static constexpr double CAPTURE_PRESSURE_SAMPLE_CLAMP_MS = 60.0;
static constexpr uint64_t SLOW_INTERVALS_US[3] = {33'333, 100'000, 200'000}; // 30/10/5 par s
// Fenêtres partagées : 60/s conservé au palier 1. Les passer à 30/s faisait
// osciller la cadence 60↔30 dès que le jeu passait sous ~40 ips (charge CPU,
// pas GPU) : une vidéo 24/25 ips rééchantillonnée irrégulièrement doublait ou
// sautait des images chez le récepteur. Seul le palier critique les ralentit.
static constexpr uint64_t FAST_INTERVALS_US[3] = {16'667, 16'667, 33'333};   // 60/60/30 par s

// Budget anti-stall : au plus N captures de fenêtres NON partagées par frame
// passée dans _process. Chaque capture peut bloquer jusqu'à timeout ms dans
// le poll DMA-BUF ; sans budget, plusieurs fenêtres dues à la même frame
// s'additionnent (2 × 25 ms de stall = frame à 40 ms garantie). Les fenêtres
// au-delà du budget restent "due" (last_capture_us n'est pas mis à jour) et
// sont servies aux frames suivantes — leur quad garde l'ancienne texture,
// invisible à ces cadences. Les fenêtres partagées vidéo ne comptent pas :
// le stream doit rester fluide.
static constexpr int MAX_WINDOW_CAPTURES_PER_FRAME = 2;

// Avance tolérée sur l'échéance de recapture d'une fenêtre (gigue du tick du jeu), voir la boucle de capture.
static constexpr uint64_t CAPTURE_DUE_SLACK_US = 4'000;

// Timeout (en frames) sans update pour clôturer un geste pinch : Godot
// n'émet pas d'événement de fin de magnify, donc le compositeur envoie
// pinch_end si aucun update n'arrive pendant cette durée.
static constexpr int PINCH_END_TIMEOUT_MS = 250;

// Délai sans update de scroll trackpad avant l'axis_stop. libinput émet ses
// events doigt à la cadence du touchpad (~7-12 ms) : 100 ms de silence = doigts levés.
static constexpr int FINGER_SCROLL_STOP_MS = 100;

CaptureCache::~CaptureCache() {
    reset();
}

// =====================================================================
// capture_surface — dispatch: dmabuf d'abord, fallback CPU ensuite
// =====================================================================


// =====================================================================
// capture_surface_dmabuf — Rendu GPU + mmap dmabuf
// =====================================================================
// Flux:
//   1. Récupère la texture wlroots de la surface (déjà sur GPU)
//   2. Crée un buffer offscreen dmabuf (allocateur GBM, renderer EGL/GLES2)
//   3. Render pass: dessine la texture dans le buffer (GPU, pas de software)
//   4. Exporte les attributs dmabuf du buffer (fd, stride, format, modifier)
//   5. Vérifie que le modifier est linéaire (requis pour mmap)
//   6. mmap le fd → accès direct à la mémoire du buffer
//   7. Copie les pixels en respectant le stride, avec swizzle BGRA→RGBA
//      si nécessaire (pas besoin si format = DRM_FORMAT_ABGR8888)
//   8. munmap + drop buffer
//   9. Crée/met à jour l'ImageTexture Godot
//
// Avantages vs Pixman + readback CPU:
//   - Rendu GPU (GLES2) au lieu de software rendering (Pixman)
//   - Accès mémoire direct (mmap) au lieu de wlr_buffer_begin_data_ptr_access
//   - memcpy par ligne si format ABGR8888 (pas de swizzle par pixel)
// =====================================================================

// Boîte de recadrage pour la capture d'une surface xdg : sa géométrie
// effective (window_geometry). On utilise xdg_surface->geometry et NON
// xdg_surface->current.geometry :
//   - current.geometry est la valeur brute de set_window_geometry, vide
//     (0,0,0,0) si le client ne l'a jamais appelée ;
//   - xdg_surface->geometry est recalculée par wlroots à CHAQUE commit
//     (update_geometry) : intersection de la window_geometry avec les
//     extents de la surface, ou extents seuls sinon. wlr_surface_get_extents
//     inclut les sous-surfaces.
// C'est exactement le cas des sous-popups de Firefox (menus en cascade) :
// la surface racine (MozContainer) n'a jamais de buffer, tout le contenu
// vit dans une sous-surface WebRender, donc surface->current.width == 0 et
// root_texture == NULL. Les extents (racine + sous-surfaces) donnent alors
// la taille réelle du contenu, même sans set_window_geometry.


// =====================================================================
// capture_surface_vulkan — Zero-copy GPU→GPU via Vulkan DMA-BUF import
// =====================================================================
// Flux:
//   1. Récupère la texture wlroots de la surface (déjà sur GPU)
//   2. Crée un buffer offscreen dmabuf (allocateur GBM, renderer EGL/GLES2)
//   3. Render pass: dessine la surface + sous-surfaces dans le buffer
//   4. Exporte les attributs dmabuf du buffer (fd, stride, format)
//   5. Importe le fd dans le Vulkan de Godot via VK_KHR_external_memory_fd
//      → VkImage + VkDeviceMemory
//   6. Enveloppe le VkImage dans un RID via texture_create_from_extension,
//      puis dans une Texture2DRD (sous-classe de Texture2D)
//
// Le buffer offscreen est conservé dans `cache` d'une frame à l'autre.
// Tant que la taille ne change pas, le même VkImage est réutilisé : le
// render pass GPU écrit dans le DMA-BUF, et le VkImage reflète ces
// changements automatiquement (même mémoire physique).
// =====================================================================


// =====================================================================
// capture_surface_pixels — Fallback CPU (readback via DATA_PTR)
// =====================================================================


// =====================================================================
// Callbacks wlroots
// =====================================================================




void WlrCompositor::on_new_toplevel_decoration(wl_listener *listener, void *data) {
    WlrCompositor *self = wl_container_of(listener, self, new_toplevel_decoration_listener);
    auto *decoration = static_cast<wlr_xdg_toplevel_decoration_v1 *>(data);

    // Associer la décoration à la WindowState du toplevel correspondant
    // (xwayland-satellite la demande juste après avoir créé le toplevel).
    for (auto &[id, ws] : self->windows) {
        if (ws.toplevel == decoration->toplevel) {
            ws.decoration = decoration;
            ws.decoration_mode_pending = true;
            ws.decoration_request_mode_listener.notify = WlrCompositor::on_toplevel_decoration_request_mode;
            wl_signal_add(&decoration->events.request_mode, &ws.decoration_request_mode_listener);
            ws.decoration_destroy_listener.notify = WlrCompositor::on_toplevel_decoration_destroy;
            wl_signal_add(&decoration->events.destroy, &ws.decoration_destroy_listener);
            // Ne PAS appeler set_mode() ici : à ce stade (get_toplevel_decoration)
            // la surface n'a pas encore fait son premier commit, et set_mode()
            // appelle schedule_configure() qui assert sur initialized → crash.
            // La confirmation est différée au premier commit (on_surface_commit).
            return;
        }
    }
    // Toplevel pas encore enregistré (rare) : sans listener, aucun mode ne
    // sera confirmé. Le client retombe alors sur son comportement par défaut
    // (CSD pour GTK/Qt, pas de barre pour xwayland-satellite).
}







// --- Capture fenêtre (ext_foreign_toplevel_image_capture_source_manager) --





// Recopie la sous-région w×h de l'offscreen (pad'dé à 64px) vers le buffer
// exact-size de la source, une fois par frame dans _process. C'est ce buffer
// que copy_frame présente à wlroots lors des captures de fenêtre.

// Pilote la source de curseur d'une capture de fenêtre (mode METADATA) :
// synchronise entered/position/hotspot et réarme le damage de la session
// curseur. Appelé chaque frame dans _process pour les sources qui ont une
// source de curseur initialisée (portal-wlr a demandé create_pointer_cursor_
// session). Position en coordonnées de la capture (géométrie de contenu) :
// les coordonnées surface du pointeur moins l'origine de la géométrie
// (offset des ombres CSD).



// =====================================================================
// SurfaceCommitTracker — détection des commits de sous-surfaces
// =====================================================================
// La surface racine commit (on_surface_commit) ne suffit pas : une
// sous-surface (vidéo DMABUF, overlay WebRender…) commite indépendamment.
// Un tracker par sous-surface marque alors la fenêtre dirty, pour que
// _process la recapture à la prochaine frame.

void SurfaceCommitTracker::on_commit(wl_listener *listener, void *data) {
    SurfaceCommitTracker *tracker = wl_container_of(listener, tracker, commit);
    if (tracker->ws) {
        tracker->ws->dirty = true;
    }
}

void SurfaceCommitTracker::on_destroy(wl_listener *listener, void *data) {
    SurfaceCommitTracker *tracker = wl_container_of(listener, tracker, destroy);
    WindowState *ws = tracker->ws;
    auto *surface = static_cast<wlr_surface *>(data);

    // Retirer les listeners AVANT de supprimer le tracker : la surface est
    // en cours de destruction et wlroots va la libérer juste après (sinon
    // la liste de signaux garderait un pointeur vers de la mémoire libre).
    wl_list_remove(&tracker->commit.link);
    wl_list_remove(&tracker->destroy.link);

    auto it = ws->sub_surface_trackers.find(surface);
    if (it != ws->sub_surface_trackers.end()) {
        ws->sub_surface_trackers.erase(it);
    }
}

void WindowState::clear_sub_surface_trackers() {
    for (auto &[surface, tracker] : sub_surface_trackers) {
        wl_list_remove(&tracker.commit.link);
        wl_list_remove(&tracker.destroy.link);
    }
    sub_surface_trackers.clear();
}

// Nœud de rendu DRM (/dev/dri/renderDN) du GPU Vulkan de Godot, via
// VK_EXT_physical_device_drm. Chaîne vide si indisponible.
static String godot_render_node() {
    RenderingServer *rs = RenderingServer::get_singleton();
    RenderingDevice *rd = rs ? rs->get_rendering_device() : nullptr;
    if (!rd) return String();
    VkInstance inst = reinterpret_cast<VkInstance>(
        rd->get_driver_resource(RenderingDevice::DRIVER_RESOURCE_VULKAN_INSTANCE, RID(), 0));
    VkPhysicalDevice pd = reinterpret_cast<VkPhysicalDevice>(
        rd->get_driver_resource(RenderingDevice::DRIVER_RESOURCE_VULKAN_PHYSICAL_DEVICE, RID(), 0));
    if (!inst || !pd) return String();
    void *lib = dlopen("libvulkan.so.1", RTLD_NOW | RTLD_NOLOAD);
    if (!lib) lib = dlopen("libvulkan.so.1", RTLD_NOW);
    if (!lib) return String();
    auto gipa = reinterpret_cast<PFN_vkGetInstanceProcAddr>(dlsym(lib, "vkGetInstanceProcAddr"));
    auto props2 = gipa ? reinterpret_cast<PFN_vkGetPhysicalDeviceProperties2>(
        gipa(inst, "vkGetPhysicalDeviceProperties2")) : nullptr;
    if (!props2) return String();
    VkPhysicalDeviceDrmPropertiesEXT drm = {};
    drm.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRM_PROPERTIES_EXT;
    VkPhysicalDeviceProperties2 p = {};
    p.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
    p.pNext = &drm;
    props2(pd, &p);
    if (!drm.hasRender) return String();
    return vformat("/dev/dri/renderD%d", (int64_t)drm.renderMinor);
}


// --- XDG toplevel requests ------------------------------------------------
// Le protocole xdg-shell exige que le compositeur réponde à chaque
// demande (fullscreen, maximize, etc.) par un configure, même s'il
// ignore la demande. Ne pas le faire est une violation de protocole.





// --- Popups ------------------------------------------------------------












// =====================================================================
// Layer shell (wlr-layer-shell-unstable-v1) — waybar, rofi, notifications
// =====================================================================
// Les layer surfaces sont des surfaces "ancrées" à l'output : le layout
// (position + taille) est calculé ici en fonction des ancres, marges et
// exclusive zones, exactement comme dans un compositeur 2D classique. Le
// script Godot ne fait que positionner un overlay 2D aux coordonnées
// (x, y, width, height) calculées ici.

// Retire la zone occupée par une layer surface exclusive du "usable area"
// pour les surfaces suivantes (algorithme standard de wlr-layer-shell).
// Réserve l'espace exclusif dans la zone utilisable. Miroir exact de
// layer_surface_exclusive_zone de wlroots : seule l'arête ancrée est
// réduite (switch sur la combinaison d'ancres), pas toutes les arêtes.

// Calcule la boîte (dans l'output, origine haut-gauche) d'une layer surface
// depuis son état courant et la zone utilisable. Miroir exact de
// wlr_scene_layer_surface_v1_configure de wlroots.










// =====================================================================
// ext-session-lock-v1 (lockscreen quickshell/dms)
// =====================================================================


// Renvoie la première surface de verrouillage mappée (il ne devrait y en
// avoir qu'une : le protocole autorise une surface par output, et ce
// compositeur n'a qu'un seul output virtuel).









// =====================================================================
// Cycle de vie
// =====================================================================

void WlrCompositor::start_headless() {
    // Journal wlroots : honorer WLR_LOGGER (debug/info/error). Par défaut on
    // reste en WLR_ERROR (comportement historique). Sans wlr_log_init(), la
    // variable d'environnement est ignorée et les logs DEBUG sont perdus —
    // gênant pour diagnostiquer les captures (wlr_screencopy/ext_image_capture).
    enum wlr_log_importance wlr_level = WLR_ERROR;
    const char *wlr_logger = getenv("WLR_LOGGER");
    if (wlr_logger) {
        if (strcmp(wlr_logger, "debug") == 0) wlr_level = WLR_DEBUG;
        else if (strcmp(wlr_logger, "info") == 0) wlr_level = WLR_INFO;
    }
    wlr_log_init(wlr_level, nullptr);

    display = wl_display_create();
    event_loop = wl_display_get_event_loop(display);

    backend = wlr_headless_backend_create(event_loop);
    if (!backend) {
        UtilityFunctions::printerr("waylandgodot: failed to create headless backend");
        return;
    }

    // Rendu des fenêtres sur le MÊME GPU que Godot. Le backend headless n'a pas
    // de fd DRM : wlr_renderer_autocreate prenait le premier nœud de rendu, donc
    // l'iGPU sur une machine hybride même quand Godot tourne sur le dGPU (MUX en
    // mode dGPU). Les clients rendaient alors sur l'iGPU, chaque capture était
    // copiée par l'iGPU puis lue à travers le PCIe, et le thread principal
    // attendait l'iGPU 7-9 ms par capture (wait_gpu) : chute de FPS pendant un
    // partage. WLR_RENDER_DRM_DEVICE explicite reste prioritaire.
    if (!getenv("WLR_RENDER_DRM_DEVICE")) {
        String node = godot_render_node();
        if (!node.is_empty() && access(node.utf8().get_data(), R_OK | W_OK) == 0) {
            setenv("WLR_RENDER_DRM_DEVICE", node.utf8().get_data(), 1);
            UtilityFunctions::print("waylandgodot: window renderer on Godot's GPU (", node, ")");
        }
    }

    // Désormais, le pipeline Vulkan zero-copy importe les DMA-BUF
    // directement comme VkImage — pas de readback CPU. Le renderer GPU
    // (GLES2/GBM) est donc préféré car il active DMA-BUF, nécessaire pour
    // l'import Vulkan. Pixman n'est que le fallback si le GPU indisponible.
    if (getenv("WAYLANDGODOT_FORCE_PIXMAN")) {
        setenv("WLR_RENDERER", "pixman", 1);
        renderer = wlr_renderer_autocreate(backend);
        if (!renderer) {
            UtilityFunctions::printerr("waylandgodot: wlr_renderer_autocreate failed ",
                "(is even Pixman unavailable?)");
            return;
        }
        allocator = wlr_allocator_autocreate(backend, renderer);
        dmabuf_available = false;
        UtilityFunctions::print("waylandgodot: using Pixman renderer (CPU, forced)");
    }

    // Try GPU renderer first — enables DMA-BUF + Vulkan zero-copy. Le
    // pipeline est validé par une VRAIE sonde (buffer dmabuf + import
    // Vulkan) : certains environnements (VM sans accélération 3D,
    // virtio-gpu, lavapipe) annoncent le dmabuf mais échouent ensuite à
    // gbm_bo_create / vkAllocateMemory (VK_ERROR_INCOMPATIBLE_DRIVER) →
    // boucle d'erreurs et fenêtres noires. La sonde détecte ça dès le
    // démarrage et on bascule alors sur Pixman.
    if (!renderer) {
        renderer = wlr_renderer_autocreate(backend);
        if (renderer) {
            allocator = wlr_allocator_autocreate(backend, renderer);
            if (check_dmabuf_linear_available() && probe_dmabuf_vulkan_import()) {
                dmabuf_available = true;
                gpu_pipeline_active = true;
                UtilityFunctions::print("waylandgodot: renderer GPU (GLES2/GBM), "
                    "pipeline Vulkan zero-copy active (DMA-BUF → VkImage → Texture2DRD)");
            } else {
                dmabuf_available = false;
                gpu_pipeline_active = false;
                UtilityFunctions::print("waylandgodot: GPU renderer created but pipeline "
                    "dmabuf/Vulkan unusable (probe failed), Pixman fallback");
            }
        }
    }

    // Fallback: Pixman (rendu logiciel, pas de DMA-BUF)
    if (!renderer || (!dmabuf_available && !getenv("WAYLANDGODOT_FORCE_PIXMAN"))) {
        if (renderer) {
            wlr_allocator_destroy(allocator);
            wlr_renderer_destroy(renderer);
            renderer = nullptr;
            allocator = nullptr;
            // La sonde a pu laisser vulkan_import initialisé (init OK mais
            // import échoué) : on remet tout à zéro avant de repartir en CPU.
            vulkan_import.cleanup();
        }
        setenv("WLR_RENDERER", "pixman", 1);
        renderer = wlr_renderer_autocreate(backend);
        if (!renderer) {
            UtilityFunctions::printerr("waylandgodot: wlr_renderer_autocreate failed ",
                "(is even Pixman unavailable?)");
            return;
        }
        allocator = wlr_allocator_autocreate(backend, renderer);
        dmabuf_available = false;
        gpu_pipeline_active = false;
        UtilityFunctions::print("waylandgodot: using Pixman renderer (CPU, fallback)");
    }

    wlr_renderer_init_wl_display(renderer, display);

    // wl_shm : indispensable pour les clients qui rendent en CPU via des
    // buffers partagés (waybar/Cairo, et le fallback des toolkits quand le
    // dma-buf est indisponible). Sans ce global, waybar échoue avec
    // "Failed to acquire the required resources" (le global wl_shm n'est
    // jamais annoncé), et GTK/Qt en shm-fallback ne peuvent pas committer.
    // NOTE : wlr_renderer_init_wl_display() ci-dessus crée DÉJÀ wl_shm (et
    // zwp_linux_dmabuf_v1 si le renderer expose des formats DMABUF). Ne pas
    // rappeler wlr_renderer_init_wl_shm() / wlr_linux_dmabuf_v1_create_* ici :
    // un double global wl_shm fait segfault les clients Qt5 (QWaylandShm::
    // handle_format lors du roundtrip du registry), et le double dmabuf est
    // inutile.

    // --- Initialiser le pipeline Vulkan zero-copy si possible ---------
    //     Déjà fait par probe_dmabuf_vulkan_import() pendant la sélection
    //     du renderer : la sonde a validé l'import réel d'un dmabuf dans
    //     le RenderingDevice de Godot avant d'activer le pipeline.

    wlr_output *fake_output = wlr_headless_add_output(backend, 1280, 720);
    if (fake_output) {
        headless_output = fake_output;
        // Attacher renderer + allocator à l'output. Sans cela, dès qu'un
        // client (portal-wlr/OBS, via zwlr_screencopy_v1 ou la source
        // ext_image_capture "output") déclenche wlr_output_configure_
        // primary_swapchain, wlroots tue le processus dans create_swapchain
        // (assertion output->allocator != NULL, types/output/swapchain.c).
        if (!wlr_output_init_render(fake_output, allocator, renderer)) {
            UtilityFunctions::printerr("waylandgodot: wlr_output_init_render failed "
                "(allocator/renderer caps incompatible with headless backend)");
        }
        wlr_output_state state;
        wlr_output_state_init(&state);
        wlr_output_state_set_enabled(&state, true);
        wlr_output_state_set_custom_mode(&state, 1920, 1080, 0);
        wlr_output_commit_state(fake_output, &state);
        wlr_output_state_finish(&state);
        wlr_output_create_global(fake_output, display);
    } else {
        UtilityFunctions::printerr("waylandgodot: failed to create dummy output");
    }

    // zxdg_output_manager_v1 : requis par waybar 0.15 (et ses modules GTK),
    // qui échoue avec "Failed to acquire required resources." si le global
    // n'est pas annoncé. Le layout est minimal (un seul output à l'origine).
    output_layout = wlr_output_layout_create(display);
    if (output_layout) {
        wlr_output_layout_add_auto(output_layout, fake_output);
        if (!wlr_xdg_output_manager_v1_create(display, output_layout)) {
            UtilityFunctions::printerr("waylandgodot: failed to create zxdg_output_manager_v1 global");
        }
    } else {
        UtilityFunctions::printerr("waylandgodot: failed to create output layout");
    }

    compositor = wlr_compositor_create(display, 6, renderer);
    xdg_shell = wlr_xdg_shell_create(display, 3);
    wlr_viewporter_create(display);
    // Netteté selon la distance (lot H) : le jeu annonce une échelle > 1 aux fenêtres vues de près.
    wlr_fractional_scale_manager_v1_create(display, 1);
    wlr_subcompositor_create(display);

    // xdg-decoration-unstable-v1 : voir commentaire dans le header. Sans ce
    // global, xwayland-satellite dessine ses propres décorations et produit
    // des min/max invalides pour les fenêtres sans taille max (Electron,
    // github-desktop) → protocol error → panic → plus aucun X11 ne marche.
    xdg_decoration_manager = wlr_xdg_decoration_manager_v1_create(display);
    if (!xdg_decoration_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create xdg_decoration_manager_v1 global");
    } else {
        new_toplevel_decoration_listener.notify = WlrCompositor::on_new_toplevel_decoration;
        wl_signal_add(&xdg_decoration_manager->events.new_toplevel_decoration,
            &new_toplevel_decoration_listener);
    }

    // wlr-layer-shell-unstable-v1 (waybar, rofi, notifications...). Le
    // header de protocole est généré depuis protocols/ par le SConstruct.
    layer_shell = wlr_layer_shell_v1_create(display, 4);
    if (!layer_shell) {
        UtilityFunctions::printerr("waylandgodot: failed to create wlr-layer-shell-v1 global");
    } else {
        new_layer_surface_listener.notify = WlrCompositor::on_new_layer_surface;
        wl_signal_add(&layer_shell->events.new_surface, &new_layer_surface_listener);
    }

    // ext-session-lock-v1 : le lockscreen de quickshell/dms (WlSessionLock
    // → ext_session_lock_manager_v1). Sans ce global, `dms ipc lock lock`
    // passe bien le shell en mode verrouillé mais aucune surface de
    // verrouillage ne peut être créée → écran noir/rien ne s'affiche.
    session_lock_manager = wlr_session_lock_manager_v1_create(display);
    if (!session_lock_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create ext_session_lock_manager_v1 global");
    } else {
        new_session_lock_listener.notify = WlrCompositor::on_new_session_lock;
        wl_signal_add(&session_lock_manager->events.new_lock, &new_session_lock_listener);
    }

    // Session idle : ext_idle_notifier_v1 (les clients s'abonnent pour être
    // notifiés quand la session devient idle) + zwp_idle_inhibit_v1 (les
    // clients comme les lecteurs vidéo inhibent l'idle). wlroots gère le
    // comptage des timeouts ; le compositeur notifie chaque activité via
    // notify_activity() (voir les forward d'input) et bascule l'inhibition
    // via update_idle_inhibited().
    idle_notifier = wlr_idle_notifier_v1_create(display);
    if (!idle_notifier) {
        UtilityFunctions::printerr("waylandgodot: failed to create ext_idle_notifier_v1 global");
    }
    idle_inhibit_manager = wlr_idle_inhibit_v1_create(display);
    if (!idle_inhibit_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create zwp_idle_inhibit_manager_v1 global");
    } else {
        new_idle_inhibitor_listener.notify = WlrCompositor::on_new_idle_inhibitor;
        wl_signal_add(&idle_inhibit_manager->events.new_inhibitor, &new_idle_inhibitor_listener);
    }

    // Capture pour xdg-desktop-portal-wlr (OBS). wlroots fournit le manager
    // ext_image_copy_capture_v1 (sessions/frames), les sources "output"
    // (capture écran, alimentées par les commits de headless_output — voir
    // present_viewport_frame) et la liste des toplevels. Le manager de
    // sources "foreign toplevel" (capture fenêtre) n'existe pas dans
    // wlroots 0.19.3 : on l'implémente ici (voir
    // ext_foreign_toplevel_image_capture_source.c).
    image_copy_capture_manager = wlr_ext_image_copy_capture_manager_v1_create(display, 1);
    if (!image_copy_capture_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create ext_image_copy_capture_manager_v1 global");
    }
    output_image_capture_source_manager = wlr_ext_output_image_capture_source_manager_v1_create(display, 1);
    if (!output_image_capture_source_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create ext_output_image_capture_source_manager_v1 global");
    }
    foreign_toplevel_list = wlr_ext_foreign_toplevel_list_v1_create(display, 1);
    if (!foreign_toplevel_list) {
        UtilityFunctions::printerr("waylandgodot: failed to create ext_foreign_toplevel_list_v1 global");
    }
    foreign_toplevel_source_manager = wl_global_create(display,
        &ext_foreign_toplevel_image_capture_source_manager_v1_interface, 1, this,
        WlrCompositor::on_foreign_toplevel_source_manager_bind);
    if (!foreign_toplevel_source_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create ext_foreign_toplevel_image_capture_source_manager_v1 global");
    }
    create_obs_cursor_global();
    // Fallback zwlr_screencopy_v1 pour les clients qui ne connaissent que ce
    // protocole (capture depuis les commits output, cf. present_viewport_frame).
    screencopy_manager = wlr_screencopy_manager_v1_create(display);
    if (!screencopy_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create zwlr_screencopy_manager_v1 global");
    }

    // Nécessaire pour les clients qui rendent via GPU/dmabuf (ex: Firefox
    // + WebRender). Sans ce global, ces clients tentent de committer des
    // buffers dmabuf que le compositeur ne peut pas interpréter -> la
    // fenêtre se mappe (xdg-shell OK) mais rien n'est jamais affiché.
    // NOTE : déjà créé par wlr_renderer_init_wl_display() (cf. plus haut).
    seat = wlr_seat_create(display, "seat0");

    // Drag-and-drop: écouter les demandes de drag des clients (Dolphin, etc.)
    // et les accepter pour que le protocole wl_data_device fonctionne.
    request_start_drag_listener.notify = WlrCompositor::on_request_start_drag;
    wl_signal_add(&seat->events.request_start_drag, &request_start_drag_listener);

    // Drag-and-drop icon: suivre le drag actif pour afficher l'icône.
    start_drag_listener.notify = WlrCompositor::on_start_drag;
    wl_signal_add(&seat->events.start_drag, &start_drag_listener);

    wlr_data_device_manager_create(display);
    wlr_primary_selection_v1_device_manager_create(display);
    // Data-control (ext + wlr) : accès au presse-papier pour les clients sans focus (wl-copy/wl-paste,
    // gestionnaires de presse-papier du shell). Sans ces globals, wl-copy retombe sur une fenêtre 1x1
    // « wl-clipboard » pour obtenir le focus clavier, qui apparaissait dans la scène à chaque copie.
    wlr_ext_data_control_manager_v1_create(display, 1);
    wlr_data_control_manager_v1_create(display);

    // Presse-papier fonctionnel entre fenêtres : sans ces deux listeners,
    // les globals ci-dessus sont bien annoncés aux clients mais aucune
    // source n'est jamais acceptée par le seat -> copier dans une fenêtre
    // et coller dans une autre ne fait rien.
    request_set_selection_listener.notify = WlrCompositor::on_request_set_selection;
    wl_signal_add(&seat->events.request_set_selection, &request_set_selection_listener);

    request_set_primary_selection_listener.notify = WlrCompositor::on_request_set_primary_selection;
    wl_signal_add(&seat->events.request_set_primary_selection, &request_set_primary_selection_listener);

    // Relie le presse-papier Godot (sous KMS, en mémoire) à celui des fenêtres.
    clipboard_init();

    // Pointer constraints (zwp_pointer_constraints_v1) + relative pointer
    // (zwp_relative_pointer_v1) — nécessaires pour les jeux FPS qui
    // demandent un pointer lock via zwp_pointer_constraints_v1::lock_pointer.
    pointer_constraints = wlr_pointer_constraints_v1_create(display);
    relative_pointer_manager = wlr_relative_pointer_manager_v1_create(display);

    // zwp_pointer_gestures_v1 : les clients (Gwenview, Firefox, Qt/KDE…)
    // créent des objets de geste (pinch/swipe/hold) depuis le pointeur du
    // seat. Sans ce global, Qt annonce l'extension en version 0 : les
    // proxies restent NULL, et Gwenview appelle release() sur un proxy NULL
    // dans le destructeur de WaylandGestures → wl_proxy_get_version(NULL) →
    // segfault à chaque navigation d'image. Annoncer le protocole suffit à
    // désamorcer le crash ; les événements de geste (touchpad) restent à
    // implémenter via wlr_pointer_gestures_v1_send_*_*.
    pointer_gestures = wlr_pointer_gestures_v1_create(display);
    if (!pointer_gestures) {
        UtilityFunctions::printerr("waylandgodot: failed to create zwp_pointer_gestures_v1 global");
    }

    new_constraint_listener.notify = WlrCompositor::on_new_constraint;
    wl_signal_add(&pointer_constraints->events.new_constraint, &new_constraint_listener);

    wlr_keyboard_init(&virtual_keyboard, &waylandgodot_KEYBOARD_IMPL, "waylandgodot-vkbd");

    // Keymap xkb par défaut (layout "fr"). Configurable depuis le jeu via
    // set_keyboard_layout (menu pause) : reload_keymap() est réappelé à chaud.
    reload_keymap();

    wlr_seat_set_keyboard(seat, &virtual_keyboard);
    wlr_seat_set_capabilities(seat, WL_SEAT_CAPABILITY_POINTER | WL_SEAT_CAPABILITY_KEYBOARD);

    keyboard_key_listener.notify = WlrCompositor::on_keyboard_key;
    wl_signal_add(&virtual_keyboard.events.key, &keyboard_key_listener);
    keyboard_modifiers_listener.notify = WlrCompositor::on_keyboard_modifiers;
    wl_signal_add(&virtual_keyboard.events.modifiers, &keyboard_modifiers_listener);

    // Diagnostics popups : début/fin du grab pointeur xdg-popup. La fin du
    // grab == popup_done envoyé aux clients == menu fermé par le compositeur.
    pointer_grab_begin_listener.notify = WlrCompositor::on_pointer_grab_begin;
    wl_signal_add(&seat->events.pointer_grab_begin, &pointer_grab_begin_listener);
    pointer_grab_end_listener.notify = WlrCompositor::on_pointer_grab_end;
    wl_signal_add(&seat->events.pointer_grab_end, &pointer_grab_end_listener);

    // Curseur custom des clients : wl_pointer.set_cursor → surface curseur
    // capturée par fenêtre pour que le mode focus adopte l'apparence du
    // curseur de l'application en focus.
    request_set_cursor_listener.notify = WlrCompositor::on_request_set_cursor;
    wl_signal_add(&seat->events.request_set_cursor, &request_set_cursor_listener);

    // Saisie de texte : text_input_v3 / input_method_v2 / virtual_keyboard_v1 (text_input.cpp).
    setup_text_input();
    // linux_drm_syncobj_v1 : auto sur NVIDIA, CYBERREALM_EXPLICIT_SYNC=1/0 pour forcer (explicit_sync.cpp).
    setup_explicit_sync();
    // wp_fifo_v1 : sans lui SDL 3.4 retombe sur XWayland (fifo.cpp).
    setup_fifo();

    // wp_cursor_shape_v1 : curseur demandé par forme (cursor_shape.cpp).
    cursor_shape_manager = wlr_cursor_shape_manager_v1_create(display, 1);
    if (cursor_shape_manager) {
        cursor_shape_request_listener.notify = WlrCompositor::on_cursor_shape_request;
        wl_signal_add(&cursor_shape_manager->events.request_set_shape, &cursor_shape_request_listener);
        cursor_shape_listening = true;
    } else {
        UtilityFunctions::printerr("waylandgodot: failed to create wp_cursor_shape_manager_v1 global");
    }

    // Focus clavier du seat : état « activated » des handles foreign-toplevel
    // et activation des inhibiteurs de raccourcis (foreign_toplevel_mgmt.cpp).
    keyboard_focus_change_listener.notify = WlrCompositor::on_keyboard_focus_change;
    wl_signal_add(&seat->keyboard_state.events.focus_change, &keyboard_focus_change_listener);
    keyboard_focus_listening = true;

    // zwlr_foreign_toplevel_management_v1 : barres de tâches (waybar wlr/taskbar…).
    foreign_toplevel_manager = wlr_foreign_toplevel_manager_v1_create(display);
    if (!foreign_toplevel_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create zwlr_foreign_toplevel_manager_v1 global");
    }

    // xdg_activation_v1 : mise en avant demandée par une app (foreign_toplevel_mgmt.cpp).
    xdg_activation = wlr_xdg_activation_v1_create(display);
    if (xdg_activation) {
        xdg_activation_request_listener.notify = WlrCompositor::on_xdg_activation_request;
        wl_signal_add(&xdg_activation->events.request_activate, &xdg_activation_request_listener);
        xdg_activation_listening = true;
    } else {
        UtilityFunctions::printerr("waylandgodot: failed to create xdg_activation_v1 global");
    }

    // zwp_keyboard_shortcuts_inhibit_v1 : VM / bureau à distance (shortcuts_inhibit.cpp).
    shortcuts_inhibit_manager = wlr_keyboard_shortcuts_inhibit_v1_create(display);
    if (shortcuts_inhibit_manager) {
        new_shortcuts_inhibitor_listener.notify = WlrCompositor::on_new_shortcuts_inhibitor;
        wl_signal_add(&shortcuts_inhibit_manager->events.new_inhibitor, &new_shortcuts_inhibitor_listener);
        shortcuts_inhibit_listening = true;
    } else {
        UtilityFunctions::printerr("waylandgodot: failed to create zwp_keyboard_shortcuts_inhibit_manager_v1 global");
    }

    new_toplevel_listener.notify = WlrCompositor::on_new_toplevel;
    wl_signal_add(&xdg_shell->events.new_toplevel, &new_toplevel_listener);

    // Socket à nom STABLE ("cyberrealm-0") : les apps lancées dans le jeu
    // (cyberrealm-launch depuis Plasma, ou launc_app in-game) utilisent ce
    // nom de socket via WAYLAND_DISPLAY pour se connecter au compositeur du
    // jeu. Un socket orphelin (crash précédent) est supprimé d'abord, sinon
    // wl_display_add_socket échoue. En cas de collision, repli sur un nom
    // aléatoire (dans ce cas les apps du bureau ne seront pas redirigées).
    const char *socket = nullptr;
    {
        const char *rt = getenv("XDG_RUNTIME_DIR");
        bool live_owner = false;
        if (rt) {
            std::string path = std::string(rt) + "/cyberrealm-0";
            // Le verrou <socket>.lock est tenu (flock) par le compositeur vivant
            // qui possède le socket. S'il l'est, NE PAS supprimer le socket : une
            // 2e instance (test headless, relance) le détachait du système de
            // fichiers, et plus aucune app ne pouvait se connecter à cyberrealm-0
            // (« Failed to create wl_display »). On retombe alors sur un nom auto.
            int lfd = open((path + ".lock").c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0660);
            if (lfd >= 0) {
                if (flock(lfd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK) {
                    live_owner = true;
                }
                close(lfd);   // libère notre test de verrou
            }
            if (!live_owner) {
                unlink(path.c_str());
            }
        }
        if (!live_owner && wl_display_add_socket(display, "cyberrealm-0") == 0) {
            socket = "cyberrealm-0";
        } else {
            socket = wl_display_add_socket_auto(display);
        }
    }
    if (!socket) {
        UtilityFunctions::printerr("waylandgodot: unable to create Wayland socket");
        return;
    }
    setenv("WAYLAND_DISPLAY", socket, 1);
    setenv("XDG_CURRENT_DESKTOP", portal_backend.utf8().get_data(), 1);
    
    // --- VARIABLES D'ENVIRONNEMENT WAYLAND ET SYSTÈME ---
    
    // 1. Session et Toolkits Wayland
    setenv("XDG_SESSION_TYPE", "wayland", 0);
    setenv("GDK_BACKEND", "wayland", 0);       
    setenv("QT_QPA_PLATFORM", "wayland", 0);   
    setenv("MOZ_ENABLE_WAYLAND", "1", 0);      
    setenv("_JAVA_AWT_WM_NONREPARENTING", "1", 0);

    // 2. Désactiver les portails (très utile pour éviter les blocages sur les FileDialogs GTK)
    // On utilise '1' pour forcer l'écrasement quoi qu'il arrive
    setenv("GTK_USE_PORTAL", "0", 1);
    setenv("GIO_USE_PORTALS", "0", 1);
    // ----------------------------------------------------

    // 3. Thème sombre : force les apps GTK (GTK3/GTK4, et Firefox qui suit la
    // préférence GTK) à s'ouvrir en sombre, cohérent avec l'ambiance du jeu.
    // Écrasement forcé : le thème sombre prime sur un éventuel GTK_THEME.
    // setenv("GTK_THEME", "Adwaita:dark", 1);
    // 4. Qt/KDE : sans XDG_CURRENT_DESKTOP=KDE, Qt choisit un platformtheme
    // générique qui ignore kdeglobals → apps KDE (Dolphin...) en clair. Forcer
    // le platformtheme "kde" (KDEPlasmaPlatformTheme6 de plasma-integration)
    // fait lire ~/.config/kdeglobals directement → même rendu sombre que le
    // host. Laisse XDG_CURRENT_DESKTOP=dwl:wlr intact pour la capture OBS.
    setenv("QT_QPA_PLATFORMTHEME", "kde", 0);
    // ----------------------------------------------------
    


    if (!polkit_agent_path.is_empty()) {
        launch_polkit_agent();
    }

    if (!wlr_backend_start(backend)) {
        UtilityFunctions::printerr("waylandgodot: backend start failed");
        return;
    }

    // Curseur Wayland : wlr_cursor + wlr_xcursor_manager. Le curseur est
    // requis pour que zwlr_screencopy_v1 et ext_image_capture supportent le
    // cursor mode embedded (mode 1). Sans lui, xdg-desktop-portal-wlr rejette
    // la demande → "Unavailable cursor mode 1" → OBS ne peut pas capturer.
    // Le curseur est rendu dans le frame screencopy par wlroots
    // automatiquement lorsque le wlr_cursor est attaché à l'output layout.
    // INIT APRÈS wlr_backend_start : l'output headless doit être démarré
    // avant toute opération cursor (attach/warp/set_xcursor).
    UtilityFunctions::print("waylandgodot: init cursor...");
    cursor = wlr_cursor_create();
    if (cursor) {
        // Thème/taille posés avant le démarrage par set_cursor_theme
        // (XCURSOR_THEME/SIZE), sinon thème « default » en 24.
        const char *xt = getenv("XCURSOR_THEME");
        const char *xs = getenv("XCURSOR_SIZE");
        int xsize = xs ? atoi(xs) : 24;
        if (xsize <= 0) xsize = 24;
        cursor_manager = wlr_xcursor_manager_create((xt && *xt) ? xt : nullptr, (uint32_t)xsize);
        if (cursor_manager) {
            wlr_xcursor_manager_load(cursor_manager, 1.0f);
            UtilityFunctions::print("waylandgodot: wlr_cursor + xcursor_manager OK");
        } else {
            UtilityFunctions::printerr("waylandgodot: xcursor_manager creation failed");
        }
    } else {
        UtilityFunctions::printerr("waylandgodot: wlr_cursor creation failed");
    }

    UtilityFunctions::print("waylandgodot: headless compositor ready on ", socket);
}

static void wlr_surface_send_frame_done_tree(wlr_surface *surface,
                                             const timespec *now) {
    if (!surface) {
        return;
    }
    wlr_surface_for_each_surface(surface,
        +[](wlr_surface *sub, int, int, void *data) {
            wlr_surface_send_frame_done(sub, static_cast<const timespec *>(data));
        },
        const_cast<timespec *>(now));
}

// Récolte les zombies orphelins. Le jeu est PR_SET_CHILD_SUBREAPER : les
// démons relancés par les apps (ksystemstats, etc.) redeviennent ses enfants à
// la mort de leur parent, et personne ne les attendait avant shutdown_apps() —
// ils restaient <defunct> toute la session. On ne fait PAS waitpid(-1) : Godot
// attend lui-même certains enfants (OS.execute, OS.is_process_running +
// get_process_exit_code pour rsync) et un waitpid global lui volerait le code
// de sortie. On ne récolte donc que les zombies directs restés en l'état plus
// de REAP_GRACE_MS (Godot sonde bien plus vite), un pid à la fois.
static void reap_stale_zombies() {
    static constexpr long REAP_SCAN_INTERVAL_MS = 1000;
    static constexpr long REAP_GRACE_MS = 5000;
    static std::unordered_map<pid_t, long> first_seen;
    static long last_scan_ms = 0;

    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    long now_ms = ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
    if (now_ms - last_scan_ms < REAP_SCAN_INTERVAL_MS) {
        return;
    }
    last_scan_ms = now_ms;

    DIR *dir = opendir("/proc");
    if (!dir) {
        return;
    }
    const pid_t self = getpid();
    std::vector<pid_t> zombies;
    dirent *ent;
    while ((ent = readdir(dir)) != nullptr) {
        if (ent->d_name[0] < '0' || ent->d_name[0] > '9') {
            continue;
        }
        pid_t pid = (pid_t)atoi(ent->d_name);
        char path[64];
        snprintf(path, sizeof(path), "/proc/%d/stat", (int)pid);
        FILE *f = fopen(path, "r");
        if (!f) {
            continue;
        }
        char buf[512];
        size_t n = fread(buf, 1, sizeof(buf) - 1, f);
        fclose(f);
        buf[n] = '\0';
        // Format : "pid (comm) S ppid ..." — comm peut contenir espaces/parenthèses.
        char *rp = strrchr(buf, ')');
        if (!rp || rp[1] != ' ') {
            continue;
        }
        char state = 0;
        int ppid = 0;
        if (sscanf(rp + 2, "%c %d", &state, &ppid) == 2 && state == 'Z' && ppid == self) {
            zombies.push_back(pid);
        }
    }
    closedir(dir);

    // Oublier les pids qui ne sont plus zombies (récoltés par Godot, etc.).
    for (auto it = first_seen.begin(); it != first_seen.end();) {
        if (std::find(zombies.begin(), zombies.end(), it->first) == zombies.end()) {
            it = first_seen.erase(it);
        } else {
            ++it;
        }
    }
    for (pid_t pid : zombies) {
        auto it = first_seen.find(pid);
        if (it == first_seen.end()) {
            first_seen[pid] = now_ms;
        } else if (now_ms - it->second >= REAP_GRACE_MS) {
            waitpid(pid, nullptr, WNOHANG);
            first_seen.erase(it);
        }
    }
}

void WlrCompositor::_process(double delta) {
    if (!event_loop) return;

    reap_stale_zombies();

    // Flush deferred Vulkan releases from last frame BEFORE dispatching
    // new events (which may trigger new captures).
    if (gpu_pipeline_active) {
        vulkan_import.flush_pending();
    }

    wl_event_loop_dispatch(event_loop, 0);
    clipboard_poll();
    if (display) wl_display_flush_clients(display);

    // Clôturer un geste pinch resté sans update depuis trop longtemps.
    if (pinch_active && pointer_gestures && seat &&
        (get_time_msec() - pinch_last_update_ms) > PINCH_END_TIMEOUT_MS) {
        wlr_pointer_gestures_v1_send_pinch_end(pointer_gestures, seat,
            get_time_msec(), false);
        pinch_active = false;
    }
    if (finger_scroll_active && (get_time_msec() - finger_scroll_last_ms) > FINGER_SCROLL_STOP_MS) {
        stop_pointer_axis_finger();
    }



    timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);

    // EMA du temps de frame principal → niveau de pression de capture.
    // Ce delta inclut le rendu Godot ET les captures de la frame précédente :
    // c'est exactement la charge qu'on veut réguler.
    {
        uint64_t now_us = (uint64_t)now.tv_sec * 1000000u + (uint64_t)(now.tv_nsec / 1000);
        if (capture_last_frame_us != 0) {
            double dt_ms = (double)(now_us - capture_last_frame_us) / 1000.0;
            // Ignore les deltas aberrants (pause, gdb, première frame après
            // un long gel) pour ne pas fausser l'EMA.
            if (dt_ms > 0.0 && dt_ms < 500.0) {
                // Plafond anti-hitch : voir CAPTURE_PRESSURE_SAMPLE_CLAMP_MS.
                // Un frame isolé très long ne doit pas monter la pression —
                // seule une charge SOUTENUE doit la monter.
                const double sample = dt_ms < CAPTURE_PRESSURE_SAMPLE_CLAMP_MS
                    ? dt_ms : CAPTURE_PRESSURE_SAMPLE_CLAMP_MS;
                capture_frame_ms_ema = capture_frame_ms_ema == 0.0
                    ? sample : capture_frame_ms_ema * 0.9 + sample * 0.1;
            }
        }
        capture_last_frame_us = now_us;
        if (OS::get_singleton()->get_environment("CYBERREALM_CAPTURE_UNTHROTTLED") == "1") {
            capture_pressure = 0;
        } else {
            // Hystérésis : montée d'un palier immédiate (protéger le FPS),
            // descente d'un palier seulement après ~2 s d'accalmie durable
            // (EMA sous le seuil bas) — sinon on oscille à chaque frame
            // entre dégrader et relâcher, ce qui fait varier la cadence
            // sans jamais stabiliser le GPU.
            static constexpr uint64_t CAPTURE_PRESSURE_GRACE_US = 2'000'000;
            int candidate = capture_frame_ms_ema >= CAPTURE_CRITICAL_FRAME_MS ? 2 :
                capture_frame_ms_ema >= CAPTURE_PRESSURE_FRAME_MS ? 1 : 0;
            if (candidate > capture_pressure) {
                capture_pressure = candidate;
                capture_below_since_us = 0;
            } else if (candidate < capture_pressure) {
                if (capture_frame_ms_ema < CAPTURE_PRESSURE_FRAME_MS) {
                    if (capture_below_since_us == 0) {
                        capture_below_since_us = now_us;
                    } else if (now_us - capture_below_since_us >= CAPTURE_PRESSURE_GRACE_US) {
                        capture_pressure--;
                        // Réarme pour le palier suivant (descente progressive).
                        capture_below_since_us = now_us;
                    }
                } else {
                    capture_below_since_us = 0;
                }
            } else {
                capture_below_since_us = 0;
            }
        }
        if (capture_pressure != capture_pressure_logged) {
            UtilityFunctions::print("waylandgodot: [capture] frame=", capture_frame_ms_ema,
                "ms -> pressure ", capture_pressure, " (unshared windows: ",
                SLOW_INTERVALS_US[capture_pressure] / 1000, " ms, shared: ",
                FAST_INTERVALS_US[capture_pressure] / 1000, " ms)");
            capture_pressure_logged = capture_pressure;
        }
    }

    // Échéance wp_fifo_v1 : libérer les commits retenus avant les frame done.
    fifo_refresh();

    for (auto &pair : windows) {
        WindowState &ws = pair.second;
        wlr_surface_send_frame_done_tree(ws.toplevel->base->surface, &now);
    }
    for (auto &pair : popups) {
        PopupState &ps = pair.second;
        if (ps.popup && ps.popup->base && ps.popup->base->surface) {
            wlr_surface_send_frame_done_tree(ps.popup->base->surface, &now);
        }
    }
    for (auto &pair : layer_surfaces) {
        LayerSurfaceState &ls = pair.second;
        wlr_surface *surf = ls.layer_surface ? ls.layer_surface->surface : nullptr;
        if (surf && surf->mapped) {
            wlr_surface_send_frame_done_tree(surf, &now);
        }
        // Suivi des changements de keyboard_interactive (set_keyboard_interactivity
        // du client, ex. popout DMS passé en EXCLUSIVE après son premier frame).
        // Détecté ici à chaque frame — un simple compare int, et uniquement sur
        // les surfaces encore mappées — pour émettre le signal *_changed qui
        // maintient layer_rects[id].kb synchronisé (sinon le tie-break du
        // hit-testing à z égal se fie à la valeur figée du map).
        if (surf && surf->mapped) {
            int kb = (int)ls.layer_surface->current.keyboard_interactive;
            if (kb != ls.last_keyboard_interactive) {
                ls.last_keyboard_interactive = kb;
                // Le focus clavier SUIT l'interactivité, pas seulement le map : un client qui
                // bascule NONE <-> EXCLUSIVE après coup (overlay de Ludodex, popout DMS) doit
                // prendre le clavier en passant en EXCLUSIVE et le RENDRE en repassant en NONE.
                // Sans ce retour, keyboard_focus_layer_id restait collé sur une surface qui ne
                // veut plus de clavier : le jeu croyait qu'un layer le gardait (keyboard_busy)
                // et plus aucune touche n'atteignait CyberRealm ni les fenêtres.
                if (kb == ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE) {
                    unfocus_layer_surface(ls);
                } else if (kb == ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE &&
                        ls.layer_surface->current.layer != ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND) {
                    focus_layer_surface(ls);
                }
                emit_signal("layer_surface_keyboard_interactive_changed", ls.id, kb);
            }
        }
    }
    for (auto &pair : session_lock.surfaces) {
        SessionLockSurfaceState &ss = pair.second;
        wlr_surface *surf = ss.lock_surface ? ss.lock_surface->surface : nullptr;
        if (surf && surf->mapped) {
            wlr_surface_send_frame_done_tree(surf, &now);
        }
    }
    // Envoyer les frame done TOUT DE SUITE. Sans ce flush, ils restaient dans
    // le tampon jusqu'au flush de la frame suivante — qui suit le dispatch :
    // un client vsync (FIFO Vulkan, swap interval 1) recevait son callback
    // trop tard pour committer avant ce dispatch, et ne tournait qu'à une
    // image toutes les deux frames du jeu (moitié du max_fps).
    if (display) wl_display_flush_clients(display);

    // Recapture des fenêtres : uniquement celles dont le contenu a changé.
    // Un commit (racine via on_surface_commit, ou n'importe quelle
    // sous-surface via les SurfaceCommitTracker) pose ws.dirty. Dans un
    // compositeur 3D toutes les fenêtres sont visibles simultanément, mais
    // une fenêtre statique ne doit PAS être re-rendue à chaque frame : le
    // render pass GL + la synchronisation DMA-BUF bloquante + l'import
    // Vulkan coûtent chacun plusieurs ms, et le total grossissait
    // linéairement avec le nombre de fenêtres ouvertes. Le filet de
    // sécurité périodique (WINDOW_SAFETY_RECAPTURE_INTERVAL) rattrape les
    // sous-surfaces apparues entre deux sync.
    int window_captures_this_frame = 0;
    for (auto &pair : windows) {
        WindowState &ws = pair.second;
        if (ws.toplevel && ws.toplevel->base && ws.toplevel->base->surface) {
            sync_window_subsurfaces(ws);
            // Limite de fréquence de recapture : une fenêtre dirty (vidéo)
            // n'est recapturée que toutes les WINDOW_CAPTURE_INTERVAL_US µs
            // (temporel, pas un compteur de frames — voir la constante).
            // Sans ça, la capture tournerait à chaque frame pendant une
            // vidéo → surcharge du thread principal → lag du partage LAN,
            // risque de déconnexion.
            uint64_t now_us = (uint64_t)now.tv_sec * 1000000u + (uint64_t)(now.tv_nsec / 1000);
            // Cadence par fenêtre, modulée par la pression GPU : 60/s pour
            // les fenêtres partagées vidéo (le stream doit rester fluide),
            // 30/s pour les autres dirty (rafraîchissement des quads 3D).
            // La fenêtre affichée plein écran par le mode focus est traitée
            // comme partagée : son overlay 2D est alimenté par cette texture
            // et la fluidité du gameplay en dépend — même si le jeu rend à
            // 60+ fps, sans cette priorité sa texture ne serait recapturée
            // qu'à 30/s (puis 10/s en pression) et l'affichage saccaderait.
            // Sous pression, les deux cadences sont allongées par paliers
            // (voir SLOW_INTERVALS_US / FAST_INTERVALS_US).
            // La fenêtre ÉPINGLÉE dont le PiP est visible suit la même règle
            // (is_capture_priority) : c'est une image affichée à l'écran, et
            // c'est en mode focus que le PiP saccade le plus, puisque c'est
            // là que la pression GPU monte et allonge le palier SLOW.
            bool shared = video_share.is_shared(ws.id) || is_capture_priority(ws.id);
            uint64_t interval = shared ? FAST_INTERVALS_US[capture_pressure]
                                       : SLOW_INTERVALS_US[capture_pressure];
            // Échéance avec tolérance et phase conservée : exiger `now - dernière >= intervalle` au tick du jeu
            // faisait sauter une capture sur deux quand le jeu tourne à 60 ips (tick à 16,5 ms < 16,667 ms par la
            // gigue) → écarts 17/33 ms mélangés, ~40 images/s irrégulières dans la vidéo partagée. L'échéance avance
            // d'un intervalle exact (cadence moyenne tenue même à 144/165 ips) et se recale après un retard.
            const int64_t since = (int64_t)now_us - (int64_t)ws.last_capture_us;
            bool due = ws.dirty &&
                (ws.last_capture_us == 0 || since + (int64_t)CAPTURE_DUE_SLACK_US >= (int64_t)interval);
            bool safety = !ws.dirty && (frame_counter % WINDOW_SAFETY_RECAPTURE_INTERVAL) == 0;
            if (due || safety) {
                // Budget anti-stall (voir MAX_WINDOW_CAPTURES_PER_FRAME) :
                // au-delà, la fenêtre reste due pour une frame suivante.
                // Idem partagées vidéo, la fenêtre en focus plein écran ne
                // compte pas dans le budget : c'est l'image affichée à
                // l'écran, son rafraîchissement passe avant les quads 3D.
                if (!shared && window_captures_this_frame >= MAX_WINDOW_CAPTURES_PER_FRAME) {
                    continue;
                }
                ws.last_capture_us = (ws.last_capture_us != 0 && since < 2 * (int64_t)interval)
                    ? ws.last_capture_us + interval : now_us;
                // Partage vidéo inter-frame : le DMA-BUF de la fenêtre est
                // réutilisé à chaque capture (même mémoire GPU). Si l'encodeur
                // (thread worker) est encore en train de le lire, on ne le
                // re-rend PAS — un nouveau render pass écraserait les données
                // pendant l'encodage → corruption vidéo. On saute cette frame
                // (la texture locale garde le contenu précédent, un frame
                // sautée à ~60 fps est imperceptible).
                ws.capture_cache.wid = ws.id;
                if (video_share.is_active() && !video_share.window_ready(ws.id)) {
                    continue;
                }
                if (capture_surface(ws.toplevel->base->surface,
                        ws.texture, ws.width, ws.height, ws.capture_cache)) {
                    window_captures_this_frame++;
                    ws.dirty = false;
                    emit_signal("window_texture_updated", ws.id, ws.texture,
                        ws.width, ws.height);
                }
            }
        }
        // Capture fenêtre OBS : copier l'offscreen (toujours valide, même
        // sans recapture à cette frame) vers le buffer exact-size de la
        // source (s'il y a une session active).
        if (ws.image_source) {
            WlrCompositorToplevelSource *src = ws.image_source;
            if (src->num_started > 0 || src->needs_frame) {
                blit_toplevel_capture(src);
                // Émettre le frame event après chaque blit tant qu'une
                // session capture est active. wlroots ne rappelle
                // schedule_frame que si le damage de la session est non vide
                // — or wlr_ext_image_copy_capture_frame_v1_ready() le vide à
                // chaque frame — donc sans cette émission continue la capture
                // fenêtre restait figée après la première image (le capture
                // suivant ne déclenchait plus rien). La source output de
                // wlroots émet de même à chaque commit ; ici on émet à
                // chaque frame présentée, ce qui réarme le damage de la
                // session. Sans frame en vol copy_frame n'est pas appelé
                // (seule l'union de damage coûte) et le prochain capture de
                // la session est servi immédiatement.
                if (ws.width > 0 && ws.height > 0) {
                    pixman_region32_t damage;
                    pixman_region32_init_rect(&damage, 0, 0, ws.width, ws.height);
                    wlr_ext_image_capture_source_v1_frame_event event = { .damage = &damage };
                    wl_signal_emit_mutable(&src->base.events.frame, &event);
                    pixman_region32_fini(&damage);
                }
                src->needs_frame = false;
            }
        }
    }

    // Capture de fenêtres pour OBS (xdg-desktop-portal-wlr) : suivre les
    // contraintes (taille) de chaque source sur la géométrie courante de la
    // fenêtre. Les frame events, eux, sont émis dans la boucle de blit
    // ci-dessus.
    for (auto &pair : windows) {
        WindowState &ws = pair.second;
        if (!ws.image_source) continue;
        WlrCompositorToplevelSource *src = ws.image_source;
        if (ws.width > 0 && ws.height > 0 &&
                (ws.width != (int)src->base.width || ws.height != (int)src->base.height)) {
            update_toplevel_source_constraints(src);
        }
        // Source de curseur METADATA : synchroniser entered/position/
        // hotspot + frames avec l'état courant du pointeur du jeu.
        if (src->cursor.initialized) {
            update_toplevel_cursor(src);
        }
    }
    update_obs_cursor_sessions();

    // Recapture des popups à chaque frame (throttlé à 1 frame sur 2) :
    // Firefox rend le contenu des popups dans des sous-surfaces qui
    // committent indépendamment de la surface racine. Le commit_listener
    // du popup ne se déclenche pas sur ces commits, donc sans recapture
    // périodique la texture reste vide (alpha=0 -> shader discard -> popup
    // totalement transparent). Le contenu d'un popup (menu, dropdown,
    // tooltip) n'a pas besoin de suivre à 60Hz : recapturer à ~30Hz divise
    // par deux le coût (render pass + sync GPU + copie CPU + reupload
    // texture) de chaque popup ouvert, sans lag perceptible. Un popup
    // reste par ailleurs recapturé immédiatement sur son propre commit via
    // on_popup_commit, cette boucle n'est qu'un filet de sécurité pour les
    // sous-surfaces désynchronisées.
    frame_counter++;
    // Sous pression GPU, ralentir aussi le filet de sécurité des popups
    // (1 frame sur 2 → 1 sur 4/8) : chaque capture coûte un render pass +
    // une sync DMA-BUF, précisément ce qu'on cherche à économiser.
    uint64_t popup_modulo = capture_pressure >= 2 ? 8u : capture_pressure == 1 ? 4u : 2u;
    if ((frame_counter % popup_modulo) == 0) {
        for (auto &pair : popups) {
            PopupState &ps = pair.second;
            if (ps.popup && ps.popup->base && ps.popup->base->surface) {
                if (capture_surface(ps.popup->base->surface,
                        ps.texture, ps.width, ps.height, ps.capture_cache)) {
                    emit_signal("popup_texture_updated", ps.id, ps.texture,
                        ps.width, ps.height);
                }
            }
        }
    }

    // Recapture des layer surfaces : uniquement celles qui ont committé
    // depuis la dernière capture (dirty posé par on_layer_surface_commit),
    // plus un filet de sécurité périodique pour les sous-surfaces qui
    // committent indépendamment de la surface racine (rare côté quickshell,
    // mais le rendu passe alors par wlr_surface_for_each_surface). Une
    // surface statique (barre sans animation) n'est plus rendue/re-samplée
    // à chaque frame, et une surface animée n'est plus capturée deux fois
    // (commit handler + boucle).
    for (auto &pair : layer_surfaces) {
        LayerSurfaceState &ls = pair.second;
        wlr_surface *surf = ls.layer_surface ? ls.layer_surface->surface : nullptr;
        if (!surf || !surf->mapped) continue;
        // La couche background (fond d'écran) n'est rendue côté Godot que sur les
        // écrans secondaires de la session KMS (set_background_layer_capture), et
        // seulement quand le client la redessine : un fond d'écran est statique.
        if (ls.layer_surface->current.layer == ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND) {
            if (!capture_background_layers || !ls.dirty) {
                ls.dirty = false;
                continue;
            }
        } else {
            // Filet de sécurité espacé sous pression GPU (les commits posent
            // dirty de toute façon, ce n'est qu'un rattrapage périodique).
            uint64_t layer_interval = (uint64_t)LAYER_SAFETY_RECAPTURE_INTERVAL * (capture_pressure + 1);
            if (!ls.dirty && (frame_counter % layer_interval) != 0) {
                continue;
            }
        }
        if (!capture_surface(surf, ls.texture, ls.width, ls.height, ls.capture_cache)) {
            continue;
        }
        ls.dirty = false;
        emit_signal("layer_surface_texture_updated", ls.id, ls.texture,
            ls.width, ls.height);
    }

    // Recapture des surfaces de verrouillage (le lockscreen anime son fond
    // et son champ password; on le resample comme les autres surfaces).
    for (auto &pair : session_lock.surfaces) {
        SessionLockSurfaceState &ss = pair.second;
        wlr_surface *surf = ss.lock_surface ? ss.lock_surface->surface : nullptr;
        if (!surf || !surf->mapped) continue;
        if (!capture_surface(surf, ss.texture, ss.width, ss.height, ss.capture_cache)) {
            continue;
        }
        emit_signal("session_lock_surface_texture_updated", ss.id, ss.texture,
            ss.width, ss.height);
    }

    // Recapture du drag icon si un drag est actif.
    if (active_drag && active_drag->icon && active_drag->icon->surface) {
        if (capture_surface(active_drag->icon->surface,
                drag_icon_texture, drag_icon_width, drag_icon_height,
                drag_icon_cache)) {
            emit_signal("drag_icon_updated", drag_icon_texture,
                drag_icon_width, drag_icon_height);
        }
    } else if (drag_icon_texture.is_valid()) {
        drag_icon_texture = Ref<Texture2D>();
        drag_icon_width = 0;
        drag_icon_height = 0;
        RenderingDevice *rd = RenderingServer::get_singleton()->get_rendering_device();
        drag_icon_cache.reset(rd);
        emit_signal("drag_icon_removed");
    }
}

// --- Input ---------------------------------------------------------------

// =====================================================================
// Session idle (ext-idle-notify-v1 + zwp_idle_inhibit-v1)
// =====================================================================

// Signale une activité utilisateur (input) au notifier idle : wlroots
// réarme ses timers et reporte les notifications idle aux clients abonnés.
// Appelé par toutes les fonctions de forward d'input ci-dessous, et exposé
// à Godot pour couvrir l'input du joueur qui ne vise aucune surface.

// Recalcule l'état inhibé : vrai si au moins un inhibiteur zwp_idle_inhibit_v1
// a sa surface visible (mapped). Un inhibiteur posé sur une fenêtre masquée
// ou un popup fermé ne doit pas bloquer l'idle.








// Auto-guérison des boutons "perdus" : si on reçoit un appui alors que le
// bouton est déjà marqué enfoncé (un relâchement précédent s'est perdu, par
// ex. tombé dans le vide ou sur un popup sans gestion du clic droit),
// wlroots incrémenterait n_pressed et AVALERAIT le relâchement suivant : le
// client croirait le bouton enfoncé pour toujours (menu qui reste "coincé").
// On émet donc d'abord un relâchement synthétique vers la surface focusée
// (ce qui rétablit la cohérence côté client), puis le nouvel appui part
// normalement.

// Début du grab pointeur posé par un popup xdg (xdg_popup.grab) : GTK/
// Firefox vient de demander un popup menu et wlroots a instauré le grab.

// Fin du grab pointeur xdg-popup : wlroots a appelé xdg_popup_grab_end(),
// c'est-à-dire que popup_done a été envoyé à TOUS les popups du grab (GTK
// ferme alors le menu). C'est LE signal qui distingue une fermeture décidée
// par le compositeur (popup_done) d'une fermeture initiée par le client.














// Donne le focus clavier à une fenêtre (mode focus) : les touches forwardées
// par forward_keyboard_key partent vers la surface qui détient le focus
// clavier du seat, pas vers un window_id. Quand une nouvelle fenêtre devient
// active dans la pile, il faut donc lui rendre l'enter clavier.













// --- Drop de fichiers sur le monde 3D --------------------------------------
// Lit text/uri-list depuis la source du drag via un tube. La remontée du
// bouton relâché au grab wlroots est différée à la fin de la lecture : sans
// ce délai, la source (Dolphin, Nautilus…) peut recevoir l'annulation du
// drag avant d'avoir écrit les données demandées et abandonner le transfert.
// Timeout de sécurité si la source ne répond pas (sélection géante, app
// bloquée) : le drag se termine alors normalement, éventuellement sans
// données.

// Fil d'exécution principal : émission vers GDScript puis délivrance du
// relâchement différé au grab wlroots (qui annule le drag sans focus client,
// comme avant cette fonctionnalité).





// --- Utilitaires -----------------------------------------------------------

String WlrCompositor::get_wayland_socket_name() const {
    const char *s = getenv("WAYLAND_DISPLAY");
    return s ? String(s) : String("");
}

void WlrCompositor::set_portal_backend(const String &backend) {
    portal_backend = backend;
    setenv("XDG_CURRENT_DESKTOP", backend.utf8().get_data(), 1);
}

String WlrCompositor::get_portal_backend() const {
    return portal_backend;
}






// Le buffer d'une surface curseur est lu au signal client_commit, PAS à
// events.commit : surface_commit_state appelle surface_apply_damage AVANT
// d'émettre events.commit, et pour un ré-upload de même taille
// wlr_client_buffer_apply_damage → wlr_texture_update_from_buffer réussit
// (texture existante mise à jour) puis unlock + NULLe surface->current.buffer.
// Notre handler de commit verrait donc "no buffer" sur tous les ré-uploads de
// même taille. Au signal client_commit (émis avant surface_commit_state),
// surface_finalize_pending a déjà placé le buffer verrouillé dans
// surface->pending.buffer, que rien n'a encore consommé.



// Validation standard de wl_pointer.set_cursor : seul le client qui a le
// focus pointeur peut poser son curseur (sinon une fenêtre en arrière-plan
// pourrait écraser le curseur de la fenêtre active). wlroots n'impose pas
// cette règle lui-même : il livre l'événement tel quel.




void WlrCompositor::set_polkit_agent(const String &path) {
    polkit_agent_path = path;
    if (!polkit_agent_path.is_empty()) {
        launch_polkit_agent();
    }
}

String WlrCompositor::get_polkit_agent() const {
    return polkit_agent_path;
}

void WlrCompositor::launch_polkit_agent() {
    if (polkit_agent_path.is_empty() || polkit_agent_pid > 0) return;
    pid_t pid = fork();
    if (pid == 0) {
        setsid();
        CharString cmd = polkit_agent_path.utf8();
        execl("/bin/sh", "sh", "-c", cmd.get_data(), (char *)nullptr);
        _exit(127);
    } else if (pid > 0) {
        polkit_agent_pid = pid;
        child_pids.push_back(pid);
        UtilityFunctions::print("waylandgodot: launched polkit agent (pid ", pid, ")");
    } else {
        UtilityFunctions::printerr("waylandgodot: fork() failed for polkit_agent");
    }
}

// Lance `command` via /bin/sh dans le dossier `cwd` (fork + setsid), renvoie
// le pid de l'enfant ou -1 si fork échoue. launch_app() l'utilise avec $HOME ;
// launch_portals() avec le dossier du binaire du jeu pour résoudre ses chemins
// relatifs (portal-wlr dans build/portal) sans imposer ce CWD aux apps.
// Environnement ajouté aux apps (WlrCompositor::app_env), lu par fork_launch dans l'enfant.
static std::vector<std::pair<std::string, std::string>> g_app_env;

void WlrCompositor::set_app_env(const String &name, const String &value) {
    std::string n = name.utf8().get_data();
    std::string v = value.utf8().get_data();
    for (auto &kv : app_env) {
        if (kv.first == n) {
            kv.second = v;
            g_app_env = app_env;
            return;
        }
    }
    app_env.emplace_back(n, v);
    g_app_env = app_env;
}

void WlrCompositor::unset_app_env(const String &name) {
    std::string n = name.utf8().get_data();
    app_env.erase(std::remove_if(app_env.begin(), app_env.end(),
        [&](const std::pair<std::string, std::string> &kv) { return kv.first == n; }), app_env.end());
    g_app_env = app_env;
}

static std::string shell_quote(const std::string &v) {
    std::string out = "'";
    for (char c : v) {
        if (c == '\'') out += "'\\''";
        else out += c;
    }
    return out + "'";
}

static pid_t fork_launch(const String &command, const String &cwd) {
    // Variables ajoutées par des « export » en tête de la commande, préparées AVANT fork : l'enfant d'un processus
    // multi-thread ne doit plus allouer de mémoire (setenv) avant exec.
    std::string full;
    for (const auto &kv : g_app_env) {
        full += "export " + kv.first + "=" + shell_quote(kv.second) + "; ";
    }
    full += command.utf8().get_data();
    pid_t pid = fork();
    if (pid == 0) {
        setsid();
        if (!cwd.is_empty()) chdir(cwd.utf8().get_data());
        execl("/bin/sh", "sh", "-c", full.c_str(), (char *)nullptr);
        _exit(127);
    }
    return pid;
}

void WlrCompositor::launch_app(const String &command) {
    const char *home = getenv("HOME");
    pid_t pid = fork_launch(command, home ? String(home) : String());
    if (pid > 0) {
        child_pids.push_back(pid);
    } else {
        UtilityFunctions::printerr("waylandgodot: fork() failed for launch_app");
    }
}

// Liste tous les descendants directs ou indirects de `root` en parcourant
// /proc (chaîne PPID). Utilisé par shutdown_apps() pour atteindre aussi les
// processus qui ont quitté le groupe de leur parent via setsid()/setpgid()
// (apps lancées par un script de démarrage comme `dms run`) et qui
// échapperaient à un kill(-pid) de groupe. Vrai car le jeu est
// PR_SET_CHILD_SUBREAPER : les orphelins redeviennent ses enfants et la
// chaîne PPID reste fiable.
static void collect_descendants(pid_t root, std::vector<pid_t> &out) {
    std::unordered_map<pid_t, pid_t> ppid;
    DIR *dir = opendir("/proc");
    if (!dir) {
        return;
    }
    dirent *ent;
    while ((ent = readdir(dir)) != nullptr) {
        if (ent->d_name[0] < '0' || ent->d_name[0] > '9') {
            continue;
        }
        pid_t pid = (pid_t)atoi(ent->d_name);
        char path[64];
        snprintf(path, sizeof(path), "/proc/%d/stat", (int)pid);
        FILE *f = fopen(path, "r");
        if (!f) {
            continue;
        }
        char buf[1024];
        size_t n = fread(buf, 1, sizeof(buf) - 1, f);
        fclose(f);
        if (n == 0) {
            continue;
        }
        buf[n] = '\0';
        // Format : "pid (comm) state ppid ..." — comm peut contenir des
        // parenthèses, on cherche donc la DERNIÈRE ')'.
        char *rp = strrchr(buf, ')');
        if (!rp) {
            continue;
        }
        char state;
        pid_t parent = -1;
        if (sscanf(rp + 1, " %c %d", &state, &parent) == 2 && parent > 0) {
            ppid[pid] = parent;
        }
    }
    closedir(dir);

    // Parcours en largeur depuis la racine : un processus est un descendant
    // si son parent est la racine ou est lui-même déjà un descendant.
    std::set<pid_t> descendants;
    bool changed = true;
    while (changed) {
        changed = false;
        for (const auto &kv : ppid) {
            if (descendants.count(kv.first)) {
                continue;
            }
            if (kv.second == root || descendants.count(kv.second)) {
                descendants.insert(kv.first);
                changed = true;
            }
        }
    }
    out.assign(descendants.begin(), descendants.end());
}

// True si `pid` est un processus réellement vivant (un zombie compte comme
// "existant" pour kill(pid, 0) mais disparaît dès qu'il est récolté : il ne
// doit pas retarder la période de grâce).
static bool process_is_alive(pid_t pid) {
    if (pid <= 0 || kill(pid, 0) != 0) {
        return false;
    }
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/stat", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) {
        return true; // /proc indisponible ou PID réapparu : conservateur
    }
    char buf[256];
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    if (n == 0) {
        return true;
    }
    buf[n] = '\0';
    char *rp = strrchr(buf, ')');
    if (!rp || rp[1] == '\0') {
        return true;
    }
    return rp[1] != 'Z';
}

static bool any_alive(const std::vector<pid_t> &pids) {
    for (pid_t pid : pids) {
        if (process_is_alive(pid)) {
            return true;
        }
    }
    return false;
}

static void reap_zombies() {
    int status;
    while (waitpid(-1, &status, WNOHANG) > 0) {
    }
}

// Termine proprement toutes les applications lancées dans le jeu via
// launch_app() : SIGTERM à TOUT l'arbre des descendants du jeu (pas seulement
// aux groupes des enfants directs — des daemons lancés par un script comme
// `dms run` font setsid()/setpgid() et échappent à leur groupe), période de
// grâce de 2 s pour laisser un arrêt propre, puis SIGKILL aux survivants.
// Attend la fin des processus `pids` (max timeout_ms) en continuant de servir
// le protocole Wayland (destructions de surfaces, allers-retours…).
bool WlrCompositor::wait_apps_exit(const std::vector<pid_t> &pids, int timeout_ms) {
    uint32_t start = get_time_msec();
    while ((int)(uint32_t)(get_time_msec() - start) < timeout_ms) {
        reap_zombies();
        if (!any_alive(pids)) {
            return true;
        }
        if (display && event_loop) {
            wl_display_flush_clients(display);
            wl_event_loop_dispatch(event_loop, 50);
        } else {
            usleep(50 * 1000);
        }
    }
    reap_zombies();
    return !any_alive(pids);
}

// Vrai si le processus tient un `.parentlock` ouvert : profil Mozilla en cours d'utilisation.
static bool holds_mozilla_parentlock(pid_t pid) {
    std::string dir = "/proc/" + std::to_string(pid) + "/fd";
    DIR *d = opendir(dir.c_str());
    if (!d) {
        return false;
    }
    bool found = false;
    while (struct dirent *e = readdir(d)) {
        char buf[512];
        ssize_t n = readlink((dir + "/" + e->d_name).c_str(), buf, sizeof(buf) - 1);
        if (n <= 0) {
            continue;
        }
        buf[n] = 0;
        std::string t(buf);
        static const std::string suffix = "/.parentlock";
        if (t.size() >= suffix.size() && t.compare(t.size() - suffix.size(), suffix.size(), suffix) == 0) {
            found = true;
            break;
        }
    }
    closedir(d);
    return found;
}

// Demande à l'instance Mozilla `pid` de quitter par sa commande officielle
// `firefox --quit` (même environnement que l'instance, pour joindre son service
// distant sur le bus D-Bus du jeu). C'est le « Quitter » du menu : toutes les
// fenêtres ouvertes restent dans la session enregistrée.
static bool request_mozilla_quit(pid_t pid) {
    auto read_nul_list = [](const std::string &path) {
        std::vector<std::string> out;
        std::ifstream f(path, std::ios::binary);
        std::string all((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
        size_t start = 0;
        while (start < all.size()) {
            size_t end = all.find('\0', start);
            if (end == std::string::npos) {
                end = all.size();
            }
            out.push_back(all.substr(start, end - start));
            start = end + 1;
        }
        return out;
    };
    std::string base = "/proc/" + std::to_string(pid);
    std::vector<std::string> argv = read_nul_list(base + "/cmdline");
    std::vector<std::string> env = read_nul_list(base + "/environ");
    if (argv.empty() || argv[0].empty()) {
        return false;
    }
    std::vector<std::string> args = {argv[0]};
    for (size_t i = 1; i + 1 < argv.size() + 1 && i < argv.size(); ++i) {
        if (argv[i] == "-P" || argv[i] == "--profile") {
            args.push_back(argv[i]);
            if (i + 1 < argv.size()) {
                args.push_back(argv[++i]);
            }
        }
    }
    args.push_back("--quit");
    pid_t child = fork();
    if (child < 0) {
        return false;
    }
    if (child == 0) {
        clearenv();
        for (auto &e : env) {
            putenv(strdup(e.c_str()));
        }
        std::vector<char *> av;
        for (auto &a : args) {
            av.push_back(const_cast<char *>(a.c_str()));
        }
        av.push_back(nullptr);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, 0);
            dup2(devnull, 1);
            dup2(devnull, 2);
        }
        execv(av[0], av.data());
        _exit(127);
    }
    return true;
}

void WlrCompositor::terminate_window_apps(int timeout_ms) {
    // Depuis le destructeur : ne plus servir le protocole (les callbacks
    // émettraient des signaux vers un objet Godot à demi détruit).
    if (!alive_guard || !alive_guard->load()) {
        return;
    }
    std::vector<pid_t> apps;
    std::vector<int> ids;
    std::map<pid_t, int> windows_per_pid;
    pid_t self_pid = getpid();
    for (auto &pair : windows) {
        WindowState &ws = pair.second;
        pid_t wpid = ws.xwayland ? (pid_t)get_window_pid(pair.first) : ws.pid;
        if (wpid > 0) {
            windows_per_pid[wpid]++;
        }
        ids.push_back(pair.first);
        // X11 : PID réel de l'app (le client Wayland est le satellite, qui
        // doit rester en vie tant que les apps X11 se ferment).
        pid_t pid = ws.xwayland ? (pid_t)get_window_pid(pair.first) : ws.pid;
        if (pid <= 0 || pid == self_pid) {
            continue;
        }
        if (std::find(apps.begin(), apps.end(), pid) == apps.end()) {
            apps.push_back(pid);
        }
    }
    if (apps.empty()) {
        return;
    }
    uint32_t start = get_time_msec();
    // 1. Comme un clic sur la croix de chaque fenêtre (xdg_toplevel.close ;
    //    WM_DELETE_WINDOW pour X11 via le satellite) : l'app quitte par son
    //    chemin normal et enregistre son état (Firefox : sa session, qu'il
    //    propose ensuite de restaurer). SIGTERM, lui, fait quitter Firefox
    //    comme après un crash.
    UtilityFunctions::print("waylandgodot: closing ", (int)apps.size(), " app(s) cleanly...");
    //    Exception : une app Mozilla (Firefox…) à plusieurs fenêtres. Fermées
    //    une à une (ou tuée par SIGTERM), ses fenêtres passent dans les
    //    « fenêtres fermées » de sa session : seule la dernière revenait. On
    //    lui demande donc de quitter d'un coup (`firefox --quit`, comme
    //    « Quitter » du menu), qui garde toutes ses fenêtres ouvertes.
    std::vector<pid_t> moz_pids;
    for (int id : ids) {
        auto it = windows.find(id);
        if (it == windows.end()) {
            continue;
        }
        WindowState &ws = it->second;
        pid_t wpid = ws.xwayland ? (pid_t)get_window_pid(id) : ws.pid;
        if (wpid > 0 && windows_per_pid[wpid] > 1 && holds_mozilla_parentlock(wpid)) {
            if (std::find(moz_pids.begin(), moz_pids.end(), wpid) == moz_pids.end()) {
                moz_pids.push_back(wpid);
            }
            continue;
        }
        close_window(id);
    }
    for (pid_t pid : moz_pids) {
        bool sent = request_mozilla_quit(pid);
        UtilityFunctions::print("waylandgodot: app Mozilla à plusieurs fenêtres (pid ", (int)pid,
            ") : arrêt par --quit ", sent ? "demandé" : "impossible");
        if (!sent) {
            // Repli : fermeture fenêtre par fenêtre comme les autres apps.
            for (int id : ids) {
                auto it = windows.find(id);
                if (it != windows.end() && (it->second.xwayland ? (pid_t)get_window_pid(id) : it->second.pid) == pid) {
                    close_window(id);
                }
            }
        }
    }
    bool done = wait_apps_exit(apps, timeout_ms / 2);
    // 2. Apps restées ouvertes (dialogue « enregistrer ? », app qui ne quitte
    //    pas à la fermeture de sa dernière fenêtre…) : SIGTERM.
    if (!done) {
        for (pid_t pid : apps) {
            if (process_is_alive(pid)) {
                kill(pid, SIGTERM);
            }
        }
        done = wait_apps_exit(apps, timeout_ms / 2);
    }
    UtilityFunctions::print("waylandgodot: apps closed after ", (int)(uint32_t)(get_time_msec() - start), " ms",
        done ? "" : " (some still running, terminating the rest)");
}

// Appelé par le script Godot juste avant get_tree().quit() et par le
// destructeur.
void WlrCompositor::shutdown_apps() {
    if (child_pids.empty() && dbus_daemon_pid <= 0) {
        return;
    }

    // 0. Fermeture PROPRE des applications qui ont une fenêtre : SIGTERM à
    // elles seules (pas à leurs sous-processus, ni au bus D-Bus, ni à
    // xwayland-satellite, dont elles ont besoin pour se fermer), puis on
    // continue de servir le protocole Wayland pendant qu'elles enregistrent
    // leur état (Firefox : sa session et ses onglets). Sans ça, tout l'arbre
    // recevait SIGTERM d'un coup puis SIGKILL après 2 s, et une app qui fait
    // un aller-retour Wayland en quittant restait bloquée : elle était tuée
    // comme après un crash.
    terminate_window_apps(APP_CLOSE_GRACE_MS);

    // 1. SIGTERM à tous les descendants (via la chaîne PPID dans /proc).
    std::vector<pid_t> descendants;
    collect_descendants(getpid(), descendants);
    for (pid_t pid : descendants) {
        kill(pid, SIGTERM);
    }
    // Repli si /proc est indisponible : SIGTERM aux groupes connus.
    if (descendants.empty() && !child_pids.empty()) {
        for (pid_t pid : child_pids) {
            if (pid > 0) {
                kill(-pid, SIGTERM);
            }
        }
    }
    if (dbus_daemon_pid > 0) {
        kill(dbus_daemon_pid, SIGTERM);
        dbus_daemon_pid = -1;
    }

    // 2. Période de grâce : attendre la disparition de tout l'arbre (max 2 s).
    // L'arbre est re-scanné à chaque itération pour rattraper les processus
    // respawnés par un superviseur (script de démarrage, systemd user...).
    for (int i = 0; i < 40; ++i) {
        reap_zombies();
        descendants.clear();
        collect_descendants(getpid(), descendants);
        if (!any_alive(descendants)) {
            break;
        }
        usleep(50 * 1000);
    }

    // 3. SIGKILL aux survivants (arbre re-scanné : inclut les respawns et les
    // orphelins réparés vers le jeu pendant la grâce).
    descendants.clear();
    collect_descendants(getpid(), descendants);
    for (pid_t pid : descendants) {
        if (process_is_alive(pid)) {
            kill(pid, SIGKILL);
        }
    }
    if (descendants.empty() && !child_pids.empty()) {
        for (pid_t pid : child_pids) {
            if (pid > 0 && kill(-pid, 0) == 0) {
                kill(-pid, SIGKILL);
            }
        }
    }

    // 4. Récolter les zombies (les orphelins restants sont réparés à init à
    // la sortie du jeu, qui les récolte).
    reap_zombies();
    child_pids.clear();
}

// Lance xdg-desktop-portal + xdg-desktop-portal-wlr dans la session du jeu.
// Le daemon principal choisit son backend d'après XDG_CURRENT_DESKTOP
// ("dwl" → wlr-portals.conf → backend wlr), et portal-wlr se connecte au
// compositeur via WAYLAND_DISPLAY (cyberrealm-0).
//
// IMPORTANT : tout doit tourner sur un bus D-Bus SESSION privé. La session de
// login (host KDE) partage le bus utilisateur /run/user/$UID/bus : le daemon
// xdg-desktop-portal du host y possède déjà le nom org.freedesktop.portal.Desktop
// et route ScreenCast vers le backend kde (inutilisable sans kwin) — le
// nôtre quitterait aussitôt. On démarre donc d'abord un dbus-daemon privé.
// Écrit la config de xdg-desktop-portal-wlr dans $XDG_RUNTIME_DIR et renvoie
// son chemin. Sans chooser_type=none, le backend lance un chooser interactif
// (slurp, puis wmenu/wofi/rofi/bemenu...) pour choisir la source à partager :
// dans le compositeur du jeu ça échoue aussitôt (slurp exige un pointeur et
// une interaction ; les dmenu ne sont pas installés) → OBS reçoit
// "Failed to select source, denied or cancelled by user". Avec
// chooser_type=none, portal-wlr demande la cible au jeu via le sélecteur
// (fichiers cyberrealm-capture-pending / cyberrealm-capture-choice), et en
// dernier recours sélectionne le premier output (l'output headless 1920x1080
// présenté par present_viewport_frame).
String WlrCompositor::write_portal_config() const {
    const char *rt = getenv("XDG_RUNTIME_DIR");
    if (!rt || !rt[0]) {
        return String();
    }
    std::string path = std::string(rt) + "/cyberrealm-portal-wlr.conf";
    FILE *f = fopen(path.c_str(), "w");
    if (!f) {
        UtilityFunctions::printerr("waylandgodot: unable to write portal-wlr config ",
            path.c_str());
        return String();
    }
    fprintf(f, "[screencast]\nchooser_type=none\n");
    // Écran par défaut (capture sans sélecteur) : l'output du jeu, jamais celui
    // d'un écran secondaire.
    if (headless_output && headless_output->name) {
        fprintf(f, "output_name=%s\n", headless_output->name);
    }
    fclose(f);
    return String(path.c_str());
}

void WlrCompositor::launch_portals() {
    start_private_dbus();
    // Les binaires portal sont dans /usr/lib/ (pas dans $PATH sur Arch) :
    // il faut le chemin absolu pour que sh -c le trouve. Le portal-wlr local
    // est lancé via fork_launch avec pour cwd le dossier du binaire du jeu
    // (Game/build) : son chemin relatif ../../build/portal pointe vers
    // build/portal, où qu'ait été déplacé le projet, sans changer le CWD des
    // apps lancées par launch_app() ($HOME).
    const String bin_dir = OS::get_singleton()->get_executable_path().get_base_dir();
    String portal_config = write_portal_config();
    launch_app("/usr/lib/xdg-desktop-portal");
    // xdg-desktop-portal-wlr local, patché pour la capture fenêtre (le chooser
    // "none" écrit $XDG_RUNTIME_DIR/cyberrealm-capture-pending quand une source
    // OBS est ajoutée ; le jeu ouvre alors le sélecteur et répond via
    // cyberrealm-capture-choice). Compilé depuis compositors/portal-wlr
    // (source xdg-desktop-portal-wlr 0.8.2 + patch).
    // -l INFO (MAJUSCULES, niveaux de logger.c) : sans quoi le niveau par
    // défaut (ERROR) supprime le log "window capture target" utile pour
    // vérifier quelle fenêtre est capturée. Un niveau inconnu fait exit(1).
    String portal_cmd = "../../build/portal/libexec/xdg-desktop-portal-wlr";
    if (!portal_config.is_empty()) {
        portal_cmd += " -c " + portal_config;
    }
    portal_cmd += " -l INFO";
    pid_t pid = fork_launch(portal_cmd, bin_dir);
    if (pid > 0) {
        child_pids.push_back(pid);
    } else {
        UtilityFunctions::printerr("waylandgodot: fork() failed for launch_portals");
    }
    launch_secrets_daemon();
}

// Lance le secret service (org.freedesktop.secrets) dans le bus privé du jeu.
// Un gnome-keyring-daemon isolé est indispensable : activé via D-Bus, le
// daemon hôte de la session Plasma est détecté par --start via le socket de
// contrôle partagé ($XDG_RUNTIME_DIR/keyring/control → discover_other_daemon:
// 1) et sort sans prendre le nom → les apps attendent l'activation (timeout
// service_start_timeout 120s). Un --control-directory dédié (cyberrealm-keyring)
// évite cette détection. Sans --start, le daemon s'installe directement dans
// le bus privé (DBUS_SESSION_BUS_ADDRESS hérité). Il est enfant du jeu :
// terminé avec lui (child_pids). Désactivable via WAYLANDGODOT_SECRETS=0.
void WlrCompositor::launch_secrets_daemon() {
    const char *skip = getenv("WAYLANDGODOT_SECRETS");
    if (skip && strcmp(skip, "0") == 0) {
        return;
    }
    const char *daemon = "/usr/bin/gnome-keyring-daemon";
    if (access(daemon, X_OK) != 0) {
        UtilityFunctions::print("waylandgodot: gnome-keyring-daemon missing, org.freedesktop.secrets not served");
        return;
    }
    const char *rt = getenv("XDG_RUNTIME_DIR");
    if (!rt || rt[0] == '\0') {
        return;
    }
    std::string dir = std::string(rt) + "/cyberrealm-keyring";
    mkdir(dir.c_str(), 0700);
    chmod(dir.c_str(), 0700);
    // Données isolées : sans ça, le daemon lit ~/.local/share/keyrings (trousseau
    // "login" de l'hôte, chiffré) et demande son mot de passe.
    std::string data = dir + "/data";
    mkdir(data.c_str(), 0700);
    std::string kr = data + "/keyrings";
    mkdir(kr.c_str(), 0700);
    std::string lk = kr + "/login.keyring";
    if (access(lk.c_str(), F_OK) != 0) {
        FILE *f = fopen(lk.c_str(), "w");
        if (f) {
            fputs("[keyring]\ndisplay-name=Login\nctime=0\nmtime=0\n"
                "lock-on-idle=false\nlock-after=false\n", f);
            fclose(f);
            chmod(lk.c_str(), 0600);
        }
        std::string def = kr + "/default";
        f = fopen(def.c_str(), "w");
        if (f) { fputs("login", f); fclose(f); }
    }
    // --unlock + stdin vide : crée/déverrouille un trousseau "login" sans mot de passe.
    std::string cmd = "XDG_DATA_HOME='" + data + "' exec " + daemon +
        " --foreground --components=secrets --control-directory='" + dir +
        "' --unlock < /dev/null";
    pid_t pid = fork_launch(String(cmd.c_str()), String());
    if (pid > 0) {
        child_pids.push_back(pid);
        UtilityFunctions::print("waylandgodot: launched gnome-keyring-daemon (org.freedesktop.secrets, pid ", pid, ")");
    } else {
        UtilityFunctions::printerr("waylandgodot: fork() failed for gnome-keyring-daemon");
    }
}

// Démarre un dbus-daemon de session privé (socket neuf dans /tmp) et bascule
// DBUS_SESSION_BUS_ADDRESS dessus. L'adresse est lue sur le pipe créé avant
// fork ; le daemon tourne en avant-plan (--nofork) comme enfant du jeu, il
// sera terminé dans le destructeur.
void WlrCompositor::start_private_dbus() {
    if (dbus_daemon_pid > 0) return;

    int pipefd[2];
    if (pipe(pipefd) != 0) {
        UtilityFunctions::printerr("waylandgodot: pipe() failed for private D-Bus bus");
        return;
    }

    pid_t pid = fork();
    if (pid == 0) {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);
        execl("/usr/bin/dbus-daemon", "dbus-daemon", "--session",
            "--nofork", "--nopidfile", "--print-address=1", (char *)nullptr);
        _exit(127);
    } else if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        UtilityFunctions::printerr("waylandgodot: fork() failed for private D-Bus bus");
        return;
    }

    close(pipefd[1]);
    char buf[2048] = {0};
    ssize_t n = read(pipefd[0], buf, sizeof(buf) - 1);
    close(pipefd[0]);

    if (n > 0) {
        char *nl = strchr(buf, '\n');
        if (nl) *nl = '\0';
        if (buf[0] != '\0') {
            setenv("DBUS_SESSION_BUS_ADDRESS", buf, 1);
            dbus_daemon_pid = pid;

            // Écrire l'adresse du bus dans un fichier pour que
            // cyberrealm-launch (compositors/cyberrealm-launch) la
            // propage aux apps lancées depuis Plasma.
            // Sans ça, les apps héritent du bus D-Bus système (KDE) et
            // ne trouvent pas les portails CyberRealm → OBS ne voit pas
            // les sources screencast.
            const char *rt = getenv("XDG_RUNTIME_DIR");
            if (rt) {
                std::string path = std::string(rt) + "/cyberrealm-session-bus";
                FILE *f = fopen(path.c_str(), "w");
                if (f) {
                    fprintf(f, "%s\n", buf);
                    fclose(f);
                }
            }

            return;
        }
    }
    // Échec de lecture (le daemon n'a pas imprimé d'adresse) : on le tue.
    kill(pid, SIGTERM);
    waitpid(pid, nullptr, WNOHANG);
}



void WlrCompositor::set_x11_display(const String &display_name) {
    setenv("DISPLAY", display_name.utf8().get_data(), 1);
    // Résolveur du vrai PID des fenêtres X11 (audio LAN) : le serveur X du
    // satellite est démarré, on lance la résolution asynchrone.
    x11_resolver.set_display(display_name.utf8().get_data());
    x11_resolver.start();
}




// ---------------------------------------------------------------------
// Partage audio (stream LAN) : capture PipeWire + OPUS.
// ---------------------------------------------------------------------

bool WlrCompositor::start_audio_share() {
    return audio_share.start();
}

void WlrCompositor::stop_audio_share() {
    audio_share.stop();
}

Dictionary WlrCompositor::poll_audio_packet() {
    Dictionary result;
    PackedByteArray packet;
    if (!audio_share.poll_opus_packet(packet)) {
        return result;
    }
    result["data"] = packet;
    return result;
}

PackedByteArray WlrCompositor::audio_decode(const PackedByteArray &packet, int sender_id) {
    return audio_share.decode_opus_packet(packet, sender_id);
}

// ---------------------------------------------------------------------
// Partage vidéo (stream LAN) : encodeur inter-frame (VideoShare).
// ---------------------------------------------------------------------

bool WlrCompositor::video_share_start(const String &codec, int bitrate, int fps) {
    return video_share.start(codec, bitrate, fps);
}

void WlrCompositor::video_share_stop() {
    video_share.stop();
}

bool WlrCompositor::video_share_active() {
    return video_share.is_active();
}

bool WlrCompositor::video_share_hardware() {
    return video_share.is_hardware();
}

String WlrCompositor::video_share_codec() {
    return video_share.active_codec();
}

void WlrCompositor::set_video_share_windows(const PackedInt32Array &wids) {
    std::vector<int> ids;
    for (int i = 0; i < wids.size(); i++) {
        ids.push_back(wids[i]);
    }
    video_share.set_encode_windows(ids);
}

Array WlrCompositor::video_share_poll() {
    return video_share.poll_packets();
}

void WlrCompositor::video_share_request_keyframe(int window_id) {
    video_share.request_keyframe(window_id);
}

int WlrCompositor::video_share_pending() {
    return video_share.pending_count();
}

void WlrCompositor::video_decoder_configure(const String &key, const String &codec, int width, int height) {
    std::string k = key.utf8().get_data();
    video_share.decoder_configure(k, codec, width, height);
}

Ref<Image> WlrCompositor::video_decoder_feed(const String &key, const PackedByteArray &packet, bool keyframe) {
    std::string k = key.utf8().get_data();
    return video_share.decoder_feed(k, packet, keyframe);
}

void WlrCompositor::video_decoder_submit(const String &key, const PackedByteArray &packet, bool keyframe, int64_t seq) {
    std::string k = key.utf8().get_data();
    video_share.decoder_submit(k, packet, keyframe, seq);
}

Array WlrCompositor::video_decoder_poll() {
    return video_share.decoder_poll();
}

void WlrCompositor::video_decoder_reset(const String &key) {
    std::string k = key.utf8().get_data();
    video_share.decoder_reset(k);
}

void WlrCompositor::video_decoder_clear_all() {
    video_share.decoder_clear_all();
}



void WlrCompositor::set_output_size(int width, int height) {
    if (width < 1 || height < 1) return;
    if (width == output_width && height == output_height) return;
    output_width = width;
    output_height = height;
    arrange_layer_surfaces();

    // Le lockscreen doit toujours couvrir toute la surface de l'output :
    // on le reconfigure à la nouvelle taille (le client recommittera).
    if (session_lock.lock) {
        for (auto &pair : session_lock.surfaces) {
            wlr_session_lock_surface_v1_configure(pair.second.lock_surface,
                width, height);
        }
    }
}

// =====================================================================
// present_viewport_frame — présente la vue 3D du jeu sur l'output headless
// =====================================================================
// C'est le buffer affiché par l'output virtuel : wlr-screencopy et la source
// ext_image_capture "output" (capture écran de portal-wlr/OBS) le copient à
// chaque commit. Le script Godot appelle cette méthode chaque frame avec
// l'image du viewport racine (ce que le joueur voit réellement).
// =====================================================================

// --- Buffer shm minimaliste pour l'output headless --------------------
// wlroots n'expose pas wlr_shm_allocator_create (header privé), et les
// buffers GBM (wlr_allocator_create_buffer) ne supportent PAS
// begin_data_ptr_access (impl = get_dmabuf uniquement) : present_viewport_
// frame ne pouvait donc pas écrire ses pixels et l'output n'était JAMAIS
// committé → grim/OBS attendaient indéfiniment. On fournit donc notre
// propre buffer shm (memfd + mmap) conforme à wlr_buffer_impl.
// ---------------------------------------------------------------------
struct PresentShmBuffer {
    struct wlr_buffer base;
    int fd;
    size_t size;
    uint32_t format;
    size_t stride;
    void *data;
};

static void present_shm_buffer_destroy(struct wlr_buffer *wlr_buffer) {
    struct PresentShmBuffer *buffer = wl_container_of(wlr_buffer, buffer, base);
    wlr_buffer_finish(wlr_buffer);
    munmap(buffer->data, buffer->size);
    close(buffer->fd);
    free(buffer);
}

static bool present_shm_buffer_get_shm(struct wlr_buffer *wlr_buffer,
        struct wlr_shm_attributes *attribs) {
    struct PresentShmBuffer *buffer = wl_container_of(wlr_buffer, buffer, base);
    *attribs = {};
    attribs->fd = buffer->fd;
    attribs->format = buffer->format;
    attribs->width = buffer->base.width;
    attribs->height = buffer->base.height;
    attribs->stride = (int)buffer->stride;
    attribs->offset = 0;
    return true;
}

static bool present_shm_buffer_begin_data_ptr_access(struct wlr_buffer *wlr_buffer,
        uint32_t flags, void **data, uint32_t *format, size_t *stride) {
    struct PresentShmBuffer *buffer = wl_container_of(wlr_buffer, buffer, base);
    *data = buffer->data;
    *format = buffer->format;
    *stride = buffer->stride;
    return true;
}

static void present_shm_buffer_end_data_ptr_access(struct wlr_buffer *wlr_buffer) {}

static const struct wlr_buffer_impl present_shm_buffer_impl = {
    .destroy = present_shm_buffer_destroy,
    .get_shm = present_shm_buffer_get_shm,
    .begin_data_ptr_access = present_shm_buffer_begin_data_ptr_access,
    .end_data_ptr_access = present_shm_buffer_end_data_ptr_access,
};

static int present_shm_alloc_fd(size_t size) {
    static int counter = 0;
    char name[64];
    snprintf(name, sizeof(name), "/cyberrealm-present-%d-%d",
        (int)getpid(), counter++);
    int fd = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (fd < 0) return -1;
    shm_unlink(name);
    if (ftruncate(fd, (off_t)size) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static struct wlr_buffer *present_shm_buffer_create(int width, int height, uint32_t format) {
    size_t stride = ((size_t)width * 4 + 31) & ~(size_t)31;
    size_t size = stride * (size_t)height;
    int fd = present_shm_alloc_fd(size);
    if (fd < 0) return nullptr;
    void *data = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED) {
        close(fd);
        return nullptr;
    }
    struct PresentShmBuffer *buffer =
        (struct PresentShmBuffer *)calloc(1, sizeof(*buffer));
    if (!buffer) {
        munmap(data, size);
        close(fd);
        return nullptr;
    }
    wlr_buffer_init(&buffer->base, &present_shm_buffer_impl, width, height);
    buffer->fd = fd;
    buffer->size = size;
    buffer->format = format;
    buffer->stride = stride;
    buffer->data = data;
    return &buffer->base;
}

bool WlrCompositor::has_active_capture() const {
    // attach_render_locks > 0 ⟺ au moins un consommateur capture l'output :
    // la session ext_image_copy_capture (portal-wlr) pose le verrou via
    // wlr_output_lock_attach_render pour toute sa durée, et screencopy /
    // export_dmabuf tant qu'une frame est en vol. Contrairement à
    // needs_frame, ce signal ne dépend pas d'un damage déjà présent, donc
    // pas de dépendance circulaire avec notre propre présent.
    return headless_output && headless_output->attach_render_locks > 0;
}

wlr_buffer *WlrCompositor::create_shm_buffer(int width, int height, uint32_t format) {
    return present_shm_buffer_create(width, height, format);
}

bool WlrCompositor::ensure_cursor_image_buffer() {
    struct wlr_xcursor *xcursor = cursor_manager
        ? wlr_xcursor_manager_get_xcursor(cursor_manager, "default", 1.0f)
        : nullptr;
    if (!xcursor || xcursor->image_count <= 0) {
        return false;
    }
    int frame = wlr_xcursor_frame(xcursor, 0);
    if (frame < 0 || frame >= (int)xcursor->image_count) {
        return false;
    }
    struct wlr_xcursor_image *img = xcursor->images[frame];
    if (!img || !img->buffer || img->width <= 0 || img->height <= 0) {
        return false;
    }

    cursor_image_hotspot_x = (int)img->hotspot_x;
    cursor_image_hotspot_y = (int)img->hotspot_y;

    // Recréer le buffer uniquement si la taille change (l'image xcursor ne
    // change pas à chaud) : les textures dérivées (output cursor, copies)
    // restent valides tant que le contenu ne bouge pas.
    if (!cursor_image_buffer ||
            cursor_image_width != (int)img->width ||
            cursor_image_height != (int)img->height) {
        if (cursor_image_buffer) {
            wlr_buffer_drop(cursor_image_buffer);
            cursor_image_buffer = nullptr;
        }
        cursor_image_buffer = present_shm_buffer_create(
            (int)img->width, (int)img->height, DRM_FORMAT_ARGB8888);
        if (!cursor_image_buffer) {
            cursor_image_width = 0;
            cursor_image_height = 0;
            return false;
        }
        cursor_image_width = (int)img->width;
        cursor_image_height = (int)img->height;

        // Recopie de l'image xcursor (ARGB8888 mémoire BGRA, pas de padding
        // de ligne) vers le buffer shm (stride aligné à 32).
        void *data = nullptr;
        uint32_t format = 0;
        size_t stride = 0;
        if (!wlr_buffer_begin_data_ptr_access(cursor_image_buffer,
                WLR_BUFFER_DATA_PTR_ACCESS_WRITE, &data, &format, &stride)) {
            return false;
        }
        const uint8_t *src = img->buffer;
        uint8_t *dst = static_cast<uint8_t *>(data);
        for (uint32_t y = 0; y < img->height; y++) {
            memcpy(dst + (size_t)y * stride, src + (size_t)y * img->width * 4,
                (size_t)img->width * 4);
        }
        wlr_buffer_end_data_ptr_access(cursor_image_buffer);
    }
    return true;
}

void WlrCompositor::set_capture_masks(const Array &polygons) {
    capture_masks.clear();
    for (int64_t i = 0; i < polygons.size(); i++) {
        PackedVector2Array poly = polygons[i];
        if (poly.size() < 3) continue;
        std::vector<Vector2> pts((size_t)poly.size());
        for (int64_t j = 0; j < poly.size(); j++) {
            pts[(size_t)j] = poly[j];
        }
        capture_masks.push_back(std::move(pts));
    }
}

void WlrCompositor::set_window_capture_private(int window_id, bool on) {
    WindowState *ws = find_window(window_id);
    if (ws) {
        ws->capture_private = on;
    }
}

// Remplissage noir opaque des polygones (règle pair-impair, ligne par ligne,
// échantillonnée au centre des pixels) : polygones quelconques, ceux de
// Geometry2D.offset_polygon compris.
void WlrCompositor::fill_capture_masks(uint8_t *data, size_t stride, int width, int height) {
    std::vector<float> xs;
    for (const std::vector<Vector2> &poly : capture_masks) {
        float ymin = poly[0].y, ymax = poly[0].y;
        for (const Vector2 &p : poly) {
            ymin = std::min(ymin, (float)p.y);
            ymax = std::max(ymax, (float)p.y);
        }
        int y0 = std::max(0, (int)std::floor(ymin));
        int y1 = std::min(height - 1, (int)std::ceil(ymax));
        const size_t n = poly.size();
        for (int y = y0; y <= y1; y++) {
            const float sy = (float)y + 0.5f;
            xs.clear();
            for (size_t i = 0; i < n; i++) {
                const Vector2 &a = poly[i];
                const Vector2 &b = poly[(i + 1) % n];
                if ((a.y <= sy && b.y > sy) || (b.y <= sy && a.y > sy)) {
                    xs.push_back(a.x + (sy - a.y) / (b.y - a.y) * (b.x - a.x));
                }
            }
            std::sort(xs.begin(), xs.end());
            uint8_t *row = data + (size_t)y * stride;
            for (size_t k = 0; k + 1 < xs.size(); k += 2) {
                int x0 = std::max(0, (int)std::ceil(xs[k] - 0.5f));
                int x1 = std::min(width - 1, (int)std::floor(xs[k + 1] - 0.5f));
                for (int x = x0; x <= x1; x++) {
                    uint8_t *p = row + (size_t)x * 4;
                    p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 0xFF;
                }
            }
        }
    }
}

void WlrCompositor::present_viewport_frame(const PackedByteArray &rgba, int width, int height) {
    if (!renderer || !allocator || !headless_output) return;
    if (width <= 0 || height <= 0) return;
    if (rgba.size() < (int64_t)width * height * 4) {
        wlr_log(WLR_ERROR, "waylandgodot: present: rgba.size=%lld < %dx%d*4 "
            "(non-RGBA8 image ?)",
            (long long)rgba.size(), width, height);
        return;
    }

    // (Re)crée le buffer présenté si le format/taille change. Buffer shm
    // (memfd) : seul ce type supporte begin_data_ptr_access pour écrire les
    // pixels en CPU. Le commit d'un buffer shm est copié via le renderer
    // (wlr_texture_from_buffer) par wlr-screencopy et la source output —
    // même chemin que les surfaces fenêtres shm déjà affichées.
    if (!present_buffer || present_width != width || present_height != height) {
        if (present_buffer) {
            wlr_buffer_drop(present_buffer);
            present_buffer = nullptr;
        }
        const wlr_drm_format_set *formats =
            wlr_renderer_get_texture_formats(renderer, WLR_BUFFER_CAP_DATA_PTR);
        const wlr_drm_format *fmt = formats
            ? wlr_drm_format_set_get(formats, DRM_FORMAT_ARGB8888)
            : nullptr;
        if (!fmt) {
            UtilityFunctions::printerr("waylandgodot: present: ARGB8888 not supported in DATA_PTR");
            return;
        }
        present_buffer = present_shm_buffer_create(width, height, fmt->format);
        if (!present_buffer) {
            UtilityFunctions::printerr("waylandgodot: present: buffer allocation failed");
            wlr_log(WLR_ERROR, "waylandgodot: present: buffer allocation failed");
            return;
        }
        wlr_log(WLR_DEBUG, "waylandgodot: present: shm buffer %dx%d created",
            width, height);
        present_width = width;
        present_height = height;
    }

    // Upload RGBA8 (Godot) → ARGB8888 en mémoire (BGRA little-endian).
    void *data = nullptr;
    uint32_t format = 0;
    size_t stride = 0;
    if (!wlr_buffer_begin_data_ptr_access(present_buffer,
            WLR_BUFFER_DATA_PTR_ACCESS_WRITE, &data, &format, &stride)) {
        wlr_log(WLR_ERROR, "waylandgodot: present: begin_data_ptr_access failed "
            "(non-shm buffer ?)");
        return;
    }
    const uint8_t *src = rgba.ptr();
    uint8_t *dst = static_cast<uint8_t *>(data);
    for (int y = 0; y < height; y++) {
        const uint8_t *srow = src + (size_t)y * width * 4;
        uint8_t *drow = dst + (size_t)y * stride;
        for (int x = 0; x < width; x++) {
            drow[x * 4 + 0] = srow[x * 4 + 2]; // B <- R
            drow[x * 4 + 1] = srow[x * 4 + 1]; // G
            drow[x * 4 + 2] = srow[x * 4 + 0]; // R <- B
            drow[x * 4 + 3] = 0xFF;            // A
        }
    }
    fill_capture_masks(dst, stride, width, height);
    wlr_buffer_end_data_ptr_access(present_buffer);

    // Dessiner le curseur xcursor dans le buffer présenté pour qu'il
    // apparaisse dans la capture screencopy (OBS). Le cursor_manager a
    // chargé le thème xcursor ; on récupère l'image "default" et on la
    // composit dans le buffer ARGB8888 à la position (cursor_x, cursor_y).
    // Masqué en mode caméra (Input.mouse_mode = MOUSE_MODE_CAPTURED) via
    // set_cursor_visible(false) : le curseur ne doit pas apparaître dans la
    // capture OBS pendant le focus caméra.
    //
    // Le curseur n'est composité que si au moins une session de capture
    // active l'a demandé (options PAINT_CURSORS). wlroots pose ce verrou
    // sur l'output via wlr_output_lock_software_cursors (source output
    // ext_image_capture, et wlr-screencopy avec overlay_cursor) ; sans ce
    // garde, le curseur reste baken dans le buffer même quand OBS décoche
    // "capturer le curseur" — la session recréée sans PAINT_CURSORS copie
    // pourtant ce buffer tel quel (wlr_ext_image_copy_capture_frame_v1_
    // copy_buffer copie le buffer committé, curseur compris).
    if (cursor_manager && cursor && cursor_visible && output_cursor_enabled &&
            headless_output && headless_output->software_cursor_locks > 0) {
        struct wlr_xcursor *xcursor = wlr_xcursor_manager_get_xcursor(
            cursor_manager, "default", 1.0f);
        if (xcursor && xcursor->image_count > 0) {
            int frame = wlr_xcursor_frame(xcursor, 0);
            if (frame >= 0 && frame < (int)xcursor->image_count) {
                struct wlr_xcursor_image *img = xcursor->images[frame];
                if (img && img->buffer) {
                    // Re-mapper le buffer pour dessiner le cursor
                    void *buf_data = nullptr;
                    uint32_t buf_format = 0;
                    size_t buf_stride = 0;
                    if (wlr_buffer_begin_data_ptr_access(present_buffer,
                            WLR_BUFFER_DATA_PTR_ACCESS_WRITE,
                            &buf_data, &buf_format, &buf_stride)) {
                        int cx = (int)cursor_x - (int)img->hotspot_x;
                        int cy = (int)cursor_y - (int)img->hotspot_y;
                        // Dessiner le cursor image (ARGB8888) avec alpha blend
                        uint8_t *dst_base = static_cast<uint8_t *>(buf_data);
                        const uint8_t *src_img = img->buffer;
                        for (uint32_t iy = 0; iy < img->height; iy++) {
                            int dy = cy + (int)iy;
                            if (dy < 0 || dy >= height) continue;
                            uint8_t *drow = dst_base + (size_t)dy * buf_stride;
                            const uint8_t *srow = src_img + (size_t)iy * img->width * 4;
                            for (uint32_t ix = 0; ix < img->width; ix++) {
                                int dx = cx + (int)ix;
                                if (dx < 0 || dx >= width) continue;
                                // src = ARGB8888 (little-endian: B,G,R,A)
                                uint8_t sa = srow[ix * 4 + 3];
                                if (sa == 0) continue;
                                uint8_t sr = srow[ix * 4 + 2];
                                uint8_t sg = srow[ix * 4 + 1];
                                uint8_t sb = srow[ix * 4 + 0];
                                uint8_t *dp = drow + dx * 4;
                                if (sa == 255) {
                                    dp[0] = sb;
                                    dp[1] = sg;
                                    dp[2] = sr;
                                    dp[3] = 0xFF;
                                } else {
                                    // Alpha blend
                                    float a = sa / 255.0f;
                                    dp[0] = (uint8_t)(sb * a + dp[0] * (1.0f - a));
                                    dp[1] = (uint8_t)(sg * a + dp[1] * (1.0f - a));
                                    dp[2] = (uint8_t)(sr * a + dp[2] * (1.0f - a));
                                    dp[3] = 0xFF;
                                }
                            }
                        }
                        wlr_buffer_end_data_ptr_access(present_buffer);
                    }
                }
            }
        }
    }

    // Curseur de l'output headless pour le mode METADATA de la capture écran.
    // wlroots alimente la source de curseur ext_image_capture depuis
    // output->cursor_front_buffer, produit par le chemin "matériel"
    // (output_cursor_attempt_hardware) qui n'opère QUE si aucun verrou
    // logiciel n'est posé (software_cursor_locks == 0, i.e. aucune session
    // EMBEDDED active — dans ce cas c'est le bake ci-dessus qui fournit le
    // curseur à la capture). L'output cursor est piloté AVANT le commit ci-
    // dessous pour que l'événement de commit synchronise la position/image.
    // Masqué quand le jeu est en mode caméra (cursor_visible = false).
    if (headless_output) {
        if (!output_cursor) {
            output_cursor = wlr_output_cursor_create(headless_output);
        }
        if (output_cursor) {
            bool want_visible = cursor_visible && output_cursor_enabled &&
                ensure_cursor_image_buffer();
            if (want_visible) {
                if (!output_cursor_buffer_set) {
                    wlr_output_cursor_set_buffer(output_cursor, cursor_image_buffer,
                        cursor_image_hotspot_x, cursor_image_hotspot_y);
                    output_cursor_buffer_set = true;
                }
                wlr_output_cursor_move(output_cursor, cursor_x, cursor_y);
            } else if (output_cursor_buffer_set) {
                wlr_output_cursor_set_buffer(output_cursor, nullptr, 0, 0);
                output_cursor_buffer_set = false;
            }
        }
    }

    wlr_output_state state;
    wlr_output_state_init(&state);
    wlr_output_state_set_enabled(&state, true);
    if (!headless_output->current_mode ||
            (int)headless_output->current_mode->width != width ||
            (int)headless_output->current_mode->height != height) {
        wlr_output_state_set_custom_mode(&state, width, height, 0);
    }
    wlr_output_state_set_buffer(&state, present_buffer);
    pixman_region32_t damage;
    pixman_region32_init_rect(&damage, 0, 0, width, height);
    wlr_output_state_set_damage(&state, &damage);
    pixman_region32_fini(&damage);
    if (!wlr_output_commit_state(headless_output, &state)) {
        UtilityFunctions::printerr("waylandgodot: present: output commit failed");
        wlr_log(WLR_ERROR, "waylandgodot: present: output commit failed");
    } else {
        wlr_log(WLR_DEBUG, "waylandgodot: present: commit %dx%d OK",
            width, height);
    }
    wlr_output_state_finish(&state);
}






// =====================================================================
// Écrans secondaires capturables (KMS multi-écran)
// =====================================================================

bool WlrCompositor::screen_output_global_filter(const wl_client *client, const wl_global *global, void *data) {
    WlrCompositor *self = static_cast<WlrCompositor *>(data);
    // Reconnu par les données du global (le wlr_output), pas par output->global :
    // wl_global_create annonce le global aux clients déjà connectés AVANT que
    // wlroots ait rangé son pointeur dans output->global (encore NULL ici), et
    // un global annoncé puis refusé au bind est une erreur fatale pour le client.
    if (wl_global_get_interface(global) != &wl_output_interface) {
        return true;
    }
    const void *global_data = wl_global_get_user_data(global);
    bool is_screen = false;
    for (const ScreenOutput &so : self->screen_outputs) {
        if (so.output && (so.output->global == global || so.output == global_data)) {
            is_screen = true;
            break;
        }
    }
    if (!is_screen) {
        return true;
    }
    // Lancé via sh -c : on reconnaît le portail à son exécutable, pas à un pid.
    pid_t pid = 0;
    wl_client_get_credentials(const_cast<wl_client *>(client), &pid, nullptr, nullptr);
    if (pid <= 0) {
        return false;
    }
    char link[64];
    char exe[4096];
    snprintf(link, sizeof(link), "/proc/%d/exe", (int)pid);
    ssize_t n = readlink(link, exe, sizeof(exe) - 1);
    if (n <= 0) {
        return false;
    }
    exe[n] = '\0';
    const char *base = strrchr(exe, '/');
    return strcmp(base ? base + 1 : exe, "xdg-desktop-portal-wlr") == 0;
}

int WlrCompositor::add_screen_output(const String &name, int width, int height) {
    if (!backend || !display || !renderer || !allocator) return -1;
    if (screen_outputs.empty()) {
        wl_display_set_global_filter(display, screen_output_global_filter, this);
    }
    wlr_output *out = wlr_headless_add_output(backend, width, height);
    if (!out) {
        UtilityFunctions::printerr("waylandgodot: screen output: wlr_headless_add_output failed");
        return -1;
    }
    std::string wl_name = std::string("SCREEN-") + name.utf8().get_data();
    // Enregistré AVANT toute création de global (wlr_output_layout_add en crée
    // un) : sinon le filtre ne le reconnaît pas encore, l'annonce à tous les
    // clients déjà connectés, puis refuse leur bind -> erreur de protocole
    // fatale (« global wl_output is unavailable ») pour chacun d'eux. Le cas
    // se produit quand un écran est branché en cours de partie.
    const int slot = (int)screen_outputs.size();
    ScreenOutput so;
    so.name = wl_name;
    so.output = out;
    screen_outputs.push_back(so);
    wlr_output_set_name(out, wl_name.c_str());
    wlr_output_set_description(out, (std::string("CyberRealm ") + name.utf8().get_data()).c_str());
    if (!wlr_output_init_render(out, allocator, renderer)) {
        UtilityFunctions::printerr("waylandgodot: screen output: wlr_output_init_render failed");
    }
    wlr_output_state state;
    wlr_output_state_init(&state);
    wlr_output_state_set_enabled(&state, true);
    wlr_output_state_set_custom_mode(&state, width, height, 0);
    wlr_output_commit_state(out, &state);
    wlr_output_state_finish(&state);
    // Placé loin à droite : aucun client ne le voit, mais xdg_output (nom,
    // taille logique pour le portail) exige qu'il soit dans le layout.
    if (output_layout) {
        wlr_output_layout_add(output_layout, out, 100000 + slot * 10000, 0);
    }
    wlr_output_create_global(out, display);
    UtilityFunctions::print("waylandgodot: screen output ", wl_name.c_str(), " ", width, "x", height);
    return slot;
}

String WlrCompositor::get_screen_output_name(int index) const {
    if (index < 0 || index >= (int)screen_outputs.size()) return String();
    return String(screen_outputs[index].name.c_str());
}

bool WlrCompositor::screen_output_has_active_capture(int index) const {
    if (index < 0 || index >= (int)screen_outputs.size()) return false;
    const wlr_output *out = screen_outputs[index].output;
    return out && out->attach_render_locks > 0;
}

void WlrCompositor::present_screen_frame(int index, const PackedByteArray &rgba, int width, int height) {
    if (index < 0 || index >= (int)screen_outputs.size()) return;
    ScreenOutput &so = screen_outputs[index];
    commit_rgba_frame(so.output, so.buffer, so.width, so.height, rgba, width, height);
}

bool WlrCompositor::commit_rgba_frame(wlr_output *output, wlr_buffer *&buffer, int &buf_w, int &buf_h,
        const PackedByteArray &rgba, int width, int height) {
    if (!renderer || !allocator || !output) return false;
    if (width <= 0 || height <= 0 || rgba.size() < (int64_t)width * height * 4) return false;
    if (!buffer || buf_w != width || buf_h != height) {
        if (buffer) {
            wlr_buffer_drop(buffer);
            buffer = nullptr;
        }
        const wlr_drm_format_set *formats =
            wlr_renderer_get_texture_formats(renderer, WLR_BUFFER_CAP_DATA_PTR);
        const wlr_drm_format *fmt = formats
            ? wlr_drm_format_set_get(formats, DRM_FORMAT_ARGB8888)
            : nullptr;
        if (!fmt) return false;
        buffer = present_shm_buffer_create(width, height, fmt->format);
        if (!buffer) return false;
        buf_w = width;
        buf_h = height;
    }
    void *data = nullptr;
    uint32_t format = 0;
    size_t stride = 0;
    if (!wlr_buffer_begin_data_ptr_access(buffer, WLR_BUFFER_DATA_PTR_ACCESS_WRITE, &data, &format, &stride)) {
        return false;
    }
    const uint8_t *src = rgba.ptr();
    uint8_t *dst = static_cast<uint8_t *>(data);
    for (int y = 0; y < height; y++) {
        const uint8_t *srow = src + (size_t)y * width * 4;
        uint8_t *drow = dst + (size_t)y * stride;
        for (int x = 0; x < width; x++) {
            drow[x * 4 + 0] = srow[x * 4 + 2];
            drow[x * 4 + 1] = srow[x * 4 + 1];
            drow[x * 4 + 2] = srow[x * 4 + 0];
            drow[x * 4 + 3] = 0xFF;
        }
    }
    fill_capture_masks(dst, stride, width, height);
    wlr_buffer_end_data_ptr_access(buffer);

    wlr_output_state state;
    wlr_output_state_init(&state);
    wlr_output_state_set_enabled(&state, true);
    if (!output->current_mode || (int)output->current_mode->width != width ||
            (int)output->current_mode->height != height) {
        wlr_output_state_set_custom_mode(&state, width, height, 0);
    }
    wlr_output_state_set_buffer(&state, buffer);
    pixman_region32_t damage;
    pixman_region32_init_rect(&damage, 0, 0, width, height);
    wlr_output_state_set_damage(&state, &damage);
    pixman_region32_fini(&damage);
    bool ok = wlr_output_commit_state(output, &state);
    wlr_output_state_finish(&state);
    return ok;
}

// =====================================================================
// Fonction helper pour appliquer l'opacité uniquement dans la zone de contenu.
// =====================================================================
void WlrCompositor::apply_content_opacity(uint8_t *dst, int w, int h, const wlr_box &geo) {
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            bool in_content = (x >= geo.x && x < geo.x + geo.width &&
                              y >= geo.y && y < geo.y + geo.height);
            if (in_content) {
                dst[(y * w + x) * 4 + 3] = 255; // Force opaque dans la zone de contenu
            } else {
                dst[(y * w + x) * 4 + 3] = 0; // Transparent en dehors
            }
        }
    }
}



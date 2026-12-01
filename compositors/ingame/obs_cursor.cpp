// ext_screencopy_v1 (ancien brouillon) : curseur pour la « Capture de jeu »
// d'OBS (obs-vkcapture).
//
// Le layer Vulkan d'obs-vkcapture copie la swapchain du jeu capturé, où le
// curseur du système n'est pas. Le plugin OBS le dessine par-dessus à partir
// de ce protocole (src/wlcursor.c) : une session par wl_output, un buffer shm
// pour l'image, et des événements cursor_enter/leave/info. Sans le global, il
// retombe sur XFixes via Xwayland, dont le pointeur ne bouge jamais : curseur
// figé au centre de la capture.
//
// Le plugin suppose un jeu plein écran : il dessine le curseur à la position
// envoyée, en pixels de la capture. Ici les applications sont des fenêtres
// du monde 3D : la position envoyée est celle du pointeur DANS la fenêtre
// qu'il survole (pixels de capture = pixels de sa swapchain), et l'image est
// celle que cette application a posée (capture_cursor_image). Hors de toute
// fenêtre, en mode caméra, ou pendant un pointer lock : cursor_leave.
//
// Seule la partie curseur est servie : aucun buffer_info principal (le
// plugin n'en attache jamais), attach_buffer/damage_buffer sont ignorés.

#include "wlr_compositor.h"
#include "ext-screencopy-v1-protocol.h"

#include <drm_fourcc.h>
#include <algorithm>
#include <cstring>

extern "C" {
#include <wayland-server-core.h>
}

namespace godot {

static const char *OBS_CURSOR_SEAT = "seat0";

struct ObsCursorSession {
    WlrCompositor *owner = nullptr;
    wl_resource *resource = nullptr;
    // Buffer image du curseur attaché par le client (wl_shm).
    wl_resource *buffer = nullptr;
    wl_listener buffer_destroy{};
    int canvas_width = 0;
    int canvas_height = 0;
    bool commit_pending = false;
    bool on_damage = false;
    bool entered = false;           // dernier cursor_enter/leave envoyé
    // Dernier état envoyé par cursor_info.
    bool image_written = false;
    const void *image_key = nullptr;
    uint64_t image_serial = 0;
    uint64_t image_theme_gen = 0;
    int x = 0, y = 0, w = 0, h = 0, hx = 0, hy = 0;
    bool sent_info = false;
};

struct ObsCursorProtocol {
    static void detach_buffer(ObsCursorSession *s) {
        if (s->buffer) {
            wl_list_remove(&s->buffer_destroy.link);
            wl_list_init(&s->buffer_destroy.link);
            s->buffer = nullptr;
        }
        s->image_written = false;
    }

    static void on_buffer_destroy(wl_listener *listener, void *) {
        ObsCursorSession *s = wl_container_of(listener, s, buffer_destroy);
        wl_list_remove(&s->buffer_destroy.link);
        wl_list_init(&s->buffer_destroy.link);
        s->buffer = nullptr;
        s->image_written = false;
    }

    static ObsCursorSession *from(wl_resource *r) {
        return static_cast<ObsCursorSession *>(wl_resource_get_user_data(r));
    }

    // --- ext_screencopy_session_v1 ----------------------------------------
    static void attach_buffer(wl_client *, wl_resource *, wl_resource *) {}
    static void damage_buffer(wl_client *, wl_resource *, uint32_t, uint32_t, uint32_t, uint32_t) {}

    static void attach_cursor_buffer(wl_client *, wl_resource *res, wl_resource *buffer,
            wl_resource *, uint32_t input_type) {
        ObsCursorSession *s = from(res);
        if (!s || input_type != EXT_SCREENCOPY_SESSION_V1_INPUT_TYPE_POINTER) {
            return;
        }
        if (s->buffer == buffer) {
            return;
        }
        detach_buffer(s);
        if (!buffer) {
            return;
        }
        s->buffer = buffer;
        s->buffer_destroy.notify = on_buffer_destroy;
        wl_resource_add_destroy_listener(buffer, &s->buffer_destroy);
    }

    static void damage_cursor_buffer(wl_client *, wl_resource *, wl_resource *, uint32_t) {
        // Le plugin endommage le buffer à chaque commit alors qu'il le
        // réutilise tel quel : on ne recopie l'image que si elle a changé.
    }

    static void commit(wl_client *, wl_resource *res, uint32_t options) {
        ObsCursorSession *s = from(res);
        if (!s) {
            return;
        }
        s->commit_pending = true;
        s->on_damage = (options & EXT_SCREENCOPY_SESSION_V1_OPTIONS_ON_DAMAGE) != 0;
    }

    static void destroy(wl_client *, wl_resource *res) {
        wl_resource_destroy(res);
    }

    static void on_session_resource_destroy(wl_resource *res) {
        ObsCursorSession *s = from(res);
        if (!s) {
            return;
        }
        detach_buffer(s);
        if (s->owner) {
            auto &v = s->owner->obs_cursor_sessions;
            v.erase(std::remove(v.begin(), v.end(), s), v.end());
        }
        delete s;
    }

    // --- ext_screencopy_manager_v1 ----------------------------------------
    static void capture_output(wl_client *client, wl_resource *mgr, uint32_t id,
            wl_resource *, uint32_t) {
        WlrCompositor *self = static_cast<WlrCompositor *>(wl_resource_get_user_data(mgr));
        wl_resource *res = wl_resource_create(client, &ext_screencopy_session_v1_interface,
            wl_resource_get_version(mgr), id);
        if (!res) {
            wl_client_post_no_memory(client);
            return;
        }
        ObsCursorSession *s = new ObsCursorSession();
        s->owner = self;
        s->resource = res;
        wl_list_init(&s->buffer_destroy.link);
        wl_resource_set_implementation(res, &session_impl, s, on_session_resource_destroy);
        if (!self) {
            ext_screencopy_session_v1_send_failed(res,
                EXT_SCREENCOPY_SESSION_V1_FAILURE_REASON_OUTPUT_MISSING);
            return;
        }
        self->obs_cursor_sessions.push_back(s);

        // Taille fixe : le plugin alloue son buffer une seule fois. Au moins
        // 64×64 et au moins la flèche du thème ; plus grand = rogné.
        int cw = 64, ch = 64;
        if (self->ensure_cursor_image_buffer()) {
            cw = std::max(cw, self->cursor_image_width);
            ch = std::max(ch, self->cursor_image_height);
        }
        s->canvas_width = cw;
        s->canvas_height = ch;
        ext_screencopy_session_v1_send_cursor_buffer_info(res, OBS_CURSOR_SEAT,
            EXT_SCREENCOPY_SESSION_V1_INPUT_TYPE_POINTER,
            EXT_SCREENCOPY_SESSION_V1_BUFFER_TYPE_WL_SHM,
            DRM_FORMAT_ARGB8888, (uint32_t)cw, (uint32_t)ch, (uint32_t)cw * 4);
        ext_screencopy_session_v1_send_init_done(res);
    }

    static void manager_destroy(wl_client *, wl_resource *res) {
        wl_resource_destroy(res);
    }

    static void bind(wl_client *client, void *data, uint32_t version, uint32_t id) {
        wl_resource *res = wl_resource_create(client, &ext_screencopy_manager_v1_interface,
            (int)std::min<uint32_t>(version, 1), id);
        if (!res) {
            wl_client_post_no_memory(client);
            return;
        }
        wl_resource_set_implementation(res, &manager_impl, data, nullptr);
    }

    // Recopie l'image dans le buffer shm du client (toile transparente).
    static bool write_image(ObsCursorSession *s, const WlrCompositor::CaptureCursorImage &ci) {
        // wl_shm est servi par wlroots (wlr_shm) : wl_shm_buffer_get ne
        // reconnaît pas ses buffers, on passe par wlr_buffer.
        wlr_buffer *buf = s->buffer ? wlr_buffer_try_from_resource(s->buffer) : nullptr;
        if (!buf) {
            return false;
        }
        void *data = nullptr;
        uint32_t fmt = 0;
        size_t stride = 0;
        bool ok = wlr_buffer_begin_data_ptr_access(buf, WLR_BUFFER_DATA_PTR_ACCESS_WRITE,
            &data, &fmt, &stride);
        int bw = buf->width;
        int bh = buf->height;
        if (ok && (fmt != DRM_FORMAT_ARGB8888 || bw <= 0 || bh <= 0 || stride < (size_t)bw * 4)) {
            wlr_buffer_end_data_ptr_access(buf);
            ok = false;
        }
        if (!ok) {
            wlr_buffer_unlock(buf);
            return false;
        }
        int w = std::min(ci.width, bw);
        int h = std::min(ci.height, bh);
        uint8_t *dst = static_cast<uint8_t *>(data);
        for (int y = 0; y < bh; y++) {
            uint8_t *row = dst + (size_t)y * stride;
            memset(row, 0, (size_t)bw * 4);
            if (y < h) {
                memcpy(row, ci.pixels + (size_t)y * ci.width * 4, (size_t)w * 4);
            }
        }
        wlr_buffer_end_data_ptr_access(buf);
        wlr_buffer_unlock(buf);
        return true;
    }

    static const struct ext_screencopy_session_v1_interface session_impl;
    static const struct ext_screencopy_manager_v1_interface manager_impl;
};

const struct ext_screencopy_session_v1_interface ObsCursorProtocol::session_impl = {
    .attach_buffer = ObsCursorProtocol::attach_buffer,
    .damage_buffer = ObsCursorProtocol::damage_buffer,
    .attach_cursor_buffer = ObsCursorProtocol::attach_cursor_buffer,
    .damage_cursor_buffer = ObsCursorProtocol::damage_cursor_buffer,
    .commit = ObsCursorProtocol::commit,
    .destroy = ObsCursorProtocol::destroy,
};

const struct ext_screencopy_manager_v1_interface ObsCursorProtocol::manager_impl = {
    .capture_output = ObsCursorProtocol::capture_output,
};

void WlrCompositor::create_obs_cursor_global() {
    if (obs_cursor_manager || !display) {
        return;
    }
    obs_cursor_manager = wl_global_create(display, &ext_screencopy_manager_v1_interface, 1,
        this, ObsCursorProtocol::bind);
    if (!obs_cursor_manager) {
        UtilityFunctions::printerr("waylandgodot: failed to create ext_screencopy_manager_v1 global");
    }
}

void WlrCompositor::destroy_obs_cursor_sessions() {
    // Les ressources restent valides jusqu'à la déconnexion du client :
    // on les détache seulement du compositeur.
    for (ObsCursorSession *s : obs_cursor_sessions) {
        s->owner = nullptr;
        ObsCursorProtocol::detach_buffer(s);
    }
    obs_cursor_sessions.clear();
}

void WlrCompositor::update_obs_cursor_sessions() {
    if (obs_cursor_sessions.empty()) {
        return;
    }
    // Fenêtre survolée par le pointeur du jeu, hors mode caméra et hors
    // pointer lock (le jeu capturé a alors masqué son curseur).
    WindowState *target = nullptr;
    if (cursor_visible) {
        for (auto &pair : windows) {
            if (pair.second.pointer_inside) {
                target = &pair.second;
                break;
            }
        }
    }
    CaptureCursorImage ci;
    bool entered = false;
    if (target) {
        auto lk = window_pointer_locked.find(target->id);
        bool locked = lk != window_pointer_locked.end() && lk->second;
        entered = !locked && capture_cursor_image(target, ci);
    }

    for (ObsCursorSession *s : std::vector<ObsCursorSession *>(obs_cursor_sessions)) {
        if (entered != s->entered) {
            s->entered = entered;
            if (entered) {
                ext_screencopy_session_v1_send_cursor_enter(s->resource, OBS_CURSOR_SEAT,
                    EXT_SCREENCOPY_SESSION_V1_INPUT_TYPE_POINTER);
            } else {
                ext_screencopy_session_v1_send_cursor_leave(s->resource, OBS_CURSOR_SEAT,
                    EXT_SCREENCOPY_SESSION_V1_INPUT_TYPE_POINTER);
            }
        }
        if (!entered || !s->commit_pending || !s->buffer) {
            continue;
        }
        bool image_changed = !s->image_written || ci.key != s->image_key
            || ci.serial != s->image_serial || cursor_theme_gen != s->image_theme_gen;
        int x = (int)target->pointer_x;
        int y = (int)target->pointer_y;
        int w = std::min(ci.width, s->canvas_width);
        int h = std::min(ci.height, s->canvas_height);
        bool moved = !s->sent_info || x != s->x || y != s->y || w != s->w || h != s->h
            || ci.hotspot_x != s->hx || ci.hotspot_y != s->hy;
        if (s->on_damage && !image_changed && !moved) {
            continue;
        }
        bool damaged = false;
        if (image_changed) {
            if (!ObsCursorProtocol::write_image(s, ci)) {
                ext_screencopy_session_v1_send_failed(s->resource,
                    EXT_SCREENCOPY_SESSION_V1_FAILURE_REASON_INVALID_CURSOR_BUFFER);
                s->commit_pending = false;
                continue;
            }
            damaged = true;
            s->image_written = true;
            s->image_key = ci.key;
            s->image_serial = ci.serial;
            s->image_theme_gen = cursor_theme_gen;
        }
        s->x = x; s->y = y; s->w = w; s->h = h;
        s->hx = ci.hotspot_x; s->hy = ci.hotspot_y;
        s->sent_info = true;
        ext_screencopy_session_v1_send_cursor_info(s->resource, OBS_CURSOR_SEAT,
            EXT_SCREENCOPY_SESSION_V1_INPUT_TYPE_POINTER, damaged ? 1 : 0,
            x, y, w, h, ci.hotspot_x, ci.hotspot_y);
        timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        uint64_t sec = (uint64_t)now.tv_sec;
        ext_screencopy_session_v1_send_presentation_time(s->resource,
            (uint32_t)(sec >> 32), (uint32_t)(sec & 0xffffffff), (uint32_t)now.tv_nsec);
        ext_screencopy_session_v1_send_ready(s->resource);
        s->commit_pending = false;
    }
}

} // namespace godot

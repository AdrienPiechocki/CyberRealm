// wp_fifo_v1 : contrainte « une image par rafraîchissement » (présentation FIFO Vulkan / vsync).
//
// Absent de wlroots 0.19. Sans ce global, SDL 3.4 refuse Wayland (« falling back to XWayland for GPU
// performance reasons ») et passe par XWayland : en mode focus, la caméra FPS de Minecraft 26.x
// revenait sans cesse en arrière (lock Xwayland posé/retiré en rafales).
//
// Fonctionnement :
//   - set_barrier : quand le commit qui le porte est appliqué, la surface passe en « barrière posée ».
//   - wait_barrier : un commit qui le porte n'est pas appliqué tant que la barrière est posée. On le
//     retient avec wlr_surface_lock_pending() (wlroots met l'état en cache, dans l'ordre des commits).
//   - Rafraîchissement : le compositeur n'a pas de vblank à lui ; l'échéance est la frame du jeu.
//     fifo_refresh(), appelé par _process avant l'envoi des frame done, lève la barrière et libère
//     les commits retenus jusqu'à ce que l'un d'eux en repose une.
// CYBERREALM_FIFO=0 retire le global (SDL retombe alors sur XWayland).

#include "wlr_compositor.h"

#include <godot_cpp/variant/utility_functions.hpp>
#include <cstdlib>
#include <cstring>
#include <deque>

extern "C" {
#include <wlr/types/wlr_subcompositor.h>
#include "fifo-v1-protocol.h"
}

using namespace godot;

namespace godot {

struct FifoState {
    bool set_barrier;
    bool wait_barrier;
};

struct FifoSurface {
    WlrCompositor *comp = nullptr;
    wl_resource *resource = nullptr;
    wlr_surface *surface = nullptr; // nullptr une fois la surface détruite
    wlr_surface_synced synced{};
    FifoState pending{}, current{};
    bool barrier = false;            // condition « fifo_barrier » posée
    std::deque<uint32_t> locks;      // commits retenus (numéros de wlr_surface_lock_pending)
    wl_listener client_commit{}, surface_destroy{};
};

static void fifo_move_state(void *dst, void *src) {
    *static_cast<FifoState *>(dst) = *static_cast<FifoState *>(src);
    *static_cast<FifoState *>(src) = FifoState{};
}

// État appliqué (commit direct ou état en cache libéré) : set_barrier pose la barrière.
static void fifo_synced_commit(wlr_surface_synced *synced) {
    FifoSurface *fs = wl_container_of(synced, fs, synced);
    if (fs->current.set_barrier) {
        fs->barrier = true;
    }
}

static const wlr_surface_synced_impl fifo_synced_impl = {
    sizeof(FifoState),
    nullptr,
    nullptr,
    fifo_move_state,
    fifo_synced_commit,
};

// Avant que wlroots applique (ou mette en cache) l'état en attente.
static void fifo_handle_client_commit(wl_listener *l, void *) {
    FifoSurface *fs = wl_container_of(l, fs, client_commit);
    if (!fs->pending.wait_barrier) {
        return;
    }
    // Contrainte ignorée pour une sous-surface synchronisée (spécification).
    wlr_subsurface *sub = wlr_subsurface_try_from_wlr_surface(fs->surface);
    if (sub && sub->synchronized) {
        return;
    }
    if (!fs->barrier && fs->locks.empty()) {
        return;
    }
    fs->locks.push_back(wlr_surface_lock_pending(fs->surface));
}

// Détache la surface. release : libérer les commits retenus (fifo détruit, surface vivante) ;
// à la destruction de la surface, wlroots jette lui-même les états en cache.
static void fifo_detach_surface(FifoSurface *fs, bool release) {
    if (!fs->surface) {
        return;
    }
    wlr_surface *surface = fs->surface;
    if (release) {
        while (!fs->locks.empty()) {
            uint32_t seq = fs->locks.front();
            fs->locks.pop_front();
            wlr_surface_unlock_cached(surface, seq);
        }
    }
    fs->locks.clear();
    wl_list_remove(&fs->client_commit.link);
    wl_list_remove(&fs->surface_destroy.link);
    wlr_surface_synced_finish(&fs->synced);
    fs->comp->fifo_surfaces.erase(surface);
    fs->surface = nullptr;
}

static void fifo_handle_surface_destroy(wl_listener *l, void *) {
    FifoSurface *fs = wl_container_of(l, fs, surface_destroy);
    fifo_detach_surface(fs, false);
}

static FifoSurface *fifo_from_resource(wl_resource *resource) {
    return static_cast<FifoSurface *>(wl_resource_get_user_data(resource));
}

static void fifo_set_barrier(wl_client *, wl_resource *resource) {
    FifoSurface *fs = fifo_from_resource(resource);
    if (!fs->surface) {
        wl_resource_post_error(resource, WP_FIFO_V1_ERROR_SURFACE_DESTROYED, "surface destroyed");
        return;
    }
    fs->pending.set_barrier = true;
}

static void fifo_wait_barrier(wl_client *, wl_resource *resource) {
    FifoSurface *fs = fifo_from_resource(resource);
    if (!fs->surface) {
        wl_resource_post_error(resource, WP_FIFO_V1_ERROR_SURFACE_DESTROYED, "surface destroyed");
        return;
    }
    fs->pending.wait_barrier = true;
}

static void fifo_destroy(wl_client *, wl_resource *resource) {
    wl_resource_destroy(resource);
}

static const struct wp_fifo_v1_interface fifo_impl = {
    fifo_set_barrier,
    fifo_wait_barrier,
    fifo_destroy,
};

static void fifo_resource_destroy(wl_resource *resource) {
    FifoSurface *fs = fifo_from_resource(resource);
    fifo_detach_surface(fs, true);
    delete fs;
}

static void fifo_manager_destroy(wl_client *, wl_resource *resource) {
    wl_resource_destroy(resource);
}

static void fifo_manager_get_fifo(wl_client *client, wl_resource *resource, uint32_t id,
        wl_resource *surface_resource) {
    WlrCompositor *comp = static_cast<WlrCompositor *>(wl_resource_get_user_data(resource));
    wlr_surface *surface = wlr_surface_from_resource(surface_resource);
    if (comp->fifo_surfaces.count(surface)) {
        wl_resource_post_error(resource, WP_FIFO_MANAGER_V1_ERROR_ALREADY_EXISTS,
            "a wp_fifo_v1 object already exists for this surface");
        return;
    }
    wl_resource *fifo_resource = wl_resource_create(client, &wp_fifo_v1_interface,
        wl_resource_get_version(resource), id);
    if (!fifo_resource) {
        wl_client_post_no_memory(client);
        return;
    }
    FifoSurface *fs = new FifoSurface();
    fs->comp = comp;
    fs->resource = fifo_resource;
    fs->surface = surface;
    if (!wlr_surface_synced_init(&fs->synced, surface, &fifo_synced_impl, &fs->pending, &fs->current)) {
        delete fs;
        wl_resource_destroy(fifo_resource);
        wl_client_post_no_memory(client);
        return;
    }
    fs->client_commit.notify = fifo_handle_client_commit;
    wl_signal_add(&surface->events.client_commit, &fs->client_commit);
    fs->surface_destroy.notify = fifo_handle_surface_destroy;
    wl_signal_add(&surface->events.destroy, &fs->surface_destroy);
    comp->fifo_surfaces[surface] = fs;
    wl_resource_set_implementation(fifo_resource, &fifo_impl, fs, fifo_resource_destroy);
}

static const struct wp_fifo_manager_v1_interface fifo_manager_impl = {
    fifo_manager_destroy,
    fifo_manager_get_fifo,
};

static void fifo_manager_bind(wl_client *client, void *data, uint32_t version, uint32_t id) {
    wl_resource *resource = wl_resource_create(client, &wp_fifo_manager_v1_interface, version, id);
    if (!resource) {
        wl_client_post_no_memory(client);
        return;
    }
    wl_resource_set_implementation(resource, &fifo_manager_impl, data, nullptr);
}

void WlrCompositor::setup_fifo() {
    const char *env = getenv("CYBERREALM_FIFO");
    if (env && strcmp(env, "0") == 0) {
        UtilityFunctions::print("waylandgodot: wp_fifo_manager_v1 disabled (CYBERREALM_FIFO=0)");
        return;
    }
    fifo_global = wl_global_create(display, &wp_fifo_manager_v1_interface, 1, this, fifo_manager_bind);
    if (!fifo_global) {
        UtilityFunctions::printerr("waylandgodot: failed to create wp_fifo_manager_v1 global");
        return;
    }
    UtilityFunctions::print("waylandgodot: wp_fifo_manager_v1 announced");
}

// Échéance de rafraîchissement (une frame du jeu) : lève les barrières et applique les commits
// retenus, jusqu'à ce que l'un d'eux repose une barrière.
void WlrCompositor::fifo_refresh() {
    for (auto &pair : fifo_surfaces) {
        FifoSurface *fs = pair.second;
        fs->barrier = false;
        while (!fs->barrier && !fs->locks.empty()) {
            uint32_t seq = fs->locks.front();
            fs->locks.pop_front();
            wlr_surface_unlock_cached(pair.first, seq);
        }
    }
}

} // namespace godot

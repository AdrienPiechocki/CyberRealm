// Sorties DRM et leurs modes, pour le menu « Display » du jeu : la session KMS
// (driver Godot `kms`) choisit sa sortie et son mode au démarrage via
// CYBERREALM_KMS_OUTPUT / CYBERREALM_KMS_MODE (kms.env). Lecture seule, sans
// DRM master : drmModeGetConnectorCurrent ne relance pas de détection.

#include "wlr_compositor.h"

#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#include <algorithm>
#include <string>
#include <vector>
#include <xf86drm.h>
#include <xf86drmMode.h>

using namespace godot;

// Fréquence exacte en Hz (même calcul que drm_mode_vrefresh, sans arrondi).
static double mode_refresh_hz(const drmModeModeInfo &m) {
    if (m.htotal == 0 || m.vtotal == 0) {
        return (double)m.vrefresh;
    }
    double hz = (double)m.clock * 1000.0 / ((double)m.htotal * (double)m.vtotal);
    if (m.flags & DRM_MODE_FLAG_INTERLACE) hz *= 2.0;
    if (m.flags & DRM_MODE_FLAG_DBLSCAN) hz /= 2.0;
    if (m.vscan > 1) hz /= m.vscan;
    return hz;
}

Array WlrCompositor::list_drm_outputs() {
    Array out;
    std::vector<std::string> cards;
    if (DIR *dir = opendir("/dev/dri")) {
        while (dirent *e = readdir(dir)) {
            if (strncmp(e->d_name, "card", 4) == 0) {
                cards.push_back(std::string("/dev/dri/") + e->d_name);
            }
        }
        closedir(dir);
    }
    std::sort(cards.begin(), cards.end());
    for (const std::string &path : cards) {
        int fd = open(path.c_str(), O_RDWR | O_CLOEXEC);
        if (fd < 0) {
            fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
        }
        if (fd < 0) {
            continue;
        }
        if (drmModeRes *res = drmModeGetResources(fd)) {
            for (int i = 0; i < res->count_connectors; i++) {
                drmModeConnector *c = drmModeGetConnectorCurrent(fd, res->connectors[i]);
                if (!c) {
                    continue;
                }
                if (c->connection == DRM_MODE_CONNECTED && c->count_modes > 0) {
                    Dictionary o;
                    // Nom identique à _connector_name du driver KMS (« DP-1 »).
                    const char *type = drmModeGetConnectorTypeName(c->connector_type);
                    o["name"] = String(type ? type : "Unknown") + "-" + String::num_int64(c->connector_type_id);
                    o["card"] = String(path.c_str()).get_file();
                    o["internal"] = c->connector_type == DRM_MODE_CONNECTOR_eDP
                        || c->connector_type == DRM_MODE_CONNECTOR_LVDS
                        || c->connector_type == DRM_MODE_CONNECTOR_DSI;
                    Array modes;
                    for (int m = 0; m < c->count_modes; m++) {
                        const drmModeModeInfo &mi = c->modes[m];
                        if (mi.flags & DRM_MODE_FLAG_INTERLACE) {
                            continue;   // pas de mode entrelacé sur un écran de jeu
                        }
                        Dictionary md;
                        md["width"] = (int)mi.hdisplay;
                        md["height"] = (int)mi.vdisplay;
                        md["refresh"] = mode_refresh_hz(mi);
                        md["preferred"] = (mi.type & DRM_MODE_TYPE_PREFERRED) != 0;
                        modes.push_back(md);
                    }
                    o["modes"] = modes;
                    out.push_back(o);
                }
                drmModeFreeConnector(c);
            }
            drmModeFreeResources(res);
        }
        close(fd);
    }
    return out;
}

Array WlrCompositor::kms_foreign_screens() {
    return kms_foreign_outputs.sync();
}

bool WlrCompositor::kms_foreign_present(const String &name, const PackedByteArray &rgba, int width, int height, int degrees) {
    return kms_foreign_outputs.present(name.utf8().get_data(), rgba, width, height, degrees);
}

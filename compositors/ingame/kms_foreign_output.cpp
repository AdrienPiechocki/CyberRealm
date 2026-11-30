// Écrans d'un autre GPU (voir kms_foreign_output.h).

#include "kms_foreign_output.h"

#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <drm_fourcc.h>
#include <poll.h>
#include <sys/mman.h>
#include <xf86drm.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <map>
#include <sstream>

using namespace godot;

namespace {

int64_t now_ms() {
	return std::chrono::duration_cast<std::chrono::milliseconds>(
		std::chrono::steady_clock::now().time_since_epoch()).count();
}

// Fréquence exacte (même calcul que drm_outputs.cpp / le driver).
double mode_hz(const drmModeModeInfo &m) {
	if (m.htotal == 0 || m.vtotal == 0) return (double)m.vrefresh;
	double hz = (double)m.clock * 1000.0 / ((double)m.htotal * (double)m.vtotal);
	if (m.flags & DRM_MODE_FLAG_INTERLACE) hz *= 2.0;
	if (m.flags & DRM_MODE_FLAG_DBLSCAN) hz /= 2.0;
	if (m.vscan > 1) hz /= m.vscan;
	return hz;
}

std::string connector_name(const drmModeConnector *c) {
	const char *type = drmModeGetConnectorTypeName(c->connector_type);
	return std::string(type ? type : "Unknown") + "-" + std::to_string(c->connector_type_id);
}

std::vector<std::string> split(const std::string &s, char sep) {
	std::vector<std::string> out;
	std::string cur;
	std::istringstream in(s);
	while (std::getline(in, cur, sep)) {
		if (!cur.empty()) out.push_back(cur);
	}
	return out;
}

struct Wanted {
	int w = 0;
	int h = 0;
	double hz = 0.0; // 0 : la plus haute
};

// CYBERREALM_KMS_SCREEN_MODES : « DP-1=1920x1080@60.00,HDMI-A-1=2560x1440 ».
std::map<std::string, Wanted> parse_modes(const char *env) {
	std::map<std::string, Wanted> out;
	if (!env) return out;
	for (const std::string &entry : split(env, ',')) {
		size_t eq = entry.find('=');
		if (eq == std::string::npos) continue;
		Wanted wd;
		std::string spec = entry.substr(eq + 1);
		size_t at = spec.find('@');
		if (sscanf(spec.substr(0, at).c_str(), "%dx%d", &wd.w, &wd.h) != 2) continue;
		if (at != std::string::npos) wd.hz = atof(spec.c_str() + at + 1);
		out[entry.substr(0, eq)] = wd;
	}
	return out;
}

// Même règle que les écrans secondaires du driver : mode demandé s'il existe,
// sinon le plus grand puis la plus haute fréquence.
bool pick_mode(const drmModeConnector *c, const Wanted *wanted, drmModeModeInfo &r_mode) {
	int best = -1;
	if (wanted) {
		double best_d = 1e9;
		for (int i = 0; i < c->count_modes; i++) {
			const drmModeModeInfo &m = c->modes[i];
			if (m.hdisplay != wanted->w || m.vdisplay != wanted->h) continue;
			double d = wanted->hz > 0.0 ? std::fabs(mode_hz(m) - wanted->hz) : -mode_hz(m);
			if (best < 0 || d < best_d) {
				best = i;
				best_d = d;
			}
		}
		if (best >= 0 && wanted->hz > 0.0 && best_d > 0.5) best = -1; // fréquence absente
	}
	if (best < 0) {
		for (int i = 0; i < c->count_modes; i++) {
			const drmModeModeInfo &m = c->modes[i];
			if (best < 0) {
				best = i;
				continue;
			}
			const drmModeModeInfo &b = c->modes[best];
			long area = (long)m.hdisplay * m.vdisplay, barea = (long)b.hdisplay * b.vdisplay;
			if (area > barea || (area == barea && mode_hz(m) > mode_hz(b))) best = i;
		}
	}
	if (best < 0) return false;
	r_mode = c->modes[best];
	return true;
}

// CRTC du connecteur : celui de son encodeur courant, sinon le premier possible
// qui n'est pas déjà pris par une autre de nos sorties sur la même carte.
uint32_t pick_crtc(int fd, const drmModeConnector *c, const std::vector<uint32_t> &taken) {
	drmModeRes *res = drmModeGetResources(fd);
	if (!res) return 0;
	uint32_t crtc = 0;
	if (c->encoder_id) {
		if (drmModeEncoder *e = drmModeGetEncoder(fd, c->encoder_id)) {
			if (e->crtc_id && std::find(taken.begin(), taken.end(), e->crtc_id) == taken.end()) crtc = e->crtc_id;
			drmModeFreeEncoder(e);
		}
	}
	for (int i = 0; !crtc && i < c->count_encoders; i++) {
		drmModeEncoder *e = drmModeGetEncoder(fd, c->encoders[i]);
		if (!e) continue;
		for (int k = 0; k < res->count_crtcs; k++) {
			if ((e->possible_crtcs & (1u << k)) &&
					std::find(taken.begin(), taken.end(), res->crtcs[k]) == taken.end()) {
				crtc = res->crtcs[k];
				break;
			}
		}
		drmModeFreeEncoder(e);
	}
	drmModeFreeResources(res);
	return crtc;
}

} // namespace

KmsForeignOutputs::~KmsForeignOutputs() {
	{
		std::lock_guard<std::mutex> g(mutex);
		stop = true;
	}
	cv.notify_all();
	if (worker.joinable()) worker.join();
	for (Output *o : outputs) {
		destroy_buffers(o);
		delete o;
	}
	outputs.clear();
}

void KmsForeignOutputs::ensure_worker() {
	if (!worker.joinable()) worker = std::thread(&KmsForeignOutputs::worker_loop, this);
}

Array KmsForeignOutputs::sync() {
	const char *screens_env = getenv("CYBERREALM_KMS_FOREIGN_SCREENS");
	const char *modes_env = getenv("CYBERREALM_KMS_SCREEN_MODES");
	std::string env = std::string(screens_env ? screens_env : "") + "|" + (modes_env ? modes_env : "");

	if (env != applied_env) {
		applied_env = env;
		std::map<std::string, Wanted> modes = parse_modes(modes_env);
		// nom → (carte, fd)
		std::map<std::string, std::pair<std::string, int>> wanted;
		for (const std::string &entry : split(screens_env ? screens_env : "", ',')) {
			size_t eq = entry.find('='), colon = entry.rfind(':');
			if (eq == std::string::npos || colon == std::string::npos || colon < eq) continue;
			wanted[entry.substr(0, eq)] = { entry.substr(eq + 1, colon - eq - 1), atoi(entry.c_str() + colon + 1) };
		}

		std::lock_guard<std::mutex> g(mutex);
		for (Output *o : outputs) {
			if (!o->removed && !wanted.count(o->name)) {
				o->removed = true;
				UtilityFunctions::print("waylandgodot: foreign screen ", o->name.c_str(), " removed");
			}
		}
		for (auto &kv : wanted) {
			const std::string &name = kv.first;
			int fd = kv.second.second;
			Output *o = nullptr;
			for (Output *x : outputs) {
				if (!x->removed && x->name == name) o = x;
			}
			// Connecteur (sans nouveau sondage : le driver vient de le faire).
			drmModeConnector *c = nullptr;
			if (drmModeRes *res = drmModeGetResources(fd)) {
				for (int i = 0; i < res->count_connectors && !c; i++) {
					drmModeConnector *x = drmModeGetConnectorCurrent(fd, res->connectors[i]);
					if (x && connector_name(x) == name && x->count_modes > 0) c = x;
					else if (x) drmModeFreeConnector(x);
				}
				drmModeFreeResources(res);
			}
			if (!c) continue;
			auto mit = modes.find(name);
			drmModeModeInfo mode;
			if (!pick_mode(c, mit != modes.end() ? &mit->second : nullptr, mode)) {
				drmModeFreeConnector(c);
				continue;
			}
			if (!o) {
				std::vector<uint32_t> taken;
				for (Output *x : outputs) {
					if (!x->removed && x->fd == fd) taken.push_back(x->crtc_id);
				}
				uint32_t crtc = pick_crtc(fd, c, taken);
				if (!crtc) {
					UtilityFunctions::printerr("waylandgodot: foreign screen ", name.c_str(), ": no free CRTC");
					drmModeFreeConnector(c);
					continue;
				}
				o = new Output();
				o->name = name;
				o->card = kv.second.first;
				o->fd = fd;
				o->connector_id = c->connector_id;
				o->crtc_id = crtc;
				outputs.push_back(o);
			}
			if (memcmp(&o->mode, &mode, sizeof(mode)) != 0) {
				o->mode = mode;
				o->width = mode.hdisplay;
				o->height = mode.vdisplay;
				o->refresh = mode_hz(mode);
				o->mode_changed = true;
				UtilityFunctions::print("waylandgodot: foreign screen ", name.c_str(), " on ", o->card.c_str(),
					" ", o->width, "x", o->height, "@", o->refresh, " Hz (crtc ", o->crtc_id, ")");
			}
			drmModeFreeConnector(c);
		}
		ensure_worker();
		cv.notify_all();
	}

	Array out;
	std::lock_guard<std::mutex> g(mutex);
	for (Output *o : outputs) {
		if (o->removed) continue;
		Dictionary d;
		d["name"] = String(o->name.c_str());
		d["width"] = o->width;
		d["height"] = o->height;
		d["refresh"] = o->refresh;
		out.append(d);
	}
	return out;
}

bool KmsForeignOutputs::present(const std::string &name, const PackedByteArray &rgba, int width, int height, int degrees) {
	if (width <= 0 || height <= 0 || rgba.size() < (int64_t)width * height * 4) return false;
	std::lock_guard<std::mutex> g(mutex);
	for (Output *o : outputs) {
		if (o->removed || o->name != name) continue;
		o->frame.resize((size_t)width * height * 4);
		memcpy(o->frame.data(), rgba.ptr(), o->frame.size());
		o->frame_w = width;
		o->frame_h = height;
		o->frame_deg = degrees;
		o->has_frame = true;
		cv.notify_all();
		return true;
	}
	return false;
}

// ---------------------------------------------------------------------------
// Thread worker : seul à toucher aux buffers et à la carte en écriture.
// ---------------------------------------------------------------------------

bool KmsForeignOutputs::ensure_buffers(Output *o) {
	if (o->buf_w == o->width && o->buf_h == o->height && o->bufs[0].fb && o->bufs[1].fb) return true;
	destroy_buffers(o);
	for (Buffer &b : o->bufs) {
		drm_mode_create_dumb create = {};
		create.width = (uint32_t)o->width;
		create.height = (uint32_t)o->height;
		create.bpp = 32;
		if (drmIoctl(o->fd, DRM_IOCTL_MODE_CREATE_DUMB, &create) != 0) {
			UtilityFunctions::printerr("waylandgodot: foreign screen ", o->name.c_str(), ": CREATE_DUMB failed (", strerror(errno), ")");
			destroy_buffers(o);
			return false;
		}
		b.handle = create.handle;
		b.pitch = create.pitch;
		b.size = create.size;
		uint32_t handles[4] = { b.handle }, pitches[4] = { b.pitch }, offsets[4] = { 0 };
		if (drmModeAddFB2(o->fd, (uint32_t)o->width, (uint32_t)o->height, DRM_FORMAT_XRGB8888,
				handles, pitches, offsets, &b.fb, 0) != 0) {
			UtilityFunctions::printerr("waylandgodot: foreign screen ", o->name.c_str(), ": AddFB2 failed (", strerror(errno), ")");
			destroy_buffers(o);
			return false;
		}
		drm_mode_map_dumb map = {};
		map.handle = b.handle;
		if (drmIoctl(o->fd, DRM_IOCTL_MODE_MAP_DUMB, &map) != 0) {
			destroy_buffers(o);
			return false;
		}
		void *p = mmap(nullptr, b.size, PROT_READ | PROT_WRITE, MAP_SHARED, o->fd, map.offset);
		if (p == MAP_FAILED) {
			destroy_buffers(o);
			return false;
		}
		b.map = static_cast<uint8_t *>(p);
		memset(b.map, 0, b.size);
	}
	o->buf_w = o->width;
	o->buf_h = o->height;
	o->front = -1;
	return true;
}

void KmsForeignOutputs::destroy_buffers(Output *o) {
	for (Buffer &b : o->bufs) {
		if (b.map) munmap(b.map, b.size);
		if (b.fb) drmModeRmFB(o->fd, b.fb);
		if (b.handle) {
			drm_mode_destroy_dumb d = {};
			d.handle = b.handle;
			drmIoctl(o->fd, DRM_IOCTL_MODE_DESTROY_DUMB, &d);
		}
		b = Buffer();
	}
	o->buf_w = o->buf_h = 0;
	o->front = -1;
}

// RGBA (sens de lecture, w×h) → XRGB8888 (octets B,G,R,X) dans le buffer de
// l'écran, tourné selon l'orientation. Chaque ligne est composée en mémoire
// cachée puis copiée d'un bloc : le dumb buffer est en VRAM, mappé en
// write-combining (des écritures octet par octet y seraient très lentes).
void KmsForeignOutputs::blit(Output *o, Buffer &dst, const std::vector<uint8_t> &src, int w, int h, int deg) {
	const int pw = o->width, ph = o->height;
	// Taille physique attendue du contenu : sinon (image d'avant un changement de
	// mode) on la recadre/complète en noir.
	std::vector<uint32_t> row((size_t)pw);
	const uint32_t *s = reinterpret_cast<const uint32_t *>(src.data());
	auto px = [&](int u, int v) -> uint32_t {
		if (u < 0 || v < 0 || u >= w || v >= h) return 0;
		uint32_t c = s[(size_t)v * w + u]; // octets R,G,B,A → entier 0xAABBGGRR
		return ((c & 0xFFu) << 16) | (c & 0xFF00u) | ((c >> 16) & 0xFFu);
	};
	for (int y = 0; y < ph; y++) {
		for (int x = 0; x < pw; x++) {
			int u, v;
			switch (deg) {
				case 90: u = ph - 1 - y; v = x; break;   // haut du contenu sur le bord gauche
				case 270: u = y; v = pw - 1 - x; break;
				case 180: u = pw - 1 - x; v = ph - 1 - y; break;
				default: u = x; v = y; break;
			}
			row[x] = px(u, v);
		}
		memcpy(dst.map + (size_t)y * dst.pitch, row.data(), (size_t)pw * 4);
	}
}

void KmsForeignOutputs::page_flip_handler(int, unsigned int, unsigned int, unsigned int, void *data) {
	Output *o = static_cast<Output *>(data);
	o->flip_pending = false;
}

void KmsForeignOutputs::commit(Output *o, int back) {
	if (o->needs_modeset) {
		drmModeModeInfo mode = o->mode;
		uint32_t connector = o->connector_id;
		if (drmModeSetCrtc(o->fd, o->crtc_id, o->bufs[back].fb, 0, 0, &connector, 1, &mode) != 0) {
			static int64_t last_log = 0;
			if (now_ms() - last_log > 5000) {
				last_log = now_ms();
				UtilityFunctions::printerr("waylandgodot: foreign screen ", o->name.c_str(), ": modeset failed (", strerror(errno), ")");
			}
			return;
		}
		o->needs_modeset = false;
		o->front = back;
		return;
	}
	if (drmModePageFlip(o->fd, o->crtc_id, o->bufs[back].fb, DRM_MODE_PAGE_FLIP_EVENT, o) != 0) {
		// EBUSY : flip précédent pas encore vu (rare) ; autre erreur : écran repris par un
		// autre maître ou CRTC éteint → modeset au prochain envoi.
		if (errno != EBUSY) o->needs_modeset = true;
		return;
	}
	o->flip_pending = true;
	o->flip_since_ms = now_ms();
	o->front = back;
}

void KmsForeignOutputs::worker_loop() {
	std::vector<uint8_t> frame;
	for (;;) {
		// 1. Événements de flip.
		std::vector<int> fds;
		{
			std::lock_guard<std::mutex> g(mutex);
			if (stop) return;
			for (Output *o : outputs) {
				if (o->flip_pending && std::find(fds.begin(), fds.end(), o->fd) == fds.end()) fds.push_back(o->fd);
			}
		}
		if (!fds.empty()) {
			std::vector<pollfd> pfds;
			for (int fd : fds) pfds.push_back({ fd, POLLIN, 0 });
			if (poll(pfds.data(), pfds.size(), 20) > 0) {
				drmEventContext ev = {};
				ev.version = 2;
				ev.page_flip_handler = page_flip_handler;
				for (const pollfd &p : pfds) {
					if (p.revents & POLLIN) drmHandleEvent(p.fd, &ev); // flip_pending : thread worker seul
				}
			}
		}

		// 2. Sorties retirées, changements de mode, images à envoyer.
		bool idle = true;
		std::vector<Output *> dead;
		{
			std::lock_guard<std::mutex> g(mutex);
			for (auto it = outputs.begin(); it != outputs.end();) {
				if ((*it)->removed && !(*it)->flip_pending) {
					dead.push_back(*it);
					it = outputs.erase(it);
				} else {
					++it;
				}
			}
		}
		for (Output *o : dead) {
			destroy_buffers(o);
			delete o;
		}

		std::vector<Output *> snapshot;
		{
			std::lock_guard<std::mutex> g(mutex);
			snapshot = outputs;
		}
		for (Output *o : snapshot) {
			int64_t t = now_ms();
			if (o->flip_pending && t - o->flip_since_ms > 500) {
				// Événement perdu (changement de VT pendant le flip) : on repart d'un modeset.
				o->flip_pending = false;
				o->needs_modeset = true;
			}
			if (o->flip_pending) {
				idle = false;
				continue;
			}
			int fw = 0, fh = 0, deg = 0;
			bool removed = false;
			{
				std::lock_guard<std::mutex> g(mutex);
				removed = o->removed;
				if (o->mode_changed) {
					o->mode_changed = false;
					o->needs_modeset = true;
				}
				if (o->has_frame && !removed) {
					o->has_frame = false;
					frame.swap(o->frame);
					fw = o->frame_w;
					fh = o->frame_h;
					deg = o->frame_deg;
				}
			}
			if (removed || fw == 0) continue;
			// Pas maître (VT inactif, ou pas encore rendu par logind) : image jetée.
			if (!drmIsMaster(o->fd)) {
				o->needs_modeset = true;
				continue;
			}
			if (!ensure_buffers(o)) continue;
			int back = o->front == 0 ? 1 : 0;
			blit(o, o->bufs[back], frame, fw, fh, deg);
			commit(o, back);
			if (o->flip_pending) idle = false;
		}

		if (idle) {
			std::unique_lock<std::mutex> lk(mutex);
			cv.wait_for(lk, std::chrono::milliseconds(100), [&] {
				if (stop) return true;
				for (Output *o : outputs) {
					if (o->has_frame || o->removed || o->mode_changed) return true;
				}
				return false;
			});
		}
	}
}

#ifndef KMS_FOREIGN_OUTPUT_H
#define KMS_FOREIGN_OUTPUT_H

// Écrans « étrangers » de la session KMS : branchés sur un autre GPU que celui
// qui rend le jeu (machine hybride : eDP sur l'iGPU, DP-1 sur le dGPU). Godot ne
// peut pas y créer de swapchain (une surface VK_KHR_display n'existe que sur le
// GPU propriétaire de l'écran) ; le jeu rend donc leur contenu dans un
// SubViewport, le relit (texture_get_data_async : quasi gratuit sur un iGPU, la
// VRAM est la RAM) et le passe ici. Un thread copie l'image dans un dumb buffer
// de l'autre GPU (RGBA → XRGB8888, rotation de l'écran comprise) puis page flip.
//
// Le driver KMS (patch Godot) garde la carte ouverte par logind et publie
// CYBERREALM_KMS_FOREIGN_SCREENS (« DP-1=card1:37 ») : même processus, le fd est
// utilisé tel quel, jamais fermé ici. Changement de VT : plus de DRM master, les
// images sont jetées ; au retour, le premier envoi refait le modeset.

#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>

#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <xf86drmMode.h>

class KmsForeignOutputs {
public:
	KmsForeignOutputs() = default;
	~KmsForeignOutputs();

	// Thread principal. Relit CYBERREALM_KMS_FOREIGN_SCREENS et
	// CYBERREALM_KMS_SCREEN_MODES, crée/retire les sorties, choisit leur mode.
	// Renvoie [{name, width, height, refresh}] (taille physique du mode).
	godot::Array sync();

	// Thread principal. Image RGBA8 serrée, dans le sens de lecture (taille
	// logique : largeur/hauteur échangées en portrait) ; `degrees` = orientation
	// de l'écran (0, 90, 270, 180 ; cf. secondary_screen_config.gd). Remplace
	// l'image en attente si la précédente n'est pas encore partie.
	bool present(const std::string &name, const godot::PackedByteArray &rgba, int width, int height, int degrees);

private:
	struct Buffer {
		uint32_t handle = 0;
		uint32_t fb = 0;
		uint32_t pitch = 0;
		uint64_t size = 0;
		uint8_t *map = nullptr;
	};
	struct Output {
		std::string name;
		std::string card;
		int fd = -1;
		uint32_t connector_id = 0;
		uint32_t crtc_id = 0;
		drmModeModeInfo mode = {};
		int width = 0; // mode
		int height = 0;
		double refresh = 0.0;
		// --- thread worker ---
		Buffer bufs[2];
		int buf_w = 0;
		int buf_h = 0;
		int front = -1;          // buffer affiché (-1 : aucun)
		bool needs_modeset = true;
		bool flip_pending = false;
		int64_t flip_since_ms = 0;
		// --- protégé par mutex ---
		bool removed = false;
		bool mode_changed = false;
		bool has_frame = false;
		std::vector<uint8_t> frame;
		int frame_w = 0;
		int frame_h = 0;
		int frame_deg = 0;
	};

	std::mutex mutex;
	std::condition_variable cv;
	std::vector<Output *> outputs;
	std::thread worker;
	bool stop = false;
	std::string applied_env; // FOREIGN_SCREENS + SCREEN_MODES au dernier sync

	void ensure_worker();
	void worker_loop();
	bool ensure_buffers(Output *o);
	void destroy_buffers(Output *o);
	void blit(Output *o, Buffer &dst, const std::vector<uint8_t> &src, int w, int h, int deg);
	void commit(Output *o, int back);
	static void page_flip_handler(int fd, unsigned int seq, unsigned int sec, unsigned int usec, void *data);
};

#endif

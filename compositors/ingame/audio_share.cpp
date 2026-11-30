#include "audio_share.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <pipewire/pipewire.h>
#include <pipewire/extensions/metadata.h>
#include <spa/param/audio/format-utils.h>
#include <spa/pod/builder.h>
#include <spa/utils/type.h>
#include <opus/opus.h>

#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <csignal>
#include <set>
#include <string>
#include <dirent.h>
#include <execinfo.h>
#include <unistd.h>

namespace godot {

// Durées / formats
static constexpr uint32_t AUDIO_RATE = 48000;
static constexpr uint32_t AUDIO_CHANNELS = 2;
static constexpr int OPUS_FRAME_SIZE = 960; // 20 ms à 48 kHz
static constexpr size_t RING_CAPACITY_FRAMES = AUDIO_RATE; // 1 s de buffer
// Débit OPUS stéréo : 160 kbps ≈ transparent (musique), ~20 Ko/s sur le LAN.
static constexpr int OPUS_BITRATE = 160000;
// Complexité max : meilleur ratio qualité/débit de l'encodeur (coût CPU ok).
static constexpr int OPUS_COMPLEXITY = 10;
// PLC : trames maximales régénérées pour combler un trou réseau (200 ms).
static constexpr int MAX_PLC_FRAMES = 10;
// Écart de séquence au-delà duquel on considère une resynchronisation
// (nouvelle session d'émission) plutôt qu'une rafale de pertes.
static constexpr int32_t SEQ_RESYNC_GAP = 1000;

static const struct pw_registry_events g_registry_events = {
	.version = PW_VERSION_REGISTRY_EVENTS,
	.global = AudioShare::registry_global_cb,
	.global_remove = AudioShare::registry_global_remove_cb,
};

// Un bind node en attente d'event info (pour lire client.id / node.name).
struct AudioShare::NodeBind {
	AudioShare *self;
	uint32_t id;
	struct spa_hook hook;
	struct pw_proxy *proxy;
};

// Un bind client en attente d'event info (pour lire application.process.id,
// fixé par le core depuis les credentials du socket → fiable pour tous).
struct AudioShare::ClientBind {
	AudioShare *self;
	uint32_t id;
	struct spa_hook hook;
	struct pw_proxy *proxy;
};

static const struct pw_node_events g_node_events = {
	.version = PW_VERSION_NODE_EVENTS,
	.info = AudioShare::node_info_cb,
};

static const struct pw_client_events g_client_events = {
	.version = PW_VERSION_CLIENT_EVENTS,
	.info = AudioShare::client_info_cb,
};

static const struct pw_metadata_events g_metadata_events = {
	.version = PW_VERSION_METADATA_EVENTS,
	.property = AudioShare::metadata_property_cb,
};

// Garde-fou : si WirePlumber ne peut pas relier une app à la sortie muette, il la remet sur la sortie par défaut et
// repose -1 ; on n'insiste pas au-delà.
static constexpr int MAX_TARGET_RELEASES = 2;

static void stream_state_changed_cb(void *user_data, enum pw_stream_state old_state,
		enum pw_stream_state state, const char *error);

// Handlers de signaux : imprime une backtrace (backtrace_symbols_fd est
// async-signal-safe) puis relance le signal (terminaison + core dump).
static void crash_signal_handler(int sig) {
	const char msg[] = "\nwaylandgodot: audio: SIGFAULT BACKTRACE\n";
	(void)!write(STDERR_FILENO, msg, sizeof(msg) - 1);
	void *frames[32];
	int n = backtrace(frames, 32);
	backtrace_symbols_fd(frames, n, STDERR_FILENO);
	signal(sig, SIG_DFL);
	raise(sig);
}

static void install_crash_backtrace() {
	struct sigaction sa = {};
	sa.sa_handler = crash_signal_handler;
	sigemptyset(&sa.sa_mask);
	sa.sa_flags = SA_RESETHAND;
	sigaction(SIGSEGV, &sa, nullptr);
	sigaction(SIGABRT, &sa, nullptr);
	sigaction(SIGBUS, &sa, nullptr);
	sigaction(SIGILL, &sa, nullptr);
}

static const struct pw_stream_events g_stream_events = {
	.version = PW_VERSION_STREAM_EVENTS,
	.destroy = nullptr,
	.state_changed = stream_state_changed_cb,
	.control_info = nullptr,
	.io_changed = nullptr,
	.param_changed = nullptr,
	.process = AudioShare::stream_process_cb,
	.drained = nullptr,
};

AudioShare::AudioShare() {}

AudioShare::~AudioShare() {
	stop();
	if (opus_encoder) {
		opus_encoder_destroy(static_cast<OpusEncoder *>(opus_encoder));
	}
	if (opus_decoder) {
		opus_decoder_destroy(static_cast<OpusDecoder *>(opus_decoder));
	}
	for (auto &kv : key_encoders) {
		opus_encoder_destroy(static_cast<OpusEncoder *>(kv.second.enc));
	}
	for (auto &kv : key_decoders) {
		opus_decoder_destroy(static_cast<OpusDecoder *>(kv.second.dec));
	}
}

bool AudioShare::is_active() const {
	return thread_loop != nullptr;
}

bool AudioShare::start() {
	if (thread_loop) {
		return true; // déjà actif
	}
	install_crash_backtrace();
	pw_init(nullptr, nullptr);
	tx_seq = 0;
	rx_last_seq.clear();

	thread_loop = pw_thread_loop_new("cyberrealm-audio-share", nullptr);
	if (!thread_loop) {
		UtilityFunctions::printerr("waylandgodot: audio: pw_thread_loop_new failed");
		return false;
	}
	context = pw_context_new(pw_thread_loop_get_loop((pw_thread_loop *)thread_loop), nullptr, 0);
	if (!context) {
		pw_thread_loop_destroy((pw_thread_loop *)thread_loop);
		thread_loop = nullptr;
		return false;
	}
	core = pw_context_connect((pw_context *)context, nullptr, 0);
	if (!core) {
		pw_context_destroy((pw_context *)context);
		context = nullptr;
		pw_thread_loop_destroy((pw_thread_loop *)thread_loop);
		thread_loop = nullptr;
		UtilityFunctions::printerr("waylandgodot: audio: pw_context_connect failed "
			"(no PipeWire session ?)");
		return false;
	}

	// Énumère les globals : on collecte tous les nodes audio avec leur PID
	// (application.process.id). Les streams de capture seront connectés aux
	// nodes des apps partagées (set_target_pids), pas au sink par défaut.
	registry = pw_core_get_registry((pw_core *)core, PW_VERSION_REGISTRY, 0);
	registry_hook = malloc(sizeof(struct spa_hook));
	pw_registry_add_listener((pw_registry *)registry,
			(struct spa_hook *)registry_hook, &g_registry_events, this);

	if (pw_thread_loop_start((pw_thread_loop *)thread_loop) < 0) {
		UtilityFunctions::printerr("waylandgodot: audio: pw_thread_loop_start failed");
		stop();
		return false;
	}
	UtilityFunctions::print("waylandgodot: audio: PipeWire capture started "
		"(shared windows audio, by PID) [build client-pid v3]");
	return true;
}

void AudioShare::stop() {
	if (thread_loop) {
		pw_thread_loop_stop((pw_thread_loop *)thread_loop);
	}
	if (spatial_sink_proxy) {
		pw_proxy_destroy((pw_proxy *)spatial_sink_proxy);
		spatial_sink_proxy = nullptr;
	}
	{
		std::lock_guard<std::mutex> lk(streams_mutex);
		for (AudioCaptureStream *s : streams) {
			if (s->stream) {
				pw_stream_destroy((pw_stream *)s->stream);
			}
			free(s->hook);
			delete s;
		}
		streams.clear();
	}
	if (metadata) {
		pw_proxy_destroy((pw_proxy *)metadata);
		metadata = nullptr;
	}
	free(metadata_hook);
	metadata_hook = nullptr;
	metadata_id = 0;
	node_targets.clear();
	follow_default.clear();
	released.clear();
	node_is_app.clear();
	meta_object.clear();
	native_routed.clear();
	user_moved.clear();
	if (registry) {
		pw_proxy_destroy((pw_proxy *)registry);
		registry = nullptr;
	}
	free(registry_hook);
	registry_hook = nullptr;
	for (auto &kv : pending_node_binds) {
		NodeBind *nb = kv.second;
		pw_proxy_destroy(nb->proxy);
		free(nb);
	}
	pending_node_binds.clear();
	// Binds clients : même traitement que les binds nodes. Ne pas les libérer
	// ici = map stale au redémarrage : bind_client_for_info saute le re-bind
	// (l'entrée y est encore) alors que le proxy a été détruit par la
	// déconnexion → plus jamais d'event info client → PID jamais résolu →
	// aucun stream créé au 2e partage.
	for (auto &kv : pending_client_binds) {
		ClientBind *cb = kv.second;
		pw_proxy_destroy(cb->proxy);
		free(cb);
	}
	pending_client_binds.clear();
	node_pids.clear();
	node_classes.clear();
	node_names.clear();
	links.clear();
	client_pids.clear();
	node_clients.clear();
	target_pids.clear();
	rx_last_seq.clear();
	if (core) {
		pw_core_disconnect((pw_core *)core);
		core = nullptr;
	}
	if (context) {
		pw_context_destroy((pw_context *)context);
		context = nullptr;
	}
	if (thread_loop) {
		pw_thread_loop_destroy((pw_thread_loop *)thread_loop);
		thread_loop = nullptr;
	}
	pw_deinit();
}

// ---------------------------------------------------------------------
// PipeWire callbacks
// ---------------------------------------------------------------------

void AudioShare::registry_global_cb(void *user_data, uint32_t id, uint32_t permissions,
		const char *type, uint32_t version, const struct ::spa_dict *props) {
	AudioShare *self = static_cast<AudioShare *>(user_data);
	self->on_registry_global(id, type, props);
	(void)permissions;
	(void)version;
}

void AudioShare::on_registry_global(uint32_t id, const char *type, const struct ::spa_dict *props) {
	if (type == nullptr) {
		return;
	}
	// Un node audio = une application en sortie (ou un sink/mic). Les props
	// GLOBALES du registry sont minimales : on bind le node pour lire ses props
	// complètes via l'event info (asynchrone → on_node_info).
	if (strcmp(type, PW_TYPE_INTERFACE_Node) == 0) {
		node_pids[id] = -1;
		bind_node_for_info(id);
	}
	// Liens : qui joue vers la sortie de spatialisation (routed_pids). Les props globales d'un lien portent ses
	// nœuds de sortie et d'entrée.
	if (strcmp(type, PW_TYPE_INTERFACE_Link) == 0 && props) {
		const char *o = spa_dict_lookup(props, "link.output.node");
		const char *i = spa_dict_lookup(props, "link.input.node");
		if (o && i) {
			links[id] = {(uint32_t)strtoul(o, nullptr, 10), (uint32_t)strtoul(i, nullptr, 10)};
		}
	}
	// Métadonnée « default » de WirePlumber : cibles des flux (voir release_spatial_targets).
	if (strcmp(type, PW_TYPE_INTERFACE_Metadata) == 0 && props && !metadata) {
		const char *name = spa_dict_lookup(props, "metadata.name");
		if (name && strcmp(name, "default") == 0) {
			metadata = pw_registry_bind((pw_registry *)registry, id, PW_TYPE_INTERFACE_Metadata,
					PW_VERSION_METADATA, 0);
			if (metadata) {
				metadata_id = id;
				metadata_hook = calloc(1, sizeof(struct spa_hook));
				pw_metadata_add_listener((pw_metadata *)metadata, (struct spa_hook *)metadata_hook,
						&g_metadata_events, this);
			}
		}
	}
	// Les clients : leur event info porte application.process.id (fixé par le
	// core, fiable). On les bind tous — c'est le chemin fiable pour retrouver
	// le PID d'un node externe (node → client.id → client → pid).
	if (strcmp(type, PW_TYPE_INTERFACE_Client) == 0) {
		client_pids[id] = -1;
		bind_client_for_info(id);
	}
}

void AudioShare::registry_global_remove_cb(void *user_data, uint32_t id) {
	AudioShare *self = static_cast<AudioShare *>(user_data);
	self->on_registry_global_remove(id);
}

void AudioShare::node_info_cb(void *user_data, const struct pw_node_info *info) {
	auto *nb = static_cast<NodeBind *>(user_data);
	if (nb) {
		nb->self->on_node_info(nb->id, info);
	}
}

void AudioShare::on_node_info(uint32_t id, const struct pw_node_info *info) {
	// L'event info initial peut arriver SANS props (délivrance incrémentale) :
	// on garde le bind vivant tant que les props complètes ne sont pas là.
	if (info != nullptr && info->props != nullptr) {
		const char *node_name = spa_dict_lookup(info->props, "node.name");
		const char *media_class = spa_dict_lookup(info->props, "media.class");
		// Les mises à jour suivantes d'un nœud n'apportent souvent qu'une partie des props : ne pas effacer ce qui
		// est déjà connu.
		if (media_class) {
			node_classes[id] = media_class;
		}
		if (node_name) {
			node_names[id] = node_name;
		}
		const char *target_object = spa_dict_lookup(info->props, "target.object");
		if (target_object) {
			node_targets[id] = target_object;
		}
		// Le PID direct (application.process.id) n'est PAS fiable pour les
		// apps externes (absentes de haruna/cava). On lit client.id puis on
		// résout via le client (→ application.process.id du client).
		const char *client_id_s = spa_dict_lookup(info->props, "client.id");
		uint32_t client_id = 0;
		if (client_id_s && *client_id_s) {
			client_id = (uint32_t)strtoul(client_id_s, nullptr, 10);
			node_clients[id] = client_id;
		} else {
			// Mise à jour partielle (sans client.id) : on garde le client déjà connu.
			auto known = node_clients.find(id);
			if (known != node_clients.end()) {
				client_id = known->second;
			}
		}
		int pid = -1;
		if (client_id > 0) {
			auto it = client_pids.find(client_id);
			if (it != client_pids.end()) {
				pid = it->second;
			}
		} else {
			const char *proc_id = spa_dict_lookup(info->props, "application.process.id");
			pid = (proc_id && *proc_id) ? (int)strtol(proc_id, nullptr, 10) : -1;
		}
		// Un PID déjà résolu n'est jamais remplacé par -1 (mise à jour partielle des props).
		auto prev = node_pids.find(id);
		if (pid <= 0 && prev != node_pids.end() && prev->second > 0) {
			pid = prev->second;
		}
		node_pids[id] = pid;
		if (pid > 0) {
			UtilityFunctions::print("waylandgodot: audio: node ", id, " (",
				node_name ? node_name : "?", ") → pid ", pid);
		} else {
			UtilityFunctions::print("waylandgodot: audio: node ", id, " (",
				node_name ? node_name : "?", ") client ", client_id,
				" — client pid unknown for now");
		}
		// IMPORTANT : on ne détruit PAS nb->proxy / ne free PAS nb ici. Cette
		// callback info est dispatchée SUR la liste de listeners de ce proxy ;
		// la détruire ou la libérer pendant l'itération = use-after-free du hook
		// (crash juste après le connect). Le bind reste en vie, libéré par
		// on_registry_global_remove ou stop().
		apply_targets();
		release_spatial_targets();
		route_native_streams();
	}
}

void AudioShare::client_info_cb(void *user_data, const struct pw_client_info *info) {
	auto *cb = static_cast<ClientBind *>(user_data);
	if (cb) {
		cb->self->on_client_info(cb->id, info);
	}
}

void AudioShare::on_client_info(uint32_t id, const struct pw_client_info *info) {
	if (info == nullptr) {
		return;
	}
	if (info->props != nullptr) {
		const char *proc_id = spa_dict_lookup(info->props, "application.process.id");
		int pid = (proc_id && *proc_id) ? (int)strtol(proc_id, nullptr, 10) : -1;
		client_pids[id] = pid;
		UtilityFunctions::print("waylandgodot: audio: client ", id, " → pid ", pid);
		// Re-résout les nodes appartenant à ce client et retente le ciblage.
		apply_targets();
		route_native_streams();
	}
	// Le bind client reste en vie (libéré par on_registry_global_remove ou
	// stop()) : le libérer ici = use-after-free (voir on_node_info).
}

void AudioShare::bind_client_for_info(uint32_t id) {
	if (pending_client_binds.find(id) != pending_client_binds.end()) {
		return; // déjà en cours
	}
	struct pw_proxy *proxy = static_cast<struct pw_proxy *>(pw_registry_bind(
			(pw_registry *)registry, id, PW_TYPE_INTERFACE_Client, PW_VERSION_CLIENT,
			sizeof(void *)));
	if (!proxy) {
		return;
	}
	auto *cb = new ClientBind();
	cb->self = this;
	cb->id = id;
	cb->proxy = proxy;
	pw_proxy_add_object_listener(proxy, &cb->hook, &g_client_events, cb);
	pending_client_binds[id] = cb;
}

void AudioShare::bind_node_for_info(uint32_t id) {
	if (pending_node_binds.find(id) != pending_node_binds.end()) {
		return; // déjà en cours
	}
	struct pw_proxy *proxy = static_cast<struct pw_proxy *>(pw_registry_bind(
			(pw_registry *)registry, id, PW_TYPE_INTERFACE_Node, PW_VERSION_NODE,
			sizeof(void *)));
	if (!proxy) {
		return;
	}
	auto *nb = new NodeBind();
	nb->self = this;
	nb->id = id;
	nb->proxy = proxy;
	pw_proxy_add_object_listener(proxy, &nb->hook, &g_node_events, nb);
	pending_node_binds[id] = nb;
}

void AudioShare::on_registry_global_remove(uint32_t id) {
	node_pids.erase(id);
	node_classes.erase(id);
	node_names.erase(id);
	links.erase(id);
	node_clients.erase(id);
	node_targets.erase(id);
	follow_default.erase(id);
	released.erase(id);
	node_is_app.erase(id);
	meta_object.erase(id);
	native_routed.erase(id);
	user_moved.erase(id);
	if (metadata && id == metadata_id) {
		pw_proxy_destroy((pw_proxy *)metadata);
		metadata = nullptr;
		free(metadata_hook);
		metadata_hook = nullptr;
		metadata_id = 0;
	}
	auto it = pending_node_binds.find(id);
	if (it != pending_node_binds.end()) {
		NodeBind *nb = it->second;
		pending_node_binds.erase(it);
		pw_proxy_destroy(nb->proxy);
		free(nb);
	}
	// Client supprimé : oublie son pid et les nodes qui en dépendaient.
	auto cit = pending_client_binds.find(id);
	if (cit != pending_client_binds.end()) {
		ClientBind *cb = cit->second;
		pending_client_binds.erase(cit);
		pw_proxy_destroy(cb->proxy);
		free(cb);
	}
	auto pit = client_pids.find(id);
	if (pit != client_pids.end()) {
		client_pids.erase(pit);
		for (auto it3 = node_clients.begin(); it3 != node_clients.end();) {
			if (it3->second == id) {
				it3 = node_clients.erase(it3);
			} else {
				++it3;
			}
		}
	}
	// Si on capturait ce node (app fermée), on détruit son stream.
	std::lock_guard<std::mutex> lk(streams_mutex);
	AudioCaptureStream *s = find_stream_for_node(id);
	if (s) {
		for (auto it2 = streams.begin(); it2 != streams.end(); ++it2) {
			if (*it2 == s) {
				streams.erase(it2);
				break;
			}
		}
		pw_stream_destroy((pw_stream *)s->stream);
		free(s->hook);
		delete s;
	}
}

// ---------------------------------------------------------------------
// Ciblage par PID des fenêtres partagées
// ---------------------------------------------------------------------

void AudioShare::set_target_pids(const std::vector<int> &pids) {
	if (!thread_loop) {
		return;
	}
	// Sous pw_thread_loop_lock, les callbacks PW (registry, process) sont
	// suspendus : la réconciliation est atomique et ne court contre rien.
	pw_thread_loop_lock((pw_thread_loop *)thread_loop);
	target_pids = pids;
	apply_targets();
	pw_thread_loop_unlock((pw_thread_loop *)thread_loop);
}

AudioCaptureStream *AudioShare::find_stream_for_pid(int pid) const {
	for (AudioCaptureStream *s : streams) {
		if (s->pid == pid) {
			return s;
		}
	}
	return nullptr;
}

AudioCaptureStream *AudioShare::find_stream_for_node(uint32_t node_id) const {
	for (AudioCaptureStream *s : streams) {
		if (s->node_id == node_id) {
			return s;
		}
	}
	return nullptr;
}

void AudioShare::apply_targets() {
	// streams_mutex est détenu tout du long : find_stream_for_* /
	// create_stream_for / les frees supposent le verrou pris (poll_opus_packet
	// du thread du jeu itère le même vecteur sous ce mutex).
	std::lock_guard<std::mutex> lk(streams_mutex);
	// 1. On détruit les streams dont le PID n'est plus ciblé.
	for (auto it = streams.begin(); it != streams.end();) {
		AudioCaptureStream *s = *it;
		bool wanted = false;
		for (int pid : target_pids) {
			if (pid == s->pid) {
				wanted = true;
				break;
			}
		}
		if (wanted) {
			++it;
			continue;
		}
		it = streams.erase(it);
		pw_stream_destroy((pw_stream *)s->stream);
		free(s->hook);
		delete s;
	}
	// 2. On connecte un stream pour chaque flux de SORTIE (Stream/Output/Audio) des PID ciblés : une app peut en
	// avoir plusieurs (Vesktop : sons de l'interface vers la sortie par défaut, voix vers la sortie choisie dans
	// Discord) ; drain_pcm distingue ensuite ceux qui vont vers la sortie de spatialisation. Le nœud de capture
	// d'une app qui enregistre aussi (micro, visio) n'est pas écouté ; à défaut de flux de sortie, le premier nœud.
	for (int pid : target_pids) {
		uint32_t fallback = 0;
		bool has_output = false;
		for (const auto &kv : node_pids) {
			if (kv.second != pid) {
				continue;
			}
			auto c = node_classes.find(kv.first);
			if (c != node_classes.end() && c->second == "Stream/Output/Audio") {
				has_output = true;
				if (find_stream_for_node(kv.first) == nullptr) {
					create_stream_for(kv.first, pid);
				}
			} else if (fallback == 0) {
				fallback = kv.first;
			}
		}
		if (!has_output && fallback != 0 && find_stream_for_pid(pid) == nullptr) {
			create_stream_for(fallback, pid);
		}
	}
}

void AudioShare::create_stream_for(uint32_t node_id, int pid) {
	auto *s = new AudioCaptureStream();
	s->pid = pid;
	s->node_id = node_id;
	s->ring.resize(RING_CAPACITY_FRAMES * AUDIO_CHANNELS);

	s->stream = pw_stream_new((pw_core *)core, "cyberrealm-audio-share", nullptr);
	if (!s->stream) {
		UtilityFunctions::printerr("waylandgodot: audio: pw_stream_new failed (pid ", pid, ")");
		delete s;
		return;
	}
	s->hook = malloc(sizeof(struct spa_hook));
	pw_stream_add_listener((pw_stream *)s->stream, (struct spa_hook *)s->hook,
			&g_stream_events, s);

	uint8_t data[1024];
	struct spa_pod_builder b = SPA_POD_BUILDER_INIT(data, sizeof(data));
	struct spa_pod_frame f;
	spa_pod_builder_push_object(&b, &f, SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat);
	spa_pod_builder_add(&b,
		SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_audio),
		SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
		SPA_FORMAT_AUDIO_format, SPA_POD_Id(SPA_AUDIO_FORMAT_F32),
		SPA_FORMAT_AUDIO_rate, SPA_POD_Int((int)AUDIO_RATE),
		SPA_FORMAT_AUDIO_channels, SPA_POD_Int((int)AUDIO_CHANNELS),
		0);
	const struct spa_pod *params[1];
	params[0] = static_cast<const struct spa_pod *>(spa_pod_builder_pop(&b, &f));

	// INPUT branché sur le node de l'application ciblée (ses ports de sortie,
	// "monitor de l'app") : même mécanisme que pour le monitor d'un sink.
	// AUTOCONNECT laisse WirePlumber créer le lien node → notre stream. Le
	// lien app → sink par défaut n'est PAS touché (l'audio local continue de
	// sortir normalement ; on ne fait qu'ajouter une prise de capture).
	if (pw_stream_connect((pw_stream *)s->stream, PW_DIRECTION_INPUT, node_id,
			PW_STREAM_FLAG_AUTOCONNECT, params, 1) < 0) {
		UtilityFunctions::printerr("waylandgodot: audio: pw_stream_connect failed (node ",
			node_id, ", pid ", pid, ")");
		pw_stream_destroy((pw_stream *)s->stream);
		free(s->hook);
		delete s;
		return;
	}
	UtilityFunctions::print("waylandgodot: audio: capture connected to node ", node_id,
		" (pid ", pid, ")");
	// L'appelant (apply_targets) détient déjà streams_mutex.
	streams.push_back(s);
}

// Limiteur doux (soft-knee) : linéaire sous le seuil, saturation tanh
// au-dessus, sortie toujours dans [-1, +1]. Le mélange de plusieurs apps peut
// dépasser 0 dBFS ; un clamp dur crée une distorsion harmonique âpre (signal
// « saturé »), le knee doux comprime les crêtes de façon quasi inaudible.
// Continuité C0 et C1 au seuil : y = s·(k + (1-k)·tanh((|v|-k)/(1-k))).
static constexpr float LIMIT_KNEE = 0.7f;

static float limit_sample(float v) {
	float a = std::fabs(v);
	if (a <= LIMIT_KNEE) {
		return v;
	}
	const float s = v > 0.0f ? 1.0f : -1.0f;
	return s * (LIMIT_KNEE +
			(1.0f - LIMIT_KNEE) * std::tanh((a - LIMIT_KNEE) / (1.0f - LIMIT_KNEE)));
}

// Défini dans le .cpp (où stream.h est inclus) : callback libre, le type réel
// enum pw_stream_state est disponible ici.
static void stream_state_changed_cb(void *user_data, enum pw_stream_state old_state,
		enum pw_stream_state state, const char *error) {
	auto *s = static_cast<AudioCaptureStream *>(user_data);
	UtilityFunctions::print("waylandgodot: audio: stream ",
		s ? (s->node_id) : 0, " (pid ", s ? s->pid : -1, ") state ",
		(int)old_state, " → ", (int)state, error && *error ? " err: " : "", error ? error : "");
}

void AudioShare::stream_process_cb(void *user_data) {
	auto *s = static_cast<AudioCaptureStream *>(user_data);
	if (!s || !s->stream) {
		return;
	}
	struct pw_buffer *b = pw_stream_dequeue_buffer((pw_stream *)s->stream);
	if (!b || !b->buffer) {
		return;
	}
	struct spa_data *d = &b->buffer->datas[0];
	// d->chunk peut être null au premier appel (négociation pas finie) : le
	// vérifier AVANT d'accéder à chunk->size, sinon segfault.
	if (d == nullptr || d->chunk == nullptr || d->chunk->size == 0) {
		pw_stream_queue_buffer((pw_stream *)s->stream, b);
		return;
	}
	uint8_t *data = static_cast<uint8_t *>(d->data);
	if (data == nullptr) {
		pw_stream_queue_buffer((pw_stream *)s->stream, b);
		return;
	}
	uint32_t stride = d->chunk->stride > 0
		? (uint32_t)d->chunk->stride
		: AUDIO_CHANNELS * sizeof(float);
	uint32_t bytes = d->chunk->size;
	if (stride == 0) {
		pw_stream_queue_buffer((pw_stream *)s->stream, b);
		return;
	}
	uint32_t n_frames = bytes / stride;

	std::lock_guard<std::mutex> lk(s->ring_mutex);
	for (uint32_t i = 0; i < n_frames; i++) {
		float *frame = reinterpret_cast<float *>(data + (size_t)i * stride);
		float l = limit_sample(frame[0]);
		float r = limit_sample(frame[1]);
		if (s->ring_count < RING_CAPACITY_FRAMES) {
			size_t tail = (s->ring_head + s->ring_count) % RING_CAPACITY_FRAMES;
			s->ring[tail * AUDIO_CHANNELS + 0] = l;
			s->ring[tail * AUDIO_CHANNELS + 1] = r;
			s->ring_count++;
		} else {
			// Buffer plein : on écrase la plus ancienne (live, la fraîcheur prime).
			size_t tail = (s->ring_head + s->ring_count) % RING_CAPACITY_FRAMES;
			s->ring[tail * AUDIO_CHANNELS + 0] = l;
			s->ring[tail * AUDIO_CHANNELS + 1] = r;
			s->ring_head = (s->ring_head + 1) % RING_CAPACITY_FRAMES;
		}
	}
	pw_stream_queue_buffer((pw_stream *)s->stream, b);
}

// ---------------------------------------------------------------------
// OPUS encode / decode
// ---------------------------------------------------------------------

bool AudioShare::poll_opus_packet(PackedByteArray &r_out) {
	if (!thread_loop) {
		return false;
	}
	if (!opus_encoder) {
		int error = 0;
		opus_encoder = opus_encoder_create(AUDIO_RATE, AUDIO_CHANNELS,
				OPUS_APPLICATION_AUDIO, &error);
		if (error != OPUS_OK || !opus_encoder) {
			opus_encoder = nullptr;
			return false;
		}
		opus_encoder_ctl(static_cast<OpusEncoder *>(opus_encoder),
				OPUS_SET_BITRATE(OPUS_BITRATE));
		opus_encoder_ctl(static_cast<OpusEncoder *>(opus_encoder),
				OPUS_SET_COMPLEXITY(OPUS_COMPLEXITY));
	}
	// Mélange : somme des rings de tous les streams actifs, clampé. Un stream
	// qui n'a pas encore 20 ms (démarrage) est compté comme silence.
	std::vector<float> frames(OPUS_FRAME_SIZE * AUDIO_CHANNELS, 0.0f);
	bool have_any = false;
	bool have_data = false;
	{
		std::lock_guard<std::mutex> lk(streams_mutex);
		for (AudioCaptureStream *s : streams) {
			have_any = true;
			std::lock_guard<std::mutex> rlk(s->ring_mutex);
			if (s->ring_count < (size_t)OPUS_FRAME_SIZE) {
				continue;
			}
			have_data = true;
			for (int i = 0; i < OPUS_FRAME_SIZE; i++) {
				size_t src = (s->ring_head + (size_t)i) % RING_CAPACITY_FRAMES;
				frames[i * AUDIO_CHANNELS + 0] += s->ring[src * AUDIO_CHANNELS + 0];
				frames[i * AUDIO_CHANNELS + 1] += s->ring[src * AUDIO_CHANNELS + 1];
			}
			s->ring_head = (s->ring_head + OPUS_FRAME_SIZE) % RING_CAPACITY_FRAMES;
			s->ring_count -= OPUS_FRAME_SIZE;
		}
	}
	if (!have_any || !have_data) {
		return false;
	}
	for (float &v : frames) {
		v = limit_sample(v);
	}

	// Paquet émis = [seq u32 LE][payload OPUS] : la séquence permet au
	// récepteur de détecter les pertes (canal non fiable) et d'appliquer la
	// concealment OPUS au lieu de laisser un trou sec de 20 ms par paquet.
	uint8_t packet[4 + 1500];
	packet[0] = (uint8_t)(tx_seq & 0xFF);
	packet[1] = (uint8_t)((tx_seq >> 8) & 0xFF);
	packet[2] = (uint8_t)((tx_seq >> 16) & 0xFF);
	packet[3] = (uint8_t)((tx_seq >> 24) & 0xFF);
	tx_seq++;
	int written = opus_encode_float(static_cast<OpusEncoder *>(opus_encoder),
			frames.data(), OPUS_FRAME_SIZE, packet + 4, (opus_int32)(sizeof(packet) - 4));
	if (written < 0) {
		return false;
	}
	r_out.resize(4 + written);
	memcpy(r_out.ptrw(), packet, (size_t)(4 + written));
	return true;
}

PackedByteArray AudioShare::decode_opus_packet(const PackedByteArray &p_in, int p_sender) {
	PackedByteArray out;
	if (p_in.size() < 5) { // 4 octets de seq + au moins 1 octet d'OPUS
		return out;
	}
	if (!opus_decoder) {
		int error = 0;
		opus_decoder = opus_decoder_create(AUDIO_RATE, AUDIO_CHANNELS, &error);
		if (error != OPUS_OK || !opus_decoder) {
			opus_decoder = nullptr;
			return out;
		}
	}
	const uint8_t *in = reinterpret_cast<const uint8_t *>(p_in.ptr()) + 4;
	const opus_int32 in_len = (opus_int32)p_in.size() - 4;
	const uint32_t seq = (uint32_t)p_in[0] | ((uint32_t)p_in[1] << 8)
		| ((uint32_t)p_in[2] << 16) | ((uint32_t)p_in[3] << 24);

	// Détection des pertes par émetteur (plusieurs peers peuvent partager en
	// même temps). Différence wrap-aware : > 1 = pertes à combler par PLC ;
	// ≤ 0 ou écart énorme = doublon ou nouvelle session → resynchronisation.
	uint32_t last = 0;
	bool first = true;
	auto it = rx_last_seq.find(p_sender);
	if (it != rx_last_seq.end()) {
		last = it->second;
		first = false;
	}
	const int32_t diff = (int32_t)(seq - last);
	int concealed = 0;
	if (!first && diff > 1 && diff < SEQ_RESYNC_GAP) {
		concealed = diff - 1;
		if (concealed > MAX_PLC_FRAMES) {
			concealed = MAX_PLC_FRAMES;
		}
	}
	rx_last_seq[p_sender] = seq;

	std::vector<opus_int16> pcm((size_t)(concealed + 1) * OPUS_FRAME_SIZE * AUDIO_CHANNELS);
	// PLC : le décodeur régénère une continuation plausible du signal
	// (décroissance vers silence), bien plus douce qu'un trou numérique.
	for (int i = 0; i < concealed; i++) {
		int d = opus_decode(static_cast<OpusDecoder *>(opus_decoder), nullptr, 0,
				pcm.data() + (size_t)i * OPUS_FRAME_SIZE * AUDIO_CHANNELS,
				OPUS_FRAME_SIZE, 0);
		if (d < 0) {
			concealed = i;
			break;
		}
	}
	int decoded = opus_decode(static_cast<OpusDecoder *>(opus_decoder), in, in_len,
			pcm.data() + (size_t)concealed * OPUS_FRAME_SIZE * AUDIO_CHANNELS,
			OPUS_FRAME_SIZE, 0);
	if (decoded < 0) {
		if (concealed == 0) {
			return out;
		}
		decoded = 0; // on garde quand même la PLC produite
	}
	const size_t frames_out = (size_t)concealed * OPUS_FRAME_SIZE + (size_t)decoded;
	out.resize((int)(frames_out * AUDIO_CHANNELS * sizeof(int16_t)));
	memcpy(out.ptrw(), pcm.data(), frames_out * AUDIO_CHANNELS * sizeof(int16_t));
	return out;
}

// ---------------------------------------------------------------------
// Son par fenêtre
// ---------------------------------------------------------------------

bool AudioShare::set_spatial_sink(bool on, const String &name) {
	if (on && !thread_loop && !start()) {
		return false;
	}
	if (!thread_loop) {
		return !on;
	}
	pw_thread_loop_lock((pw_thread_loop *)thread_loop);
	bool ok = true;
	if (on && !spatial_sink_proxy) {
		CharString n = name.utf8();
		pw_properties *p = pw_properties_new(
			"factory.name", "support.null-audio-sink",
			"node.name", n.get_data(),
			"node.description", "CyberRealm spatial audio",
			"media.class", "Audio/Sink",
			"audio.channels", "2",
			"audio.position", "FL,FR",
			"object.linger", "false",
			// Jamais choisie comme sortie par défaut d'une app qui ne la demande pas.
			"priority.session", "0",
			"priority.driver", "0",
			nullptr);
		spatial_sink_proxy = pw_core_create_object((pw_core *)core, "adapter", PW_TYPE_INTERFACE_Node,
			PW_VERSION_NODE, &p->dict, 0);
		pw_properties_free(p);
		ok = spatial_sink_proxy != nullptr;
		UtilityFunctions::print("waylandgodot: audio: spatial sink ", name, ok ? " created" : " creation FAILED");
		spatial_sink_name = n.get_data();
		released.clear();
		release_spatial_targets();
		route_native_streams();
	} else if (!on && spatial_sink_proxy) {
		unroute_native_streams();
		pw_proxy_destroy((pw_proxy *)spatial_sink_proxy);
		spatial_sink_proxy = nullptr;
		UtilityFunctions::print("waylandgodot: audio: spatial sink removed");
	}
	pw_thread_loop_unlock((pw_thread_loop *)thread_loop);
	return ok;
}

int AudioShare::metadata_property_cb(void *user_data, uint32_t subject, const char *key, const char *type,
		const char *value) {
	static_cast<AudioShare *>(user_data)->on_metadata_property(subject, key, value);
	return 0;
}

void AudioShare::on_metadata_property(uint32_t subject, const char *key, const char *value) {
	uint8_t bit = 0;
	if (key == nullptr) {
		follow_default.erase(subject); // toutes les clés du sujet effacées
		meta_object.erase(subject);
		return;
	}
	if (strcmp(key, "target.object") == 0) {
		if (value) {
			meta_object[subject] = value;
		} else {
			meta_object.erase(subject);
		}
		// Un flux que nous avions dirigé reçoit une autre cible : choix de l'utilisateur, on ne le reprend plus.
		if (value && native_routed.count(subject) && value != spatial_sink_name) {
			user_moved.insert(subject);
		}
	}
	if (strcmp(key, "target.node") == 0) {
		bit = 1;
	} else if (strcmp(key, "target.object") == 0) {
		bit = 2;
	} else {
		return;
	}
	if (value && strcmp(value, "-1") == 0) {
		follow_default[subject] |= bit;
	} else {
		auto it = follow_default.find(subject);
		if (it != follow_default.end() && (it->second &= ~bit) == 0) {
			follow_default.erase(it);
		}
	}
	release_spatial_targets();
}

// Thread de la boucle PW (callbacks) ou sous son lock (set_spatial_sink).
void AudioShare::release_spatial_targets() {
	if (!metadata || !spatial_sink_proxy || spatial_sink_name.empty()) {
		return;
	}
	std::vector<std::pair<uint32_t, uint8_t>> todo;
	for (const auto &kv : follow_default) {
		auto t = node_targets.find(kv.first);
		auto c = node_classes.find(kv.first);
		if (t == node_targets.end() || t->second != spatial_sink_name
				|| c == node_classes.end() || c->second != "Stream/Output/Audio") {
			continue;
		}
		int &n = released[kv.first];
		if (n >= MAX_TARGET_RELEASES) {
			continue;
		}
		n++;
		todo.push_back(kv);
	}
	for (const auto &kv : todo) {
		follow_default.erase(kv.first);
		if (kv.second & 1) {
			pw_metadata_set_property((pw_metadata *)metadata, kv.first, "target.node", nullptr, nullptr);
		}
		if (kv.second & 2) {
			pw_metadata_set_property((pw_metadata *)metadata, kv.first, "target.object", nullptr, nullptr);
		}
		auto nm = node_names.find(kv.first);
		UtilityFunctions::print("waylandgodot: audio: node ", kv.first, " (",
			nm != node_names.end() ? nm->second.c_str() : "?", ") back to ", spatial_sink_name.c_str());
	}
}

int AudioShare::resolve_node_pid(uint32_t id) const {
	auto p = node_pids.find(id);
	if (p != node_pids.end() && p->second > 0) {
		return p->second;
	}
	// Client résolu après la dernière info du nœud.
	auto c = node_clients.find(id);
	if (c != node_clients.end()) {
		auto cp = client_pids.find(c->second);
		if (cp != client_pids.end()) {
			return cp->second;
		}
	}
	return -1;
}

// Environnement de `pid` (au lancement) : contient-il exactement `want` ?
static bool proc_env_has(int pid, const std::string &want) {
	char path[64];
	snprintf(path, sizeof(path), "/proc/%d/environ", pid);
	FILE *f = fopen(path, "rb");
	if (!f) {
		return false;
	}
	std::string env;
	char buf[4096];
	size_t n;
	while ((n = fread(buf, 1, sizeof(buf), f)) > 0) {
		env.append(buf, n);
	}
	fclose(f);
	size_t pos = 0;
	while (pos < env.size()) {
		size_t end = env.find('\0', pos);
		if (end == std::string::npos) {
			end = env.size();
		}
		if (env.compare(pos, end - pos, want) == 0) {
			return true;
		}
		pos = end + 1;
	}
	return false;
}

// Ligne NSpid de /proc/<pid>/status : PID dans chaque espace de noms, de la machine au plus profond.
static std::vector<int> proc_nspids(int pid) {
	std::vector<int> out;
	char path[64];
	snprintf(path, sizeof(path), "/proc/%d/status", pid);
	FILE *f = fopen(path, "r");
	if (!f) {
		return out;
	}
	char line[512];
	while (fgets(line, sizeof(line), f)) {
		if (strncmp(line, "NSpid:", 6) == 0) {
			char *p = line + 6;
			char *e = nullptr;
			for (long v = strtol(p, &e, 10); e != p; v = strtol(p, &e, 10)) {
				out.push_back((int)v);
				p = e;
			}
			break;
		}
	}
	fclose(f);
	return out;
}

static int proc_ppid(int pid) {
	char path[64];
	snprintf(path, sizeof(path), "/proc/%d/status", pid);
	FILE *f = fopen(path, "r");
	if (!f) {
		return -1;
	}
	char line[256];
	int ppid = -1;
	while (fgets(line, sizeof(line), f)) {
		if (strncmp(line, "PPid:", 5) == 0) {
			ppid = (int)strtol(line + 5, nullptr, 10);
			break;
		}
	}
	fclose(f);
	return ppid;
}

// Processus (PID de la machine) lancé par le jeu : lui ou un de ses ancêtres porte PULSE_SINK=<sortie>
// (launch_app, cyberrealm-launch). Les ancêtres comptent : un lanceur peut nettoyer l'environnement de l'app
// (Vesktop : zypak-wrapper le retire de vesktop.bin, startvesktop l'a encore). On s'arrête au jeu lui-même (il
// ne l'a pas, seuls ses enfants le reçoivent) ; pipewire-pulse non plus (ses flux ont déjà leur cible).
static bool host_pid_is_game_app(int host_pid, const std::string &want) {
	const int game = getpid();
	int p = host_pid;
	for (int depth = 0; depth < 8 && p > 1 && p != game; depth++) {
		if (proc_env_has(p, want)) {
			return true;
		}
		p = proc_ppid(p);
	}
	return false;
}

// `pid` est celui que PipeWire a reçu : pour une app Flatpak, son PID DANS le bac à sable (Vesktop : 192). On
// essaie le PID tel quel (app de la machine), puis chaque processus de la machine dont le PID le plus profond
// (dernière valeur de NSpid) vaut `pid` (chaque bac à sable a le sien : l'un d'eux suffit).
bool AudioShare::is_game_app_pid(int pid) const {
	if (pid <= 0 || pid == getpid() || spatial_sink_name.empty()) {
		return false;
	}
	const std::string want = "PULSE_SINK=" + spatial_sink_name;
	std::vector<int> own = proc_nspids(pid);
	if (own.size() == 1 && host_pid_is_game_app(pid, want)) {
		return true; // processus de la machine (pas dans un autre espace de noms)
	}
	DIR *d = opendir("/proc");
	if (!d) {
		return false;
	}
	bool found = false;
	while (struct dirent *e = readdir(d)) {
		if (!isdigit((unsigned char)e->d_name[0])) {
			continue;
		}
		const int host = atoi(e->d_name);
		if (host == pid) {
			continue;
		}
		std::vector<int> ns = proc_nspids(host);
		if (ns.size() > 1 && ns.back() == pid && host_pid_is_game_app(host, want)) {
			found = true;
			break;
		}
	}
	closedir(d);
	return found;
}

// Thread de la boucle PW (callbacks) ou sous son lock (set_spatial_sink).
void AudioShare::route_native_streams() {
	if (!metadata || !spatial_sink_proxy || spatial_sink_name.empty()) {
		return;
	}
	std::vector<uint32_t> todo;
	for (const auto &kv : node_classes) {
		const uint32_t id = kv.first;
		auto pt = node_targets.find(id);
		if (kv.second != "Stream/Output/Audio" || native_routed.count(id) || user_moved.count(id)
				|| (pt != node_targets.end() && pt->second == spatial_sink_name)) {
			continue; // déjà fait, choix de l'utilisateur, ou déjà dirigé vers nous dans ses props (PULSE_SINK)
		}
		// Cible explicite vers une autre sortie dans les props : redirigée quand même si l'app vient du jeu (la
		// cible de la métadonnée l'emporte, et s'efface quand la sortie disparaît). Electron (Vesktop) désigne la
		// sortie par défaut par son nom au lieu de laisser faire PULSE_SINK.
		auto a = node_is_app.find(id);
		if (a == node_is_app.end()) {
			const int pid = resolve_node_pid(id);
			if (pid <= 0) {
				continue; // PID pas encore connu : réessayé à la prochaine info nœud/client
			}
			a = node_is_app.emplace(id, is_game_app_pid(pid)).first;
		}
		if (a->second) {
			todo.push_back(id);
		}
	}
	for (uint32_t id : todo) {
		native_routed.insert(id);
		// « Suivre la sortie par défaut » (-1) posé par WirePlumber quand la sortie a disparu : l'effacer.
		auto fd = follow_default.find(id);
		if (fd != follow_default.end() && (fd->second & 1)) {
			pw_metadata_set_property((pw_metadata *)metadata, id, "target.node", nullptr, nullptr);
		}
		// Par nom (pas par object.serial) : WirePlumber relie au nœud de ce nom, et ne mémorise pas la cible
		// (son hook de sauvegarde ne résout que les serials) → rien de « cyberrealm-spatial » dans son état.
		pw_metadata_set_property((pw_metadata *)metadata, id, "target.object", "Spa:String",
				spatial_sink_name.c_str());
		auto nm = node_names.find(id);
		UtilityFunctions::print("waylandgodot: audio: native node ", id, " (",
			nm != node_names.end() ? nm->second.c_str() : "?", ") -> ", spatial_sink_name.c_str());
	}
}

// Sous le lock de la boucle (set_spatial_sink), avant de détruire la sortie.
void AudioShare::unroute_native_streams() {
	if (metadata) {
		for (uint32_t id : native_routed) {
			if (user_moved.count(id)) {
				continue;
			}
			auto m = meta_object.find(id);
			if (m == meta_object.end() || m->second == spatial_sink_name) {
				pw_metadata_set_property((pw_metadata *)metadata, id, "target.object", nullptr, nullptr);
			}
		}
	}
	// Recréée plus tard : on repose la cible des flux non déplacés par l'utilisateur.
	native_routed.clear();
}

PackedInt32Array AudioShare::audio_pids() {
	PackedInt32Array out;
	if (!thread_loop) {
		return out;
	}
	pw_thread_loop_lock((pw_thread_loop *)thread_loop);
	for (const auto &kv : node_pids) {
		if (kv.second <= 0) {
			continue;
		}
		auto c = node_classes.find(kv.first);
		if (c != node_classes.end() && c->second == "Stream/Output/Audio" && !out.has(kv.second)) {
			out.push_back(kv.second);
		}
	}
	pw_thread_loop_unlock((pw_thread_loop *)thread_loop);
	return out;
}

PackedInt32Array AudioShare::routed_pids(const String &sink_name) {
	PackedInt32Array out;
	if (!thread_loop) {
		return out;
	}
	std::string want = sink_name.utf8().get_data();
	pw_thread_loop_lock((pw_thread_loop *)thread_loop);
	for (const auto &l : links) {
		auto in_name = node_names.find(l.second.second);
		if (in_name == node_names.end() || in_name->second != want) {
			continue;
		}
		auto pid = node_pids.find(l.second.first);
		if (pid != node_pids.end() && pid->second > 0 && !out.has(pid->second)) {
			out.push_back(pid->second);
		}
	}
	pw_thread_loop_unlock((pw_thread_loop *)thread_loop);
	return out;
}

// Ajoute `frames` au PCM de `pid` dans `dict` (mélange sur la plus grande longueur, l'autre complétée de silence).
static void mix_into(Dictionary &dict, int pid, const PackedVector2Array &frames) {
	if (!dict.has(pid)) {
		dict[pid] = frames;
		return;
	}
	PackedVector2Array prev = dict[pid];
	const int64_t n = prev.size() < frames.size() ? prev.size() : frames.size();
	if (prev.size() < frames.size()) {
		PackedVector2Array longer = frames;
		Vector2 *w = longer.ptrw();
		const Vector2 *r = prev.ptr();
		for (int64_t i = 0; i < n; i++) {
			w[i] = Vector2(limit_sample(w[i].x + r[i].x), limit_sample(w[i].y + r[i].y));
		}
		dict[pid] = longer;
		return;
	}
	Vector2 *w = prev.ptrw();
	const Vector2 *r = frames.ptr();
	for (int64_t i = 0; i < n; i++) {
		w[i] = Vector2(limit_sample(w[i].x + r[i].x), limit_sample(w[i].y + r[i].y));
	}
	dict[pid] = prev;
}

Dictionary AudioShare::drain_pcm(const String &sink_name) {
	Dictionary all;
	Dictionary spatial;
	Dictionary out;
	out["all"] = all;          // Dictionary : référence partagée, remplie plus bas
	out["spatial"] = spatial;
	if (!thread_loop) {
		return out;
	}
	// Nœuds reliés à la sortie `sink_name` (ordre des verrous : boucle PW puis streams_mutex, comme apply_targets ;
	// relâché avant de prendre streams_mutex).
	std::set<uint32_t> routed;
	const std::string want = sink_name.utf8().get_data();
	pw_thread_loop_lock((pw_thread_loop *)thread_loop);
	for (const auto &l : links) {
		auto in_name = node_names.find(l.second.second);
		if (in_name != node_names.end() && in_name->second == want) {
			routed.insert(l.second.first);
		}
	}
	pw_thread_loop_unlock((pw_thread_loop *)thread_loop);

	std::lock_guard<std::mutex> lk(streams_mutex);
	for (AudioCaptureStream *s : streams) {
		PackedVector2Array frames;
		{
			std::lock_guard<std::mutex> rlk(s->ring_mutex);
			if (s->ring_count == 0) {
				continue;
			}
			frames.resize((int64_t)s->ring_count);
			Vector2 *w = frames.ptrw();
			for (size_t i = 0; i < s->ring_count; i++) {
				size_t src = (s->ring_head + i) % RING_CAPACITY_FRAMES;
				w[i] = Vector2(s->ring[src * AUDIO_CHANNELS + 0], s->ring[src * AUDIO_CHANNELS + 1]);
			}
			s->ring_head = (s->ring_head + s->ring_count) % RING_CAPACITY_FRAMES;
			s->ring_count = 0;
		}
		mix_into(all, s->pid, frames);
		if (routed.count(s->node_id)) {
			mix_into(spatial, s->pid, frames);
		}
	}
	return out;
}

Array AudioShare::encode_pcm(int key, const PackedVector2Array &pcm) {
	Array out;
	KeyEncoder &ke = key_encoders[key];
	if (!ke.enc) {
		int error = 0;
		OpusEncoder *enc = opus_encoder_create(AUDIO_RATE, AUDIO_CHANNELS, OPUS_APPLICATION_AUDIO, &error);
		if (error != OPUS_OK || !enc) {
			return out;
		}
		opus_encoder_ctl(enc, OPUS_SET_BITRATE(OPUS_BITRATE));
		opus_encoder_ctl(enc, OPUS_SET_COMPLEXITY(OPUS_COMPLEXITY));
		ke.enc = enc;
	}
	const Vector2 *r = pcm.ptr();
	for (int64_t i = 0; i < pcm.size(); i++) {
		ke.pending.push_back(r[i].x);
		ke.pending.push_back(r[i].y);
	}
	const size_t frame_floats = (size_t)OPUS_FRAME_SIZE * AUDIO_CHANNELS;
	size_t off = 0;
	uint8_t packet[4 + 1500];
	while (ke.pending.size() - off >= frame_floats) {
		packet[0] = (uint8_t)(ke.seq & 0xFF);
		packet[1] = (uint8_t)((ke.seq >> 8) & 0xFF);
		packet[2] = (uint8_t)((ke.seq >> 16) & 0xFF);
		packet[3] = (uint8_t)((ke.seq >> 24) & 0xFF);
		ke.seq++;
		int written = opus_encode_float(static_cast<OpusEncoder *>(ke.enc), ke.pending.data() + off,
			OPUS_FRAME_SIZE, packet + 4, (opus_int32)(sizeof(packet) - 4));
		off += frame_floats;
		if (written < 0) {
			continue;
		}
		PackedByteArray b;
		b.resize(4 + written);
		memcpy(b.ptrw(), packet, (size_t)(4 + written));
		out.push_back(b);
	}
	ke.pending.erase(ke.pending.begin(), ke.pending.begin() + (long)off);
	return out;
}

PackedVector2Array AudioShare::decode_pcm(const String &key, const PackedByteArray &p_in) {
	PackedVector2Array out;
	if (p_in.size() < 5) {
		return out;
	}
	std::string k = key.utf8().get_data();
	KeyDecoder &kd = key_decoders[k];
	if (!kd.dec) {
		int error = 0;
		OpusDecoder *dec = opus_decoder_create(AUDIO_RATE, AUDIO_CHANNELS, &error);
		if (error != OPUS_OK || !dec) {
			key_decoders.erase(k);
			return out;
		}
		kd.dec = dec;
	}
	const uint8_t *in = reinterpret_cast<const uint8_t *>(p_in.ptr()) + 4;
	const opus_int32 in_len = (opus_int32)p_in.size() - 4;
	const uint32_t seq = (uint32_t)p_in[0] | ((uint32_t)p_in[1] << 8)
		| ((uint32_t)p_in[2] << 16) | ((uint32_t)p_in[3] << 24);
	int concealed = 0;
	const int32_t diff = (int32_t)(seq - kd.last);
	if (!kd.first && diff > 1 && diff < SEQ_RESYNC_GAP) {
		concealed = diff - 1 > MAX_PLC_FRAMES ? MAX_PLC_FRAMES : diff - 1;
	}
	if (!kd.first && diff <= 0 && diff > -SEQ_RESYNC_GAP) {
		return out; // doublon ou paquet en retard
	}
	kd.first = false;
	kd.last = seq;
	std::vector<float> pcm((size_t)(concealed + 1) * OPUS_FRAME_SIZE * AUDIO_CHANNELS);
	OpusDecoder *dec = static_cast<OpusDecoder *>(kd.dec);
	for (int i = 0; i < concealed; i++) {
		if (opus_decode_float(dec, nullptr, 0, pcm.data() + (size_t)i * OPUS_FRAME_SIZE * AUDIO_CHANNELS,
				OPUS_FRAME_SIZE, 0) < 0) {
			concealed = i;
			break;
		}
	}
	int decoded = opus_decode_float(dec, in, in_len,
		pcm.data() + (size_t)concealed * OPUS_FRAME_SIZE * AUDIO_CHANNELS, OPUS_FRAME_SIZE, 0);
	if (decoded < 0) {
		decoded = 0;
	}
	const size_t n = (size_t)concealed * OPUS_FRAME_SIZE + (size_t)decoded;
	out.resize((int64_t)n);
	Vector2 *w = out.ptrw();
	for (size_t i = 0; i < n; i++) {
		w[i] = Vector2(pcm[i * AUDIO_CHANNELS], pcm[i * AUDIO_CHANNELS + 1]);
	}
	return out;
}

void AudioShare::forget_codec(const String &key) {
	auto it = key_decoders.find(key.utf8().get_data());
	if (it == key_decoders.end()) {
		return;
	}
	opus_decoder_destroy(static_cast<OpusDecoder *>(it->second.dec));
	key_decoders.erase(it);
}

void AudioShare::forget_encoder(int key) {
	auto it = key_encoders.find(key);
	if (it == key_encoders.end()) {
		return;
	}
	opus_encoder_destroy(static_cast<OpusEncoder *>(it->second.enc));
	key_encoders.erase(it);
}

} // namespace godot

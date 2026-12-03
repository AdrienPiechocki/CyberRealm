extends Node
## Son des fenêtres : spatialisé localement (option) et partagé par fenêtre en multijoueur.
##
## Option « Son des fenêtres » (menu pause > General) :
##  - Normal (défaut) : les apps jouent directement sur la sortie du système ;
##  - Spatialisé : le jeu crée la sortie muette « cyberrealm-spatial ». Les apps qu'il lance (PULSE_SINK, voir
##    WlrCompositor.set_app_env et cyberrealm-launch) y basculent d'elles-mêmes ; le jeu capture leur son (par PID)
##    et le rejoue depuis le quad de leur fenêtre (AudioStreamPlayer3D). Seules les apps réellement reliées à cette
##    sortie sont rejouées, et seulement leurs flux qui y vont : une app (ou un flux d'une app : la voix de Vesktop
##    vers la sortie choisie dans Discord) qui joue encore directement n'est jamais entendue deux fois. Son d'une app sans
##    fenêtre : celui de la fenêtre de son ancêtre (un `paplay` lancé dans un terminal sort du terminal), sinon en 2D.
##    Fenêtre en mode focus : 2D à plein volume ; cachée : 2D atténuée ; épinglée (PiP, locale ou distante) ou envoyée sur un écran secondaire : 2D à plein volume (son global tant qu'elle est épinglée).
## En multijoueur, le son des fenêtres partagées est envoyé fenêtre par fenêtre (scripts/network/lan/audio_share.gd).
## Chez les autres, il suit leur propre option : depuis le quad distant en mode spatialisé, en 2D sinon.

const BUS := "Windows"
const BUFFER_SEC := 0.3
# Tampon de gigue du son distant (paquets OPUS de 20 ms, non fiables, relayés par
# le serveur) : sans coussin, le moindre retard réseau vidait le générateur → craquements.
# Silence d'amorce au démarrage, et à nouveau après chaque sous-alimentation (skips).
const REMOTE_PREBUFFER_SEC := 0.1
const REMOTE_REFILL_SEC := 0.06
# Rattrapage : sans lui, chaque sous-alimentation ajoutait 60 ms de silence jamais repris et le retard du son (et
# de l'image, calée dessus) grimpait toute la session. Au-delà de la cible, les paquets quasi silencieux sont jetés
# (inaudible), les autres légèrement accélérés (≤ 5 %) ; très loin de la cible, des paquets entiers sont jetés.
# La cible s'allonge de 40 ms par sous-alimentation des 10 dernières secondes (réseau irrégulier).
const REMOTE_TARGET_MIN_MSEC := 100.0
const REMOTE_TARGET_MAX_MSEC := 250.0
const REMOTE_TARGET_PER_SKIP_MSEC := 40.0
const REMOTE_SKIP_MEMORY_MSEC := 10000
# Son local rejoué (apps du joueur, mode spatialisé) : même coussin, plus court. La capture arrive par périodes
# PipeWire (10-21 ms) et le jeu la vide à chaque image : sans marge, le générateur se vidait entre deux → grésillement.
const LOCAL_PREBUFFER_SEC := 0.04
const LOCAL_REFILL_SEC := 0.03
const LOCAL_TARGET_MIN_MSEC := 40.0
const LOCAL_TARGET_MAX_MSEC := 120.0
const LOCAL_TARGET_PER_SKIP_MSEC := 20.0
const CATCHUP_START_MSEC := 20.0     # tolérance au-delà de la cible
const CATCHUP_MAX_SPEEDUP := 0.05
const CATCHUP_HARD_MSEC := 250.0     # au-delà (cible + ceci) : paquets jetés quel que soit leur contenu
const SILENCE_RMS := 0.005           # ≈ -46 dBFS
const DIAG_MSEC := 2000
# Portée du son spatialisé (m, réglable) : distance de coupure. La distance de référence (volume nominal) suit dans
# la même proportion, sinon allonger la portée ne changerait presque rien à ce qu'on entend.
const DEFAULT_RANGE := 30.0
const DEFAULT_UNIT_SIZE := 4.0
const HIDDEN_DB := -6.0
const ANCESTOR_DEPTH := 8
const REFRESH_SEC := 0.5
const OWNER_CACHE_MSEC := 2000

var compositor: Object = null
var win3d: Node = null
var focus: Node = null
var pins: Node = null
var screens: Node = null                 # secondary_screens : is_on_screen(wid)
var lan: Node = null
var settings: Node = null                # pause_menu : get_window_audio_mode()

var _spatial := false
var _capture_on := false
var _targets: Array = []
var _routed: Dictionary = {}             # pid -> true : app reliée à la sortie muette
var _pid_wids: Dictionary = {}           # pid -> [wid] (fenêtres locales)
var _owner_cache: Dictionary = {}        # pid -> {wid, t}
var _ns_host: Dictionary = {}            # PID déclaré par une app Flatpak (son espace de noms) -> PID de la machine
var _last_owner: Dictionary = {}         # pid -> wid (dernière fenêtre de ce PID qui avait le focus)
var _players: Dictionary = {}            # clé -> {player, playback, mode}
var _refresh_cd := 0.0
var _diag_last := 0

func setup(p_compositor: Object, p_win3d: Node, p_focus: Node, p_pins: Node, p_lan: Node, p_settings: Node) -> void:
	compositor = p_compositor
	win3d = p_win3d
	focus = p_focus
	pins = p_pins
	lan = p_lan
	settings = p_settings
	lan.audio_share.window_audio_received.connect(_on_remote_audio)
	lan.audio_share.playout_delay_provider = remote_playout_msec
	_ensure_bus()

func _exit_tree() -> void:
	if compositor != null and _spatial:
		compositor.audio_set_spatial_sink(false)

func on_window_unmapped(wid: int) -> void:
	_free_player("l:%d" % wid)
	if compositor != null:
		compositor.audio_forget_encoder(wid)

# ── Boucle ─────────────────────────────────────────────────────────────

func _process(delta: float) -> void:
	var spatial := String(settings.get_window_audio_mode()) == "spatial"
	if spatial != _spatial:
		_spatial = spatial
		compositor.audio_set_spatial_sink(spatial)
		if not spatial:
			_free_local_players()
	_refresh_cd -= delta
	if _refresh_cd <= 0.0:
		_refresh_cd = REFRESH_SEC
		_refresh_targets()
	if not _capture_on:
		return
	var share_ok := _share_ok()
	var drained: Dictionary = compositor.audio_drain_pcm()
	# « spatial » : seuls les flux reliés à la sortie muette. Une app peut en avoir un autre qui joue directement
	# (Vesktop : voix vers la sortie choisie dans Discord) : le rejouer la ferait entendre deux fois.
	if _spatial:
		var local: Dictionary = drained.get("spatial", {})
		for pid in local:
			var lf: PackedVector2Array = local[pid]
			if not lf.is_empty():
				_play_local(int(pid), _owner_of(int(pid)), lf)
	if not share_ok:
		return
	var data: Dictionary = drained.get("all", {})
	for pid in data:
		var frames: PackedVector2Array = data[pid]
		if frames.is_empty():
			continue
		var wid := _owner_of(int(pid))
		if wid != -1 and win3d.is_window_shared(wid) and _visible(wid):
			lan.audio_share.send_window_audio(wid, compositor.audio_encode(wid, frames))

func _share_ok() -> bool:
	return lan != null and lan.is_session_active() and not lan.window_share_restricted()

func _visible(wid: int) -> bool:
	var q = win3d.quads.get(wid)
	return q != null and is_instance_valid(q) and q.visible

## Qui capturer : en mode spatialisé, toutes les apps reliées à la sortie muette ; en session, les apps des fenêtres
## partagées (et leurs descendants qui jouent du son).
func _refresh_targets() -> void:
	_pid_wids.clear()
	for wid in win3d.quads:
		var pid := int(compositor.get_window_pid(wid))
		if pid > 0:
			if not _pid_wids.has(pid):
				_pid_wids[pid] = []
			_pid_wids[pid].append(int(wid))
	_owner_cache.clear()
	var targets: Array = []
	_routed.clear()
	if _capture_on or _spatial:
		for pid in compositor.audio_routed_pids():
			_routed[int(pid)] = true
			if _spatial:
				targets.append(int(pid))
	if _share_ok():
		var audio: Array = Array(compositor.audio_pids()) if _capture_on else []
		for pid in _pid_wids:
			for wid in _pid_wids[pid]:
				if win3d.is_window_shared(wid) and _visible(wid) and not targets.has(pid):
					targets.append(pid)
					for apid in audio:
						if not targets.has(apid) and _owner_of(int(apid)) == wid:
							targets.append(int(apid))
	targets.sort()
	var need := _spatial or not targets.is_empty()
	if need and not _capture_on:
		_capture_on = compositor.start_audio_share()
	elif not need and _capture_on:
		compositor.stop_audio_share()
		_capture_on = false
		_free_local_players()
	if _capture_on and targets != _targets:
		compositor.set_audio_share_pids(targets)
	_targets = targets

## Fenêtre d'où sort le son d'un PID : sa fenêtre (la dernière qui a eu le focus s'il en a plusieurs), sinon celle
## de son ancêtre le plus proche (app lancée depuis un terminal), sinon -1.
func _owner_of(pid: int) -> int:
	var now := Time.get_ticks_msec()
	var c: Dictionary = _owner_cache.get(pid, {})
	if not c.is_empty() and now - int(c["t"]) < OWNER_CACHE_MSEC:
		return _pick(int(c["root"]))
	var root := _window_ancestor(pid)
	if root == -1:
		# App Flatpak (Vesktop…) : PipeWire reçoit le PID de son espace de noms (190), pas celui de la machine.
		var host := _host_pid_of_ns(pid)
		if host > 0:
			root = _window_ancestor(host)
	_owner_cache[pid] = {"root": root, "t": now}
	return _pick(root)

# PID (de la machine) de l'ancêtre le plus proche qui a une fenêtre, -1 sinon.
func _window_ancestor(pid: int) -> int:
	var p := pid
	for i in ANCESTOR_DEPTH:
		if _pid_wids.has(p):
			return p
		var info: Dictionary = compositor.get_process_info(p)
		p = int(info.get("ppid", -1))
		if p <= 1:
			break
	return -1

## PID de la machine d'un processus qui porte `ns_pid` dans son espace de noms (Flatpak, conteneur) : la dernière
## valeur de la ligne NSpid de /proc/<pid>/status. Parmi les candidats (chaque bac à sable a son « 190 »), celui
## dont un ancêtre a une fenêtre. Gardé tant que le processus vit (relecture de /proc évitée).
func _host_pid_of_ns(ns_pid: int) -> int:
	var known := int(_ns_host.get(ns_pid, -1))
	if known > 0 and nspid_of(known) == ns_pid:
		return known
	_ns_host.erase(ns_pid)
	var dir := DirAccess.open("/proc")
	if dir == null:
		return -1
	for name in dir.get_directories():
		if not name.is_valid_int():
			continue
		var host := int(name)
		if host == ns_pid or nspid_of(host) != ns_pid:
			continue
		if _window_ancestor(host) != -1:
			_ns_host[ns_pid] = host
			return host
	return -1

## PID d'un processus dans son espace de noms le plus profond (dernière valeur de NSpid), -1 s'il n'en a pas
## d'autre que celui de la machine.
static func nspid_of(host_pid: int) -> int:
	var f := FileAccess.open("/proc/%d/status" % host_pid, FileAccess.READ)
	if f == null:
		return -1
	while not f.eof_reached():
		var line := f.get_line()
		if line.begins_with("NSpid:"):
			var ids := line.substr(6).strip_edges().split("\t", false)
			return int(ids[-1]) if ids.size() > 1 else -1
	return -1

func _pick(root_pid: int) -> int:
	if root_pid <= 0 or not _pid_wids.has(root_pid):
		return -1
	var wids: Array = _pid_wids[root_pid]
	var fw := int(focus.get_focus_window_id()) if focus.is_active() and not focus.is_remote() else -1
	if wids.has(fw):
		return fw
	var hovered := int(win3d.get("focused_window_id"))
	if wids.has(hovered):
		_last_owner[root_pid] = hovered
		return hovered
	var last := int(_last_owner.get(root_pid, -1))
	return last if wids.has(last) else int(wids[0])

# ── Lecture ────────────────────────────────────────────────────────────

func _play_local(pid: int, wid: int, frames: PackedVector2Array) -> void:
	if wid == -1:
		_push("p:%d" % pid, null, "2d", 0.0, frames)
		return
	var quad = win3d.quads.get(wid)
	if quad == null or not is_instance_valid(quad):
		_push("p:%d" % pid, null, "2d", 0.0, frames)
		return
	if focus.is_active() and not focus.is_remote() and int(focus.get_focus_window_id()) == wid:
		_push("l:%d" % wid, null, "2d", 0.0, frames)
	elif pins.is_pinned(wid) or _on_screen(wid):
		# Épinglée ou envoyée sur un écran secondaire : son global (2D, plein volume) même si son quad est caché ou loin.
		_push("l:%d" % wid, null, "2d", 0.0, frames)
	elif not quad.visible:
		_push("l:%d" % wid, null, "2d", HIDDEN_DB, frames)
	else:
		_push("l:%d" % wid, quad, "3d", 0.0, frames)

func _on_screen(wid: int) -> bool:
	return screens != null and screens.is_on_screen(wid)

func _on_remote_audio(from_id: int, wid: int, frames: PackedVector2Array) -> void:
	var quad = null
	if lan.window_share != null:
		quad = (lan.window_share._remote_window_quads.get(from_id, {}) as Dictionary).get(wid)
	var key := "r:%d:%d" % [from_id, wid]
	var in_remote_focus: bool = focus.is_active() and focus.is_remote() \
			and int(focus.get_remote_peer()) == from_id and int(focus.get_remote_wid()) == wid
	var pinned: bool = pins != null and pins.has_method("is_pinned_remote") and pins.is_pinned_remote(from_id, wid)
	if _spatial and quad != null and is_instance_valid(quad) and not in_remote_focus and not pinned:
		_push(key, quad, "3d", 0.0, frames)
	else:
		_push(key, null, "2d", 0.0, frames)

## Pousse des échantillons vers le lecteur `key` (créé ou recréé si son mode / son support change).
func _push(key: String, quad: Node3D, mode: String, db: float, frames: PackedVector2Array) -> void:
	var e: Dictionary = _players.get(key, {})
	var parent: Node = quad if mode == "3d" else self
	if not e.is_empty() and (not is_instance_valid(e["player"]) or e["mode"] != mode
			or (e["player"] as Node).get_parent() != parent):
		_free_player(key)
		e = {}
	if e.is_empty():
		var gen := AudioStreamGenerator.new()
		gen.mix_rate = 48000
		gen.buffer_length = BUFFER_SEC
		var player: Node
		if mode == "3d":
			var p3 := AudioStreamPlayer3D.new()
			p3.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
			player = p3
		else:
			player = AudioStreamPlayer.new()
		player.set("stream", gen)
		player.set("bus", BUS)
		parent.add_child(player)
		player.call("play")
		# Tampon de gigue pour tous : distant (réseau) comme local (périodes de capture).
		e = {"player": player, "playback": player.call("get_stream_playback"), "mode": mode, "skips": 0,
			"remote": key.begins_with("r:")}
		_players[key] = e
		var pbc := e["playback"] as AudioStreamGeneratorPlayback
		if pbc != null:
			e["capacity"] = pbc.get_frames_available() # tampon vide : sa contenance
		_push_silence(e, REMOTE_PREBUFFER_SEC if e["remote"] else LOCAL_PREBUFFER_SEC)
		if pbc != null:
			e["skips"] = pbc.get_skips()
	e["player"].set("volume_db", db)
	if mode == "3d":
		# À chaque paquet : le curseur de portée agit sur les lecteurs déjà ouverts.
		apply_range(e["player"], float(settings.get_window_audio_range()))
	var pb := e["playback"] as AudioStreamGeneratorPlayback
	if pb == null:
		return
	var skips := pb.get_skips()
	if skips != int(e.get("skips", 0)):
		# Le générateur a manqué d'échantillons : reconstituer un coussin.
		e["skips"] = skips
		_push_silence(e, REMOTE_REFILL_SEC if e["remote"] else LOCAL_REFILL_SEC)
		var hist: Array = e.get("skip_times", [])
		hist.append(Time.get_ticks_msec())
		e["skip_times"] = hist
		e["n_skips"] = int(e.get("n_skips", 0)) + 1
	e["t_push"] = Time.get_ticks_msec()
	frames = _catch_up(e, pb, frames)
	_diag()
	if not frames.is_empty() and pb.can_push_buffer(frames.size()):
		pb.push_buffer(frames)

static func apply_range(player: AudioStreamPlayer3D, range_m: float) -> void:
	player.max_distance = range_m
	player.unit_size = DEFAULT_UNIT_SIZE * range_m / DEFAULT_RANGE

## Retard (msec) entre l'arrivée du son de la fenêtre `wid` de `from` et sa sortie : échantillons en attente dans le
## générateur + latence de la sortie audio. 0 si cette fenêtre ne joue pas de son en ce moment.
func remote_playout_msec(from: int, wid: int) -> float:
	var e: Dictionary = _players.get("r:%d:%d" % [from, wid], {})
	if e.is_empty() or not e.has("capacity") or Time.get_ticks_msec() - int(e.get("t_push", 0)) > 250:
		return 0.0
	var pb := e["playback"] as AudioStreamGeneratorPlayback
	if pb == null:
		return 0.0
	var queued := int(e["capacity"]) - pb.get_frames_available()
	return maxf(0.0, float(queued) / 48.0 + AudioServer.get_output_latency() * 1000.0)

## Retard visé : le coussin d'amorce, allongé par les sous-alimentations récentes (bornes du son distant ou local).
func _target_msec(e: Dictionary) -> float:
	var now := Time.get_ticks_msec()
	var hist: Array = e.get("skip_times", [])
	while not hist.is_empty() and now - int(hist[0]) > REMOTE_SKIP_MEMORY_MSEC:
		hist.pop_front()
	if e.get("remote", true):
		return minf(REMOTE_TARGET_MIN_MSEC + REMOTE_TARGET_PER_SKIP_MSEC * hist.size(), REMOTE_TARGET_MAX_MSEC)
	return minf(LOCAL_TARGET_MIN_MSEC + LOCAL_TARGET_PER_SKIP_MSEC * hist.size(), LOCAL_TARGET_MAX_MSEC)

func _queued_msec(e: Dictionary, pb: AudioStreamGeneratorPlayback) -> float:
	if not e.has("capacity"):
		return 0.0
	return float(int(e["capacity"]) - pb.get_frames_available()) / 48.0

## Ramène le retard du son distant vers sa cible (voir CATCHUP_*) ; renvoie les échantillons à pousser.
func _catch_up(e: Dictionary, pb: AudioStreamGeneratorPlayback, frames: PackedVector2Array) -> PackedVector2Array:
	var target := _target_msec(e)
	var queued := _queued_msec(e, pb)
	e["target_ms"] = target
	e["queued_ms"] = queued
	var plan := catch_up_plan(queued - target, rms(frames))
	if plan <= 0.0:
		e["trimmed"] = float(e.get("trimmed", 0.0)) + frames.size() / 48.0
		return PackedVector2Array()
	if plan > 1.0:
		var out := time_compress(frames, plan)
		e["trimmed"] = float(e.get("trimmed", 0.0)) + (frames.size() - out.size()) / 48.0
		return out
	return frames

## Décision de rattrapage pour `excess` ms au-delà de la cible : 1.0 = tel quel, 0.0 = paquet jeté,
## > 1.0 = facteur d'accélération.
static func catch_up_plan(excess: float, level: float) -> float:
	if excess <= CATCHUP_START_MSEC:
		return 1.0
	if excess > CATCHUP_HARD_MSEC or level < SILENCE_RMS:
		return 0.0
	return 1.0 + minf(CATCHUP_MAX_SPEEDUP, excess / 2000.0)

static func rms(frames: PackedVector2Array) -> float:
	if frames.is_empty():
		return 0.0
	var acc := 0.0
	for f in frames:
		acc += f.x * f.x + f.y * f.y
	return sqrt(acc / (2.0 * frames.size()))

## Accélère `frames` d'un facteur `ratio` (interpolation linéaire).
static func time_compress(frames: PackedVector2Array, ratio: float) -> PackedVector2Array:
	var n := frames.size()
	var m := int(floor(float(n) / ratio))
	if n < 2 or m >= n or m <= 0:
		return frames
	var out := PackedVector2Array()
	out.resize(m)
	var step := float(n - 1) / float(maxi(m - 1, 1))
	for i in m:
		var x := i * step
		var j := mini(int(x), n - 2)
		out[i] = frames[j].lerp(frames[j + 1], x - j)
	return out

## Diagnostic (≤ 1 ligne de chaque / 2 s) : retard du son de chaque fenêtre distante (rx) et locale (local).
func _diag() -> void:
	var now := Time.get_ticks_msec()
	if now - _diag_last < DIAG_MSEC:
		return
	_diag_last = now
	var rx := PackedStringArray()
	var local := PackedStringArray()
	for key in _players:
		var e: Dictionary = _players[key]
		if not e.has("capacity"):
			continue
		var line := "%s buffered=%dms target=%dms skips=%d trimmed=%dms" % [key, roundi(float(e.get("queued_ms", 0.0))),
			roundi(float(e.get("target_ms", 0.0))), int(e.get("n_skips", 0)), roundi(float(e.get("trimmed", 0.0)))]
		(rx if e.get("remote", true) else local).append(line)
	if not rx.is_empty():
		print("[audio] diag rx: ", ", ".join(rx))
	if not local.is_empty():
		print("[audio] diag local: ", ", ".join(local))

func _push_silence(e: Dictionary, sec: float) -> void:
	var pb := e["playback"] as AudioStreamGeneratorPlayback
	if pb == null:
		return
	var n := mini(int(48000.0 * sec), pb.get_frames_available())
	if n <= 0:
		return
	var silence := PackedVector2Array()
	silence.resize(n)
	pb.push_buffer(silence)

func _free_player(key: String) -> void:
	var e: Dictionary = _players.get(key, {})
	if not e.is_empty() and is_instance_valid(e["player"]):
		(e["player"] as Node).queue_free()
	_players.erase(key)

func _free_local_players() -> void:
	for key in _players.keys():
		if String(key).begins_with("l:") or String(key).begins_with("p:"):
			_free_player(key)

func _ensure_bus() -> void:
	if AudioServer.get_bus_index(BUS) == -1:
		AudioServer.add_bus()
		var idx := AudioServer.bus_count - 1
		AudioServer.set_bus_name(idx, BUS)
		AudioServer.set_bus_send(idx, "Master")

extends Node
## Popups (menus, listes déroulantes, infobulles) des fenêtres partagées. Le flux des fenêtres ne porte que la
## surface de la fenêtre : un popup est une surface à part, envoyée ici en image (WebP avec alpha) avec son
## rectangle relatif à la fenêtre, et posée chez les autres sur le quad distant (et sur l'overlay du focus distant).
##
## Module de LanManager (nœud enfant « PopupShare »), créé par la façade : l'état partagé vit dans la façade
## (`lan`), l'état propre au module vit ici.

const SEND_GAP := 0.1                 # cadence de relecture des popups ouverts
const BIG_FRAME_BYTES := 60000        # au-delà, image renvoyée moins souvent (popup animé : le lien d'abord)
const BIG_FRAME_GAP_MSEC := 300
const RESEND_MSEC := 2000             # réparation : pair pas encore inscrit au premier envoi
const MAX_SIDE := 2048
const MAX_BYTES := 1048576
const MAX_POPUPS_PER_PEER := 32
const QUALITY := 0.85
const Z_STEP := 0.01

var lan: LanManager = null
var win3d: Node3D = null              # Windows3D (posé par wayland_room)

var _timer := 0.0
var _local: Dictionary = {}           # popup_id -> {hash, bytes, rev, rev_msec, job}
var _sent: Dictionary = {}            # peer -> {popup_id -> {wid, rect, rev, msec}}
var _remote: Dictionary = {}          # peer -> {popup_id -> {wid, rect, tex, node, overlay}}

func _tick(delta: float) -> void:
	_present()
	_timer += delta
	if _timer < SEND_GAP:
		return
	_timer = 0.0
	_send()

# ── Émetteur ─────────────────────────────────────────────────────────

## Fenêtre racine d'un popup et position (px de capture) de son coin haut-gauche dans celle-ci ; {} si la chaîne
## est rompue.
static func root_of(infos: Dictionary, popup_id: int) -> Dictionary:
	var offset := Vector2.ZERO
	var id := popup_id
	for _depth in 16:
		if not infos.has(id):
			return {}
		var info: Dictionary = infos[id]
		offset += Vector2(float(info["x"]), float(info["y"]))
		var parent := int(info["parent_popup_id"])
		if parent == -1:
			return {"wid": int(info["parent_window_id"]), "offset": offset}
		id = parent
	return {}

## Popups ouverts des fenêtres partagées et visibles : popup_id -> {wid, rect (fraction de la fenêtre), img}.
func _collect_local() -> Dictionary:
	var out := {}
	if win3d == null or lan.compositor == null or not lan.compositor.has_method("get_popup_cpu_image"):
		return out
	for pid in win3d.popup_parent_info:
		var root := root_of(win3d.popup_parent_info, pid)
		if root.is_empty():
			continue
		var wid: int = root["wid"]
		if not win3d.is_window_shared(wid) or not win3d.quads.has(wid) or not is_instance_valid(win3d.quads[wid]):
			continue
		var quad: MeshInstance3D = win3d.quads[wid]
		if not quad.visible or quad.get_child_count() == 0:
			continue
		var surface: Vector2 = quad.get_child(0).get_meta("surface_size", Vector2.ZERO)
		if surface.x <= 0.0 or surface.y <= 0.0:
			continue
		var img: Image = lan.compositor.get_popup_cpu_image(pid)
		if img == null or img.is_empty():
			continue
		var offset: Vector2 = root["offset"]
		out[pid] = {"wid": wid, "rect": Rect2(offset / surface, Vector2(img.get_size()) / surface), "img": img}
	return out

func _send() -> void:
	if not LanManager.session_active or lan._pending_join or multiplayer.get_unique_id() == 0:
		return
	var peers: PackedInt32Array = lan.video_share._video_peers()
	for peer in _sent.keys():
		if not peers.has(peer):
			_sent.erase(peer)
	var popups := {} if peers.is_empty() else _collect_local()
	for pid in _local.keys():
		if not popups.has(pid):
			_finish_job(_local[pid], true)
			_local.erase(pid)
	var now := Time.get_ticks_msec()
	for pid in popups:
		_update_frame(pid, popups[pid]["img"])
	for peer in peers:
		var sent: Dictionary = _sent.get(peer, {})
		for pid in sent.keys():
			if not popups.has(pid):
				_drop_popup.rpc_id(peer, pid)
				sent.erase(pid)
		for pid in popups:
			var frame: Dictionary = _local[pid]
			if int(frame["rev"]) == 0:
				continue                    # première image encore à l'encodage
			var wid: int = popups[pid]["wid"]
			var rect: Rect2 = popups[pid]["rect"]
			var last: Dictionary = sent.get(pid, {})
			var gap := BIG_FRAME_GAP_MSEC if (frame["bytes"] as PackedByteArray).size() > BIG_FRAME_BYTES else 0
			var image_due: bool = last.is_empty() or now - int(last["msec"]) >= RESEND_MSEC \
				or (int(last["rev"]) != int(frame["rev"]) and now - int(last["msec"]) >= gap)
			if not image_due and (last["rect"] as Rect2).is_equal_approx(rect):
				continue
			_sync_popup.rpc_id(peer, pid, wid, rect, frame["bytes"] if image_due else PackedByteArray())
			sent[pid] = {"rect": rect, "rev": frame["rev"] if image_due else last["rev"],
				"msec": now if image_due else last["msec"]}
		_sent[peer] = sent

# Encodage hors du thread principal : un seul travail à la fois par popup, relancé si le contenu a changé.
func _update_frame(pid: int, img: Image) -> void:
	var frame: Dictionary = _local.get(pid, {"hash": 0, "bytes": PackedByteArray(), "rev": 0, "job": {}})
	_local[pid] = frame
	_finish_job(frame, false)
	if not (frame["job"] as Dictionary).is_empty():
		return
	var h := hash([img.get_size(), img.get_data()])
	if h == int(frame["hash"]):
		return
	frame["hash"] = h
	var job := {"img": img, "bytes": PackedByteArray()}
	job["task"] = WorkerThreadPool.add_task(_encode.bind(job))
	frame["job"] = job

static func _encode(job: Dictionary) -> void:
	var img: Image = job["img"]
	var side := maxi(img.get_width(), img.get_height())
	if side > MAX_SIDE:
		var k := float(MAX_SIDE) / side
		img.resize(maxi(int(img.get_width() * k), 1), maxi(int(img.get_height() * k), 1))
	job["bytes"] = img.save_webp_to_buffer(true, QUALITY)

func _finish_job(frame: Dictionary, wait: bool) -> void:
	var job: Dictionary = frame["job"]
	if job.is_empty() or (not wait and not WorkerThreadPool.is_task_completed(job["task"])):
		return
	WorkerThreadPool.wait_for_task_completion(job["task"])
	var bytes: PackedByteArray = job["bytes"]
	if not bytes.is_empty() and bytes.size() <= MAX_BYTES:
		frame["bytes"] = bytes
		frame["rev"] = int(frame["rev"]) + 1
	frame["job"] = {}

# ── Récepteur ────────────────────────────────────────────────────────

func _accepted_sender() -> int:
	if lan.window_share_restricted():
		return 0      # vue des fenêtres coupée (session par code d'invitation non approuvée)
	var from := multiplayer.get_remote_sender_id()
	if from == 0 or from == multiplayer.get_unique_id() or not lan.is_registered_peer(from):
		return 0
	return from

@rpc("any_peer", "call_remote", "reliable", 7)
func _sync_popup(popup_id: int, wid: int, rect: Rect2, bytes: PackedByteArray) -> void:
	var from := _accepted_sender()
	if from != 0:
		_store(from, popup_id, wid, rect, bytes)

@rpc("any_peer", "call_remote", "reliable", 7)
func _drop_popup(popup_id: int) -> void:
	var from := _accepted_sender()
	if from != 0:
		_forget(from, popup_id)

func _store(from: int, popup_id: int, wid: int, rect: Rect2, bytes: PackedByteArray) -> void:
	if wid < 0 or not rect.is_finite() or rect.size.x <= 0.0 or rect.size.y <= 0.0 \
			or rect.size.x > 64.0 or rect.size.y > 64.0 or rect.position.length() > 64.0 or bytes.size() > MAX_BYTES:
		return
	var popups: Dictionary = _remote.get(from, {})
	if not popups.has(popup_id) and (bytes.is_empty() or popups.size() >= MAX_POPUPS_PER_PEER):
		return
	var tex: ImageTexture = popups[popup_id]["tex"] if popups.has(popup_id) else null
	if not bytes.is_empty():
		var img := Image.new()
		if img.load_webp_from_buffer(bytes) != OK or maxi(img.get_width(), img.get_height()) > MAX_SIDE:
			return
		img.convert(Image.FORMAT_RGBA8)
		if tex == null or Vector2i(tex.get_size()) != img.get_size():
			tex = ImageTexture.create_from_image(img)
		else:
			tex.update(img)
	var entry: Dictionary = popups.get(popup_id, {"node": null, "overlay": null})
	entry["wid"] = wid
	entry["rect"] = rect
	entry["tex"] = tex
	popups[popup_id] = entry
	_remote[from] = popups

func _forget(from: int, popup_id: int) -> void:
	if not _remote.has(from) or not _remote[from].has(popup_id):
		return
	_free_views(_remote[from][popup_id])
	_remote[from].erase(popup_id)
	if _remote[from].is_empty():
		_remote.erase(from)

## Plus de fenêtres pour ce pair (parti, ou tout fermé).
func forget_peer(from: int) -> void:
	for popup_id in _remote.get(from, {}).keys():
		_forget(from, popup_id)

func clear() -> void:
	for from in _remote.keys():
		forget_peer(from)
	for pid in _local:
		_finish_job(_local[pid], true)
	_local.clear()
	_sent.clear()

func _free_views(entry: Dictionary) -> void:
	for key in ["node", "overlay"]:
		if is_instance_valid(entry[key]):
			entry[key].queue_free()
		entry[key] = null

# Pose chaque popup reçu sur le quad distant de sa fenêtre et, si elle est affichée en focus distant, sur son
# overlay. Refait à chaque tick : le quad peut arriver après le popup, être redimensionné ou recréé.
func _present() -> void:
	for from in _remote:
		var ids: Array = _remote[from].keys()
		ids.sort()                        # ids croissants = sous-menus au-dessus de leur parent
		var level: Dictionary = {}        # wid -> rang du popup dans la fenêtre
		for popup_id in ids:
			var entry: Dictionary = _remote[from][popup_id]
			var wid: int = entry["wid"]
			var quad: MeshInstance3D = lan.window_share._remote_window_quads.get(from, {}).get(wid)
			if not is_instance_valid(quad) or not bool(lan.window_share._remote_shared.get(from, {}).get(wid, false)):
				_free_views(entry)
				continue
			level[wid] = int(level.get(wid, 0)) + 1
			_present_quad(entry, quad, level[wid])
			_present_overlay(entry, from, wid)

## Position (repère du quad de la fenêtre) et taille monde d'un popup de rectangle `rect`.
static func place_on_quad(rect: Rect2, window_size: Vector2, rank: int) -> Array:
	var size := rect.size * window_size
	var center := rect.get_center() - Vector2(0.5, 0.5)
	return [Vector3(center.x * window_size.x, -center.y * window_size.y, Z_STEP * (rank + 1)), size]

func _present_quad(entry: Dictionary, parent: MeshInstance3D, rank: int) -> void:
	var node: MeshInstance3D = entry["node"] if is_instance_valid(entry["node"]) else null
	if node == null or node.get_parent() != parent:
		if node != null:
			node.queue_free()
		node = MeshInstance3D.new()
		node.mesh = QuadMesh.new()
		var mat := ShaderMaterial.new()
		if win3d != null:
			mat.shader = win3d._window_shader()
		mat.render_priority = 1
		node.material_override = mat
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent.add_child(node)
		entry["node"] = node
	var placed := place_on_quad(entry["rect"], (parent.mesh as QuadMesh).size, rank)
	node.position = placed[0]
	(node.mesh as QuadMesh).size = placed[1]
	var tex: Texture2D = entry["tex"]
	(node.material_override as ShaderMaterial).set_shader_parameter("window_texture", tex)
	(node.material_override as ShaderMaterial).set_shader_parameter("content_size", tex.get_size())

func _present_overlay(entry: Dictionary, from: int, wid: int) -> void:
	var focus: Node = lan.focus
	var area: Array = []
	if focus != null and focus.is_remote() and focus.get_remote_peer() == from and focus.get_remote_wid() == wid:
		area = focus.remote._displayed_area()
	var overlay: TextureRect = entry["overlay"] if is_instance_valid(entry["overlay"]) else null
	if area.is_empty():
		if overlay != null:
			overlay.queue_free()
		entry["overlay"] = null
		return
	if overlay == null:
		overlay = TextureRect.new()
		overlay.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		overlay.stretch_mode = TextureRect.STRETCH_SCALE
		overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		overlay.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
		overlay.z_index = focus.FOCUS_POPUP_Z
		var mat := ShaderMaterial.new()
		mat.shader = focus.popup_crop_shader
		overlay.material = mat
		focus.ui.add_child(overlay)
		entry["overlay"] = overlay
	var rect: Rect2 = entry["rect"]
	overlay.texture = entry["tex"]
	(overlay.material as ShaderMaterial).set_shader_parameter("content_size", (entry["tex"] as Texture2D).get_size())
	overlay.position = (area[0] as Vector2) + rect.position * (area[1] as Vector2)
	overlay.size = rect.size * (area[1] as Vector2)

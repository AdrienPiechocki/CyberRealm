extends Node
## Tests du partage des popups (scripts/network/lan/popup_share.gd), sans réseau ni compositeur.

const Runner = preload("res://tests/runner.gd")
const PS = preload("res://scripts/network/lan/popup_share.gd")

class FakeLan extends LanManager:
	func _init() -> void:
		pass

func test_submenu_offsets_accumulate():
	var infos := {
		1: {"parent_window_id": 5, "parent_popup_id": -1, "x": 10, "y": 20},
		2: {"parent_window_id": -1, "parent_popup_id": 1, "x": 100, "y": 5},
		3: {"parent_window_id": -1, "parent_popup_id": 9, "x": 0, "y": 0},
	}
	var r: Variant = Runner.assert_eq(PS.root_of(infos, 2), {"wid": 5, "offset": Vector2(110, 25)}, "sous-menu")
	if r is String: return r
	return Runner.assert_eq(PS.root_of(infos, 3), {}, "parent disparu")

func test_place_on_quad():
	var placed := PS.place_on_quad(Rect2(0, 0, 0.5, 0.25), Vector2(4, 2), 1)
	var r: Variant = Runner.assert_eq(placed[1], Vector2(2, 0.5), "taille monde")
	if r is String: return r
	return Runner.assert_true((placed[0] as Vector3).is_equal_approx(Vector3(-1, 0.75, 0.02)), "coin haut-gauche")

func test_received_popup_follows_remote_window():
	var lan := FakeLan.new()
	var ws: LanManager.WindowShareModule = LanManager.WindowShareModule.new()
	var share: Node = PS.new()
	share.lan = lan
	var img := Image.create(40, 20, false, Image.FORMAT_RGBA8)
	img.fill(Color.RED)
	var bytes := img.save_webp_to_buffer(true, 0.85)
	share._store(7, 1, 5, Rect2(0.25, 0.5, 0.5, 0.25), PackedByteArray())
	var r: Variant = Runner.assert_true(share._remote.is_empty(), "rectangle sans image : ignoré")
	if r is String: return r
	share._store(7, 1, 5, Rect2(0.25, 0.5, 0.5, 0.25), bytes)
	var quad := MeshInstance3D.new()
	quad.mesh = QuadMesh.new()
	(quad.mesh as QuadMesh).size = Vector2(4, 2)
	add_child(quad)
	ws._remote_window_quads = {7: {5: quad}}
	ws._remote_shared = {7: {5: true}}
	lan.window_share = ws
	share._present()
	r = Runner.assert_eq(quad.get_child_count(), 1, "popup posé sur le quad distant")
	if r is String: return r
	var node: MeshInstance3D = quad.get_child(0)
	r = Runner.assert_eq((node.mesh as QuadMesh).size, Vector2(2, 0.5), "taille du popup")
	if r is String: return r
	share._forget(7, 1)
	r = Runner.assert_true(node.is_queued_for_deletion() and share._remote.is_empty(), "popup fermé : retiré")
	quad.free()
	share.free()
	ws.free()
	lan.free()
	return r

class FakeComp extends Node:
	func get_popup_cpu_image(_id: int) -> Image:
		var img := Image.create(200, 100, false, Image.FORMAT_RGBA8)
		img.fill(Color.GREEN)
		return img

class FakeWin3D extends Node3D:
	var quads: Dictionary = {}
	var popup_parent_info := {3: {"parent_window_id": 5, "parent_popup_id": -1, "x": 80, "y": 60}}
	var shared := true
	func is_window_shared(_w: int) -> bool: return shared

func test_sender_collects_and_encodes_shared_popups():
	var lan := FakeLan.new()
	var comp := FakeComp.new()
	lan.compositor = comp
	var win := FakeWin3D.new()
	var quad := MeshInstance3D.new()
	var body := StaticBody3D.new()
	body.set_meta("surface_size", Vector2(800, 600))
	quad.add_child(body)
	add_child(quad)
	win.quads[5] = quad
	var share: Node = PS.new()
	share.lan = lan
	share.win3d = win
	var popups: Dictionary = share._collect_local()
	var r: Variant = Runner.assert_eq(popups.keys(), [3], "popup d'une fenêtre partagée")
	if r is String: return r
	r = Runner.assert_true((popups[3]["rect"] as Rect2).is_equal_approx(Rect2(0.1, 0.1, 0.25, 100.0 / 600.0)), "rectangle relatif")
	if r is String: return r
	share._update_frame(3, popups[3]["img"])
	share._finish_job(share._local[3], true)
	var decoded := Image.new()
	r = Runner.assert_eq(decoded.load_webp_from_buffer(share._local[3]["bytes"]), OK, "image encodée")
	if r is String: return r
	share._update_frame(3, comp.get_popup_cpu_image(3))
	r = Runner.assert_true((share._local[3]["job"] as Dictionary).is_empty() and share._local[3]["rev"] == 1, "contenu inchangé : pas de réencodage")
	if r is String: return r
	win.shared = false
	r = Runner.assert_true(share._collect_local().is_empty(), "fenêtre non partagée : rien n'est envoyé")
	quad.free()
	for n in [share, win, comp, lan]:
		n.free()
	return r

extends Node
## Fenêtres flottantes des écrans secondaires (secondary_screens.gd) : placement,
## cible du pointeur, exclusion des cases, retrait à la fermeture.

const Runner := preload("res://tests/runner.gd")
const SecondaryScreens := preload("res://scripts/windows/secondary_screens.gd")

class FakeComp:
	var sizes := []
	func get_window_geometry(_id) -> Dictionary: return {"x": 10, "y": 20, "width": 400, "height": 300}
	func set_window_size(id, w, h): sizes.append([id, w, h])

func test_fenetre_flottante() -> Variant:
	var ss := SecondaryScreens.new()
	ss.compositor = FakeComp.new()
	var vp := SubViewport.new()
	var scr: Dictionary = ss._build_content("DP-1", -1, vp)
	scr["foreign"] = true
	scr["size"] = Vector2i(1000, 800)
	ss._screens.append(scr)
	ss._open[3] = {"id": 3, "app_id": "a", "title": "t"}
	var bar_h: float = ss.float_bar_height()

	var r: Variant = Runner.assert_true(ss.float_window(3, "DP-1", Vector2(500, 100)), "flotte")
	if r is String: return _done(ss, vp, r)
	r = Runner.assert_eq(ss.pointer_target("DP-1", Vector2(310, 100.0 + bar_h + 5.0)),
		{"float": true, "window": 3, "surf": Vector2(20, 25)}, "contenu")
	if r is String: return _done(ss, vp, r)
	r = Runner.assert_true(ss.pointer_target("DP-1", Vector2(400, 105)).has("bar"), "barre")
	if r is String: return _done(ss, vp, r)
	r = Runner.assert_true(ss.pointer_target("DP-1", Vector2(698, 105)).has("close"), "bouton fermer")
	if r is String: return _done(ss, vp, r)
	r = Runner.assert_true(ss.is_on_screen(3) and ss._open_windows().is_empty(), "sur un écran, hors des cases")
	if r is String: return _done(ss, vp, r)

	ss._on_window_unmapped(3)
	r = Runner.assert_true(not ss.is_floating(3) and ss.pointer_target("DP-1", Vector2(400, 105)).is_empty(), "fermée")
	return _done(ss, vp, r)

func test_debordement_sur_l_ecran_voisin() -> Variant:
	var ss := SecondaryScreens.new()
	ss.compositor = FakeComp.new()
	var views := []
	for n in ["DP-1", "DP-2"]:
		var vp := SubViewport.new()
		var scr: Dictionary = ss._build_content(n, -1, vp)
		scr["foreign"] = true
		scr["size"] = Vector2i(1000, 800)
		ss._screens.append(scr)
		views.append(vp)
	ss._open[3] = {"id": 3, "app_id": "a", "title": "t"}
	var layout: Dictionary = ss.screen_layout()
	# À cheval sur le bord droit de DP-1, DP-2 étant posé à sa droite : 100 px y débordent.
	ss.float_window(3, "DP-1", Vector2(900, 100))
	var y: float = 100.0 + ss.float_bar_height() + 5.0
	var hit: Dictionary = ss.pointer_target("DP-2", Vector2(50, y))
	var r: Variant = Runner.assert_eq([(layout["DP-2"] as Rect2).position.x - (layout["DP-1"] as Rect2).position.x,
		hit.get("window"), hit.get("surf")], [1000.0, 3, Vector2(10 + 350, 25)], "visible et cliquable sur le voisin")
	if r is String: return _done(ss, views[0], _freed(views[1], r))
	r = Runner.assert_eq(ss.float_anchor(3, "DP-2"), Vector2(-100, 100), "ancre vue du voisin")
	return _done(ss, views[0], _freed(views[1], r))

func _freed(vp: Node, r: Variant) -> Variant:
	vp.free()
	return r

func _done(ss: Node, vp: Node, r: Variant) -> Variant:
	vp.free()
	ss.free()
	return r

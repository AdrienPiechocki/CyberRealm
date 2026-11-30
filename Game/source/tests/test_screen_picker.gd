extends Node
## Tests : sélecteur du bind send_to_screen (scripts/ui/screen_picker.gd).

const Runner := preload("res://tests/runner.gd")
const Picker := preload("res://scripts/ui/screen_picker.gd")

func _screens() -> Array:
	return [
		{"name": "DP-1", "size": Vector2i(1920, 1080), "slots": [],
			"setting": {"layout": "custom", "windows": [], "rects": [], "gap": 4, "orientation": 0}},
		{"name": "HDMI-A-1", "size": Vector2i(1080, 1920), "slots": [{"id": 3, "app_id": "mpv", "title": "film"}, {}],
			"setting": {"layout": "custom", "windows": [{}, {}], "rects": [Rect2(0, 0, 1, 0.5), Rect2(0, 0.5, 1, 0.5)], "gap": 4, "orientation": 90}},
	]

func test_clic_dans_la_disposition() -> Variant:
	var p := PanelContainer.new()
	p.set_script(Picker)
	add_child(p)
	var got := []
	p.slot_chosen.connect(func(s, i): got.append([s, i]))
	p.open_picker({"id": 3, "app_id": "mpv", "title": "film"}, _screens())
	var r = Runner.assert_eq(p._targets, [[0, 0], [1, 0], [1, 1]], "une cible par case ; écran sans case : une cible")
	if r is String: return r
	r = Runner.assert_eq(p._previews[1].labels, ["this window", "(empty)"], "contenu des cases")
	if r is String: return r
	# Clic dans la 2e case de l'écran portrait (moitié basse de la miniature).
	var pv = p._previews[1]
	pv.size = pv.custom_minimum_size
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = Vector2(pv.size.x / 2.0, pv.size.y * 0.75)
	pv._gui_input(click)
	r = Runner.assert_eq([got, p.visible], [[["HDMI-A-1", 1]], false], "case cliquée choisie, sélecteur fermé")
	if r is String: return r
	# Clavier : flèche puis Entrée.
	p.open_picker({"id": 3, "app_id": "mpv", "title": "film"}, _screens())
	for k in [KEY_RIGHT, KEY_ENTER]:
		var ev := InputEventKey.new()
		ev.keycode = k
		ev.pressed = true
		p._input(ev)
	r = Runner.assert_eq(got[-1], ["HDMI-A-1", 0], "clavier : 2e cible")
	p.queue_free()
	return r

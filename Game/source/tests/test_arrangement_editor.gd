extends Node
## Tests : disposition des écrans (scripts/ui/pause/arrangement_editor.gd).

const Runner := preload("res://tests/runner.gd")
const Editor := preload("res://scripts/ui/pause/arrangement_editor.gd")
const Config := preload("res://scripts/secondary_screen_config.gd")

func test_glisser_aimante_et_emet() -> Variant:
	var e = Editor.new()
	add_child(e)
	e.setup({"": Rect2(0, 0, 1920, 1080), "DP-1": Rect2(1920, 0, 1920, 1080)})
	e.size = e.custom_minimum_size
	var moved := []
	e.screen_moved.connect(func(n, p): moved.append([n, p]))
	# DP-1 saisi en son centre puis amené presque contre le bord GAUCHE de l'écran du jeu.
	var grab: Vector2 = e._to_px(Rect2(1920, 0, 1920, 1080)).get_center()
	var drop: Vector2 = e._to_px(Rect2(-1920 - 30, 20, 1920, 1080)).get_center()
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = grab
	e._gui_input(press)
	var m := InputEventMouseMotion.new()
	m.position = drop
	e._gui_input(m)
	var rel := InputEventMouseButton.new()
	rel.button_index = MOUSE_BUTTON_LEFT
	rel.position = drop
	e._gui_input(rel)
	var r = Runner.assert_eq(moved, [["DP-1", Vector2(-1920, 0)]], "collé à gauche du jeu, aligné en haut")
	if r is String: return r
	# L'écran du jeu ne se déplace pas.
	r = Runner.assert_eq(e.screen_at_px(e._to_px(Rect2(0, 0, 1920, 1080)).get_center()), "", "écran du jeu fixe")
	e.queue_free()
	return r

func test_toujours_colle() -> Variant:
	var e = Editor.new()
	add_child(e)
	e.setup({"": Rect2(0, 0, 1920, 1080), "DP-1": Rect2(1920, 0, 1920, 1080)})
	e.size = e.custom_minimum_size
	var moved := []
	e.screen_moved.connect(func(n, p): moved.append(p))
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = e._to_px(Rect2(1920, 0, 1920, 1080)).get_center()
	e._gui_input(press)
	# Lâché loin en bas à droite, hors de tout : il reste collé à l'écran du jeu.
	var m := InputEventMouseMotion.new()
	m.position = e.size - Vector2(2, 2)
	e._gui_input(m)
	var rel := InputEventMouseButton.new()
	rel.button_index = MOUSE_BUTTON_LEFT
	rel.position = m.position
	e._gui_input(rel)
	var r = Runner.assert_true(moved.size() == 1 and Config.touching(Rect2(moved[0], Vector2(1920, 1080)), Rect2(0, 0, 1920, 1080)),
		"collé : %s" % [moved])
	e.queue_free()
	return r

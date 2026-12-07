extends Node
## Tests : souris sur les écrans secondaires (scripts/windows/secondary_pointer.gd).

const Runner := preload("res://tests/runner.gd")
const Pointer := preload("res://scripts/windows/secondary_pointer.gd")

# Jeu 1920×1080 en (0, 0) ; DP-1 à droite, HDMI-A-1 à droite de DP-1. Sur DP-1, la fenêtre 7 occupe
# x 0..1000 (surface = position), et le menu 50 x 100..300, y 100..200.
class FakeScreens:
	var shown := []
	var floats := {} # id -> [écran, ancre]
	var target := {} # cible imposée
	var closed := []
	func float_bar_height() -> float: return 30.0
	func float_window(id: int, screen: String, anchor = null) -> bool:
		floats[id] = [screen, anchor]
		return true
	func move_float(id: int, screen: String, anchor: Vector2) -> void:
		floats[id] = [screen, anchor]
	func float_anchor(id: int, _s: String = "") -> Vector2: return floats[id][1]
	var over := {} # débordement sur l'écran du jeu
	func game_float_at(_p: Vector2) -> Dictionary: return over
	func raise_float(_id: int) -> void: pass
	func unfloat(id: int) -> void: floats.erase(id)
	func close_float(id: int) -> void: closed.append(id)
	func any_window_id() -> int: return 7
	func screen_layout() -> Dictionary:
		return {"": Rect2(0, 0, 1920, 1080), "DP-1": Rect2(1920, 0, 1920, 1080), "HDMI-A-1": Rect2(3840, 0, 1920, 1080)}
	func pointer_target(screen: String, p: Vector2) -> Dictionary:
		if not target.is_empty():
			return target.duplicate()
		if screen != "DP-1":
			return {}
		if Rect2(100, 100, 200, 100).has_point(p):
			return {"popup": 50, "window": 7, "surf": p - Vector2(100, 100)}
		if p.x < 1000:
			return {"window": 7, "surf": p}
		return {}
	func show_pointer(screen: String, p: Vector2, _c: Dictionary = {}) -> void:
		shown.append([screen, p])
	func hide_pointer() -> void:
		shown.append(["hidden"])

class FakeComp:
	var calls := []
	var dragging := false
	func is_drag_active() -> bool: return dragging
	func _call(c: Array) -> void:
		calls.append(c)
	func forward_pointer_motion(w, x, y): _call(["motion", w, Vector2(x, y)])
	func forward_pointer_motion_popup(p, x, y): _call(["motion_popup", p, Vector2(x, y)])
	func forward_pointer_button(w, b, d): _call(["button", w, b, d])
	func forward_pointer_button_popup(p, b, d): _call(["button_popup", p, b, d])
	func forward_pointer_axis(w, dx, dy): _call(["axis", w, dx, dy])
	func forward_pointer_axis_popup(p, dx, dy): _call(["axis_popup", p, dx, dy])
	func forward_pointer_leave(): _call(["leave"])
	func set_window_keyboard_focus(w): _call(["kbfocus", w])
	func get_window_cursor(_w) -> Dictionary: return {}

class FakeInput:
	var keys := []
	func forward_key_to_client(k: InputEventKey) -> void:
		keys.append(k.keycode)

class FakeFocus:
	var input := FakeInput.new()
	var on := false
	var removed := []
	var taken := []
	var resumed := []
	func resume_drag(p: Vector2) -> void: resumed.append(p)
	func remove_from_stack(id: int) -> void: removed.append(id)
	func take_from_screen(id: int, p: Vector2, anchor = null, drag := true) -> void: taken.append([id, p, anchor, drag])
	func can_send_to_screen(_id: int) -> bool: return true
	func window_anchor_px(_id: int) -> Vector2: return Vector2(1920, 485)
	func is_active() -> bool: return on
	func is_remote() -> bool: return false
	func get_focus_window_id() -> int: return 7

func _motion(p, rel: Vector2) -> void:
	var m := InputEventMouseMotion.new()
	m.relative = rel
	p.handle_input(m)

func _click(p, button: MouseButton, pressed: bool) -> void:
	var b := InputEventMouseButton.new()
	b.button_index = button
	b.pressed = pressed
	p.handle_input(b)

func _pointer() -> Node:
	var p = Pointer.new()
	p.screens = FakeScreens.new()
	p.compositor = FakeComp.new()
	p.focus = FakeFocus.new()
	p.can_leave = func() -> bool: return true
	add_child(p)
	p.set_process(false)
	return p

func test_entree_survol_clic_clavier() -> Variant:
	var p := _pointer()
	p._enter("DP-1", Vector2(0, 500))
	var r = Runner.assert_eq([p.active, p.compositor.calls[-1]], [true, ["motion", 7, Vector2(0, 500)]], "entrée sur DP-1")
	if r is String: return r
	_motion(p, Vector2(150, -350)) # (150, 150) : dans le menu
	r = Runner.assert_eq(p.compositor.calls[-1], ["motion_popup", 50, Vector2(50, 50)], "survol du menu")
	if r is String: return r
	_click(p, MOUSE_BUTTON_LEFT, true)
	_click(p, MOUSE_BUTTON_LEFT, false)
	r = Runner.assert_eq(p.compositor.calls.slice(-3), [["kbfocus", 7], ["button_popup", 50, 0x110, true], ["button_popup", 50, 0x110, false]], "clic dans le menu, clavier à la fenêtre")
	if r is String: return r
	var k := InputEventKey.new()
	k.keycode = KEY_A
	k.pressed = true
	r = Runner.assert_true(p.handle_input(k) and p.focus.input.keys == [KEY_A], "touche à la fenêtre cliquée")
	if r is String: return r
	# Retour vers la gauche : sortie sur l'écran du jeu, au bord droit, à la même hauteur.
	_motion(p, Vector2(-200, 0))
	r = Runner.assert_eq([p.active, p.screens.shown[-1]], [false, ["hidden"]], "retour sur l'écran du jeu, pointeur masqué")
	p.queue_free()
	return r

func test_glisser_et_ecran_suivant() -> Variant:
	var p := _pointer()
	p._enter("DP-1", Vector2(500, 500))
	_click(p, MOUSE_BUTTON_LEFT, true)
	_motion(p, Vector2(800, 0)) # (1300, 500) : hors de la fenêtre, bouton tenu
	var r = Runner.assert_eq(p.compositor.calls[-1], ["motion", 7, Vector2(1300, 500)], "glisser : la fenêtre garde le pointeur")
	if r is String: return r
	_click(p, MOUSE_BUTTON_LEFT, false)
	r = Runner.assert_eq(p.compositor.calls[-1], ["button", 7, 0x110, false], "relâché dans la fenêtre d'origine")
	if r is String: return r
	_motion(p, Vector2(700, 0)) # (2000, 500) : passe sur HDMI-A-1
	r = Runner.assert_eq([p.screen, p.pos, p.compositor.calls[-1]], ["HDMI-A-1", Vector2(80, 500), ["leave"]], "écran suivant, survol quitté")
	if r is String: return r
	_motion(p, Vector2(5000, 5000))
	r = Runner.assert_eq(p.pos, Vector2(1919, 1079), "bloqué au bord sans écran au-delà")
	p.leave_to_game()
	p.queue_free()
	return r

func test_drag_and_drop_suit_le_pointeur() -> Variant:
	var p := _pointer()
	p._enter("DP-1", Vector2(500, 500))
	_click(p, MOUSE_BUTTON_LEFT, true)
	p.compositor.dragging = true
	_motion(p, Vector2(-350, -350)) # (150, 150) : le menu devient la cible de dépôt
	var r = Runner.assert_eq(p.compositor.calls[-1], ["motion_popup", 50, Vector2(50, 50)], "cible sous le pointeur")
	if r is String: return r
	_motion(p, Vector2(1850, 0)) # (2000, 150) : passe sur HDMI-A-1, bouton tenu
	r = Runner.assert_eq([p.screen, p.compositor.calls[-1]], ["HDMI-A-1", ["leave"]], "drag vers l'écran suivant")
	if r is String: return r
	_click(p, MOUSE_BUTTON_LEFT, false)
	r = Runner.assert_eq(p.compositor.calls[-1], ["button", 7, 0x110, false], "relâché")
	p.leave_to_game()
	p.queue_free()
	return r

func test_fenetre_de_la_pile_vers_un_ecran() -> Variant:
	var p := _pointer()
	p.focus.on = true
	p.carry_to_screen(9, "DP-1", Vector2(0, 500))
	var r = Runner.assert_eq([p.focus.removed, p.screens.floats[9]], [[9], ["DP-1", Vector2(0, 485)]], "sortie de la pile")
	if r is String: return r
	_motion(p, Vector2(400, 100))
	r = Runner.assert_eq(p.screens.floats[9], ["DP-1", Vector2(400, 585)], "elle suit le pointeur")
	if r is String: return r
	_click(p, MOUSE_BUTTON_LEFT, false)
	_motion(p, Vector2(100, 0))
	r = Runner.assert_eq(p.screens.floats[9], ["DP-1", Vector2(400, 585)], "lâchée")
	if r is String: return r
	# Reprise par la barre, puis ramenée sur l'écran du jeu.
	p.screens.target = {"bar": true, "float": true, "window": 9, "surf": Vector2.ZERO}
	p._update_hover()
	p.compositor.calls.clear()
	_click(p, MOUSE_BUTTON_LEFT, true)
	r = Runner.assert_eq(p.compositor.calls, [["kbfocus", 9]], "rien n'est envoyé au client")
	if r is String: return r
	_motion(p, Vector2(-700, 0))
	r = Runner.assert_eq([p.active, p.screens.floats.has(9), p.focus.taken.size()], [false, false, 1], "retour dans la pile")
	p.queue_free()
	return r

func test_barre_fermer_et_ouverture_sur_l_ecran() -> Variant:
	var p := _pointer()
	var r = Runner.assert_true(not p.open_here(4), "pointeur sur l'écran du jeu : pas ici")
	if r is String: return r
	p._enter("DP-1", Vector2(500, 500))
	r = Runner.assert_eq([p.open_here(4), p.screens.floats[4], p.keyboard_window()], [true, ["DP-1", null], 4], "ouverte sur l'écran")
	if r is String: return r
	p.screens.target = {"bar": true, "close": true, "float": true, "window": 4, "surf": Vector2.ZERO}
	p._update_hover()
	_click(p, MOUSE_BUTTON_LEFT, true)
	_click(p, MOUSE_BUTTON_LEFT, false)
	r = Runner.assert_eq(p.screens.closed, [4], "bouton fermer")
	p.leave_to_game()
	p.queue_free()
	return r

func test_drag_and_drop_entre_ecran_du_jeu_et_secondaire() -> Variant:
	var p := _pointer()
	p.focus.on = true
	p.compositor.dragging = true
	# Venu de l'écran du jeu, relâché sur le fond d'écran : abandon, nommé à une fenêtre.
	p.enter_with_drag("DP-1", Vector2(1500, 500))
	_click(p, MOUSE_BUTTON_LEFT, false)
	var r = Runner.assert_eq(p.compositor.calls[-1], ["button", 7, 0x110, false], "relâché sur le fond")
	if r is String: return r
	p.leave_to_game()
	# Venu de l'écran du jeu, puis ramené : aucun relâchement.
	p.enter_with_drag("DP-1", Vector2(500, 500))
	p.compositor.calls.clear()
	_motion(p, Vector2(-700, 0))
	r = Runner.assert_eq([p.active, p.focus.resumed.size()], [false, 1], "retour sur l'écran du jeu")
	if r is String: return r
	r = Runner.assert_true(p.compositor.calls.filter(func(c): return c[0] == "button").is_empty(), "bouton toujours tenu")
	p.queue_free()
	return r

func test_debordements() -> Variant:
	var p := _pointer()
	p.focus.on = true
	# Barre d'une fenêtre de la pile qui déborde sur DP-1, tirée de là : elle y passe sans sauter.
	p._enter("DP-1", Vector2(40, 500))
	p.screens.target = {"bar": true, "guest": true, "window": 9, "surf": Vector2.ZERO}
	p._update_hover()
	_click(p, MOUSE_BUTTON_LEFT, true)
	var r = Runner.assert_eq([p.focus.removed, p.screens.floats[9]], [[9], ["DP-1", Vector2(0, 485)]], "même place")
	if r is String: return r
	_click(p, MOUSE_BUTTON_LEFT, false)
	p.leave_to_game()
	# Clic sur l'écran du jeu dans une flottante qui y déborde : elle rentre dans la pile.
	p.screens.over = {"id": 9, "anchor": Vector2(1900, 480)}
	_click(p, MOUSE_BUTTON_LEFT, true)
	r = Runner.assert_eq([p.screens.floats.has(9), p.focus.taken[-1][0], p.focus.taken[-1][2], p.focus.taken[-1][3]],
		[false, 9, Vector2(1900, 480), false], "reprise par la pile")
	p.queue_free()
	return r

func test_super_tab_revient_en_jeu() -> Variant:
	var p := _pointer()
	p._enter("DP-1", Vector2(500, 500))
	_click(p, MOUSE_BUTTON_LEFT, true)
	_click(p, MOUSE_BUTTON_LEFT, false)
	var k := InputEventKey.new()
	k.physical_keycode = KEY_TAB
	k.meta_pressed = true
	k.pressed = true
	var r = Runner.assert_true(InputMap.event_is_action(k, "layer_interact", true), "Super+Tab = layer_interact")
	if r is String: return r
	r = Runner.assert_eq([p.handle_input(k), p.active, p.focus.input.keys], [true, false, []], "retour en jeu, touche non envoyée à la fenêtre")
	p.queue_free()
	return r

func test_super_tab_sans_effet_en_mode_focus() -> Variant:
	var p := _pointer()
	p.focus.on = true
	p._enter("DP-1", Vector2(500, 500))
	_click(p, MOUSE_BUTTON_LEFT, true)
	_click(p, MOUSE_BUTTON_LEFT, false)
	var k := InputEventKey.new()
	k.physical_keycode = KEY_TAB
	k.meta_pressed = true
	k.pressed = true
	var r = Runner.assert_eq([p.handle_input(k), p.active, p.focus.input.keys.size()], [true, true, 1],
		"mode focus : reste sur l'écran secondaire, touche envoyée à la fenêtre")
	p.leave_to_game()
	p.queue_free()
	return r

func test_super_f_quitte_le_focus() -> Variant:
	var p := _pointer()
	p.focus.on = true
	p._enter("DP-1", Vector2(500, 500))
	_click(p, MOUSE_BUTTON_LEFT, true)
	_click(p, MOUSE_BUTTON_LEFT, false)
	var k := InputEventKey.new()
	k.physical_keycode = KEY_F
	k.meta_pressed = true
	k.pressed = true
	var r = Runner.assert_true(InputMap.event_is_action(k, "focus_window", true), "Super+F = focus_window")
	if r is String: return r
	r = Runner.assert_eq([p.handle_input(k), p.active, p.focus.input.keys], [true, false, []],
		"mode focus : retour en jeu (sortie du focus par wayland_room), touche non envoyée")
	if r is String: return r
	# Hors mode focus, Super+F est une touche pour la fenêtre.
	p.focus.on = false
	p._enter("DP-1", Vector2(500, 500))
	r = Runner.assert_eq([p.handle_input(k), p.active, p.focus.input.keys.size()], [true, true, 1], "hors focus : touche pour la fenêtre")
	p.leave_to_game()
	p.queue_free()
	return r

# Premier événement manette lié à `action` dans l'InputMap du projet, null s'il n'y en a pas.
func _joy_event(action: String, pressed: bool) -> InputEvent:
	for e in InputMap.action_get_events(action):
		if e is InputEventJoypadButton:
			var b := (e as InputEventJoypadButton).duplicate() as InputEventJoypadButton
			b.pressed = pressed
			return b
	return null

## Manette en souris : les boutons liés aux clics et à la molette agissent sur l'écran secondaire.
func test_clic_et_molette_a_la_manette() -> Variant:
	var down := _joy_event("left_click", true)
	var wheel := _joy_event("scroll_down", true)
	if down == null or wheel == null:
		return true # pas de bouton manette lié dans ce projet
	var p := _pointer()
	p._enter("DP-1", Vector2(500, 500))
	var r = Runner.assert_true(p.handle_input(down) and p.handle_input(_joy_event("left_click", false)), "clic manette consommé")
	if r is String: return r
	r = Runner.assert_eq(p.compositor.calls.slice(-2), [["button", 7, 0x110, true], ["button", 7, 0x110, false]], "clic gauche à la fenêtre")
	if r is String: return r
	p.handle_input(wheel)
	r = Runner.assert_eq(p.compositor.calls[-1], ["axis", 7, 0.0, 120.0], "molette vers le bas")
	if r is String: return r
	r = Runner.assert_eq(p._joy_scroll, 1, "molette tenue")
	if r is String: return r
	p.handle_input(_joy_event("scroll_down", false))
	r = Runner.assert_eq(p._joy_scroll, 0, "molette relâchée")
	p.queue_free()
	return r

## Retour sur l'écran du jeu : un survol recalculé ensuite (frame du stick) ne réaffiche pas le pointeur.
func test_pointeur_masque_apres_retour() -> Variant:
	var p := _pointer()
	p._enter("DP-1", Vector2(10, 500))
	p._move(Vector2(-50, 0))
	p._update_hover()
	var r = Runner.assert_eq([p.active, p.screens.shown[-1]], [false, ["hidden"]], "pointeur toujours masqué")
	p.queue_free()
	return r

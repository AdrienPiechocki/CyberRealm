extends Node
## Pointeur sur les écrans secondaires (session KMS) : la souris y passe par les
## bords qui se touchent dans la disposition des écrans (Config.screen_rects,
## réglée dans le menu pause > Display), et pilote les fenêtres qui y sont
## affichées — survol, clics, molette, menus (popups) — ; le clavier va à la
## dernière fenêtre cliquée là-bas.
##
## Le driver KMS borne le pointeur à l'écran du jeu (pas de mouvement au-delà du
## bord) : quand un pointeur visible (mode Tab, mode focus) touche un bord donnant
## sur un écran secondaire, le jeu passe en souris capturée (mouvements bruts) et
## déplace un pointeur virtuel, dessiné sur cet écran (secondary_screens.gd). En
## revenant par un bord donnant sur l'écran du jeu, la souris y est replacée et
## retrouve son mode. Pendant ce temps le jeu est gelé (wayland_room, player.gd).
##
## Créé par wayland_room.gd et placé en dernier enfant de la racine : son _input
## passe avant celui des menus du jeu et de la scène. Les menus restent utilisables :
## la souris libre (menu ouvert, mode Tab, mode focus) peut aller sur tous les écrans.
##
## Jeu FPS sur un écran secondaire : quand la fenêtre cliquée verrouille le pointeur, la souris
## lui est capturée comme en mode focus (voir _locked_wid).

const Config := preload("res://scripts/secondary_screen_config.gd")
const StickCursor := preload("res://scripts/input/stick_cursor.gd")
## Curseur au stick : vitesse (px/s, comme le mode focus) et répétition de la molette tenue (gâchettes hautes).
const STICK_SPEED := 700.0
const STICK_SCROLL_REPEAT := 0.08
## Actions manette rejouées comme des boutons de souris sur l'écran secondaire.
const JOY_CLICK_ACTIONS := {"left_click": BTN_LEFT, "right_click": BTN_RIGHT, "middle_click": BTN_MIDDLE}
const BTN_LEFT := 0x110
const BTN_RIGHT := 0x111
const BTN_MIDDLE := 0x112
const WHEEL_STEP := 120.0

var screens: Object = null    # secondary_screens.gd
var compositor: Object = null
var focus: Object = null      # focus_mode.gd : clavier (touches mortes, AZERTY) et retour du clavier en sortie
var player: Object = null
var layers: Object = null     # layer_surfaces.gd : position du curseur au stick du mode Tab
## Callable() -> bool : le pointeur peut-il quitter l'écran du jeu (aucun menu ouvert, pas verrouillé…).
var can_leave: Callable

var active := false
var screen := ""              # écran secondaire où est le pointeur
var pos := Vector2.ZERO       # position sur cet écran (px logiques)
var _prev_mouse_mode := Input.MOUSE_MODE_VISIBLE
var _hover: Dictionary = {}   # cible survolée (secondary_screens.pointer_target)
var _pressed: Dictionary = {} # bouton evdev -> cible au moment de l'appui (le relâchement y retourne)
var _keyboard_wid := -1       # fenêtre qui reçoit le clavier (dernière cliquée)
var _left_at := Vector2.ZERO  # point de l'écran du jeu d'où le pointeur est parti
## Fenêtre qui a verrouillé le pointeur (jeu FPS, zwp_pointer_constraints_v1::lock_pointer), -1 : aucune.
## Comme en mode focus : la souris ne déplace plus le pointeur virtuel (masqué), ses mouvements partent
## en relatif à cette fenêtre, et boutons/molette lui reviennent. On en sort quand le jeu relâche le
## verrou, ou par Super+Tab / Super+F (retour sur l'écran du jeu).
var _locked_wid := -1
## Fenêtre flottante déplacée par sa barre de titre : {wid, offset (ancre - pointeur)}, {} : aucune.
var _drag: Dictionary = {}
## Molette tenue à la manette : 0 aucune, -1 haut, 1 bas ; délai avant le prochain cran.
var _joy_scroll := 0
var _joy_scroll_wait := 0.0

func _process(delta: float) -> void:
	if screens == null:
		return
	if active:
		if not can_leave.call():
			leave_to_game() # session verrouillée, overlay qui prend le clavier…
			return
		# Un menu du jeu s'est ouvert ou fermé entre-temps (manette, clavier) et a changé le mode de la souris :
		# c'est celui à rendre au retour ; ici elle reste capturée.
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			_prev_mouse_mode = Input.mouse_mode
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		# Verrou perdu sans signal (constraint détruit pendant un changement d'écran…) : resynchroniser.
		if _locked_wid != -1 and not compositor.is_window_pointer_locked(_locked_wid):
			_unlock()
		if _locked_wid == -1:
			_process_stick(delta)
			if not active:
				return # revenu sur l'écran du jeu au stick : le pointeur y est déjà masqué
			_update_hover() # la fenêtre sous le pointeur peut changer sans que la souris bouge
		return
	# Une fenêtre de la pile du mode focus tenue par sa barre peut passer, bouton enfoncé.
	var carried := _focus_drag()
	if not can_leave.call() or Input.mouse_mode == Input.MOUSE_MODE_CAPTURED \
			or (Input.get_mouse_button_mask() != 0 and carried == -1 and not compositor.is_drag_active()):
		return
	var game := Vector2(DisplayServer.screen_get_size(0))
	var m := Vector2(DisplayServer.mouse_get_position())
	var probe := m
	if m.x <= 0.0:
		probe.x = -1.0
	elif m.x >= game.x - 1.0:
		probe.x = game.x
	if m.y <= 0.0:
		probe.y = -1.0
	elif m.y >= game.y - 1.0:
		probe.y = game.y
	if probe == m:
		return
	var rects: Dictionary = screens.screen_layout()
	var target = Config.screen_at(rects, probe)
	if target is String and target != "":
		var p: Vector2 = probe - (rects[target] as Rect2).position
		if compositor.is_drag_active():
			enter_with_drag(target, p)
		elif carried == -1:
			_enter(target, p)
		elif focus.can_send_to_screen(carried):
			carry_to_screen(carried, target, p)

# Fenêtre flottante de la pile en cours de déplacement, -1 : aucune.
func _focus_drag() -> int:
	if focus == null or not focus.is_active() or focus.is_remote():
		return -1
	var wid = focus.get("window_move_id")
	return wid if wid is int else -1

## Glisser-déposer commencé sur l'écran du jeu : il continue sur `screen_name`, bouton
## gauche tenu (le relâchement ira à ce qui est alors sous le pointeur).
func enter_with_drag(screen_name: String, p: Vector2) -> void:
	_pressed[BTN_LEFT] = {"drag": true, "window": -1}
	_enter(screen_name, p)

## La fenêtre `wid`, tenue par sa barre, quitte la pile et suit le pointeur sur `screen_name`.
func carry_to_screen(wid: int, screen_name: String, p: Vector2) -> void:
	# D'abord la sortie de la pile : elle redonne souris et clavier à la fenêtre du dessous.
	var offset := _stack_offset(wid, screen_name, p)
	focus.remove_from_stack(wid)
	_enter(screen_name, p)
	_hold_float(wid, offset)

# Écart entre le haut de la barre d'une fenêtre de la pile et le pointeur en `p` sur
# `screen_name` : gardé en passant d'un écran à l'autre, la fenêtre ne saute pas.
func _stack_offset(wid: int, screen_name: String, p: Vector2) -> Vector2:
	var here: Rect2 = screens.screen_layout()[screen_name]
	return focus.window_anchor_px(wid) - (here.position + p)

# La fenêtre flotte sur l'écran du pointeur et le suit.
func _hold_float(wid: int, offset: Vector2) -> void:
	if screens.float_window(wid, screen, pos + offset):
		_drag = {"wid": wid, "offset": offset}
		_take_keyboard(wid)
		_update_hover()

## Fenêtre ouverte pendant le mode focus avec le pointeur ici : elle flotte sur cet écran.
func open_here(wid: int) -> bool:
	if not active or not screens.float_window(wid, screen):
		return false
	_take_keyboard(wid)
	return true

func _take_keyboard(wid: int) -> void:
	_keyboard_wid = wid
	compositor.set_window_keyboard_focus(wid)

func _enter(screen_name: String, p: Vector2) -> void:
	active = true
	screen = screen_name
	pos = p
	_left_at = Vector2(DisplayServer.mouse_get_position())
	_prev_mouse_mode = Input.mouse_mode
	# Mode focus : son curseur (celui de l'app, dessiné en overlay) resterait figé sur l'écran du jeu.
	if focus != null and focus.get("cursor_overlay") != null:
		focus.cursor_overlay.visible = false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if player != null:
		player.secondary_pointer_active = true
	_update_hover()

## Retour sur l'écran du jeu : en `game_pos` (sinon là où la souris l'avait quitté).
func leave_to_game(game_pos = null) -> void:
	if not active:
		return
	for btn in _pressed.keys():
		_send_button(_release_target(_pressed[btn]), btn, false)
	_pressed.clear()
	_drag = {}
	_joy_scroll = 0
	_set_hover({})
	_locked_wid = -1
	screens.hide_pointer()
	active = false
	Input.mouse_mode = _prev_mouse_mode
	if game_pos is Vector2:
		var game := Vector2(DisplayServer.screen_get_size(0))
		var at: Vector2 = game_pos.clamp(Vector2.ZERO, game - Vector2.ONE)
		Input.warp_mouse(at)
		# Le warp n'émet pas de mouvement : le curseur au stick (mode focus, mode Tab) repartirait de
		# son ancienne position.
		var vp_pos: Vector2 = get_viewport().get_final_transform().affine_inverse() * at
		if focus != null:
			focus.set("mouse_pos", vp_pos)
		if layers != null:
			layers.set("_cursor_pos", vp_pos)
	if player != null:
		player.secondary_pointer_active = false
	# Le clavier revient à la fenêtre du mode focus (sinon il resterait à celle de l'écran secondaire).
	if focus != null and focus.is_active() and not focus.is_remote() and focus.get_focus_window_id() != -1:
		compositor.set_window_keyboard_focus(focus.get_focus_window_id())

func _input(event: InputEvent) -> void:
	if handle_input(event):
		get_viewport().set_input_as_handled()

## Événement d'entrée pendant que le pointeur est sur un écran secondaire : renvoie
## true s'il est consommé (toujours, sauf le clavier sans fenêtre cliquée).
func handle_input(event: InputEvent) -> bool:
	if not active:
		_adopt_overflow(event)
		return false
	if _joy_button(event):
		return true
	if event is InputEventMouseMotion:
		var rel := (event as InputEventMouseMotion).relative
		if _locked_wid != -1:
			# Pointeur verrouillé : uniquement du relatif (contrat zwp_pointer_constraints_v1), pas d'absolu.
			compositor.forward_pointer_relative_motion(_locked_wid, rel.x, rel.y, rel.x, rel.y)
		else:
			_move(rel)
		return true
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_LEFT:
				_button(BTN_LEFT, mb.pressed)
			MOUSE_BUTTON_RIGHT:
				_button(BTN_RIGHT, mb.pressed)
			MOUSE_BUTTON_MIDDLE:
				_button(BTN_MIDDLE, mb.pressed)
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					_axis(0, -WHEEL_STEP if mb.button_index == MOUSE_BUTTON_WHEEL_UP else WHEEL_STEP)
			MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT:
				if mb.pressed:
					_axis(1, -WHEEL_STEP if mb.button_index == MOUSE_BUTTON_WHEEL_LEFT else WHEEL_STEP)
		return true
	if event is InputEventKey:
		var key := event as InputEventKey
		# Super+Tab (layer_interact) : retour en jeu, sans passer la touche à la fenêtre — en mode Tab
		# seulement. Le même appui est ensuite vu par wayland_room._process (pointeur revenu), qui quitte le
		# mode Tab : la souris redevient la caméra. En mode focus, c'est une touche comme une autre (envoyée à
		# la fenêtre cliquée) : on revient par le bord de l'écran.
		if key.pressed and not key.echo and InputMap.event_is_action(key, "layer_interact", true) \
				and not (focus != null and focus.is_active()):
			leave_to_game(_left_at)
			return true
		# Super+F (focus_window) en mode focus : quitte le focus. Même principe : le pointeur revient sur
		# l'écran du jeu, puis wayland_room._process voit l'appui et sort du mode focus.
		if key.pressed and not key.echo and InputMap.event_is_action(key, "focus_window", true) \
				and focus != null and focus.is_active():
			leave_to_game(_left_at)
			return true
		if _keyboard_wid == -1:
			return false
		focus.input.forward_key_to_client(key)
		return true
	return event is InputEventMouse

# Manette en souris : le stick gauche déplace le pointeur (et le ramène sur l'écran du jeu par
# les bords, comme la souris) ; la molette tenue se répète.
func _process_stick(delta: float) -> void:
	var v := StickCursor.vector()
	if v != Vector2.ZERO:
		_move(v * v.length() * STICK_SPEED * delta)
		if not active:
			return
	if _joy_scroll != 0:
		_joy_scroll_wait -= delta
		if _joy_scroll_wait <= 0.0:
			_joy_scroll_wait = STICK_SCROLL_REPEAT
			_axis(0, _joy_scroll * WHEEL_STEP)

# Bouton de manette lié à un clic ou à la molette : rejoué ici. true s'il est consommé.
func _joy_button(event: InputEvent) -> bool:
	if not (event is InputEventJoypadButton or event is InputEventJoypadMotion) or _locked_wid != -1:
		return false
	for action: String in JOY_CLICK_ACTIONS:
		if InputMap.event_is_action(event, action, true):
			if event.is_action_pressed(action, false, true):
				_button(JOY_CLICK_ACTIONS[action], true)
			elif event.is_action_released(action, true):
				_button(JOY_CLICK_ACTIONS[action], false)
			return true
	for action: String in ["scroll_up", "scroll_down"]:
		if InputMap.event_is_action(event, action, true):
			var dir := -1 if action == "scroll_up" else 1
			if event.is_action_pressed(action, false, true):
				_joy_scroll = dir
				_joy_scroll_wait = STICK_SCROLL_REPEAT
				_axis(0, dir * WHEEL_STEP)
			elif event.is_action_released(action, true) and _joy_scroll == dir:
				_joy_scroll = 0
			return true
	return false

# Clic sur l'écran du jeu dans la partie qui y déborde d'une fenêtre flottante : elle
# rentre dans la pile à la même place, avant que le mode focus ne lise le clic.
func _adopt_overflow(event: InputEvent) -> void:
	if not event is InputEventMouseButton or not event.pressed \
			or not (event as InputEventMouseButton).button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		return
	if screens == null or focus == null or not focus.is_active() or focus.is_remote() \
			or Input.mouse_mode == Input.MOUSE_MODE_CAPTURED or not can_leave.call():
		return
	var p: Vector2 = get_viewport().get_final_transform() * (event as InputEventMouseButton).position
	var hit: Dictionary = screens.game_float_at(p)
	if hit.is_empty():
		return
	screens.unfloat(hit["id"])
	focus.take_from_screen(hit["id"], p, hit["anchor"], false)

# Déplacement relatif : changement d'écran par les bords qui se touchent.
func _move(rel: Vector2) -> void:
	var rects: Dictionary = screens.screen_layout()
	if not rects.has(screen):
		leave_to_game()
		return
	var here: Rect2 = rects[screen]
	var g := here.position + pos + rel
	if not here.has_point(g):
		var other = Config.screen_at(rects, g)
		var dragging: bool = compositor.is_drag_active()
		if other is String and other == "" and (dragging or not _pressed.size()):
			var game: Rect2 = rects[""]
			if dragging:
				_drag_to_game(_inside_game(g, game))
				return
			if _drag.is_empty():
				leave_to_game(g - game.position)
				return
			# Fenêtre tenue : elle revient dans la pile, s'il y en a encore une.
			if focus != null and focus.is_active() and not focus.is_remote():
				_carry_to_game(_inside_game(g, game))
				return
		if other is String and other != "" and (not _pressed.size() or dragging):
			screen = other
			here = rects[other]
		g = g.clamp(here.position, here.end - Vector2.ONE)
	pos = g - here.position
	if not _drag.is_empty():
		screens.move_float(_drag["wid"], screen, pos + (_drag["offset"] as Vector2))
	_update_hover()

# Point de l'écran du jeu, à l'écart de ses bords (sinon le pointeur repartirait aussitôt).
static func _inside_game(g: Vector2, game: Rect2) -> Vector2:
	return g.clamp(game.position + Vector2.ONE * 2.0, game.end - Vector2.ONE * 3.0) - game.position

# Glisser-déposer ramené sur l'écran du jeu : le bouton reste tenu, rien n'est relâché.
func _drag_to_game(game_pos: Vector2) -> void:
	_pressed.clear()
	leave_to_game(game_pos)
	if focus != null and focus.is_active() and not focus.is_remote():
		focus.resume_drag(game_pos)

func _carry_to_game(game_pos: Vector2) -> void:
	var wid: int = _drag["wid"]
	var anchor: Vector2 = game_pos + (_drag["offset"] as Vector2)
	screens.unfloat(wid)
	leave_to_game(game_pos)
	focus.take_from_screen(wid, game_pos, anchor)

func _update_hover() -> void:
	if not active:
		return # pointeur revenu sur l'écran du jeu : rien à réafficher ici
	if not _drag.is_empty():
		_set_hover({})
		screens.show_pointer(screen, pos, {})
		return
	var t: Dictionary = screens.pointer_target(screen, pos)
	# Bouton enfoncé : la fenêtre (ou le menu) qui l'a reçu garde le pointeur (glisser une sélection…).
	# Sauf pendant un drag-and-drop : la cible de dépôt est la surface sous le pointeur.
	if not _pressed.is_empty() and not compositor.is_drag_active() and not _pressed.values()[0].has("drag"):
		var held: Dictionary = _pressed.values()[0]
		if not t.is_empty() and _same_surface(t, held):
			pass
		else:
			t = _project(held)
	_set_hover(t)
	if not t.is_empty() and not t.has("bar"):
		var surf: Vector2 = t["surf"]
		if t.has("popup"):
			compositor.forward_pointer_motion_popup(t["popup"], surf.x, surf.y)
		else:
			compositor.forward_pointer_motion(t["window"], surf.x, surf.y)
	var cursor: Dictionary = compositor.get_window_cursor(int(t["window"])) if not t.is_empty() and not t.has("bar") else {}
	screens.show_pointer(screen, pos, cursor)

# Cible tenue (bouton enfoncé) hors de sa surface : coordonnées prolongées depuis le dernier point connu.
func _project(held: Dictionary) -> Dictionary:
	var t := held.duplicate()
	var last: Dictionary = _hover if _same_surface(_hover, held) else held
	t["surf"] = (last["surf"] as Vector2) + (pos - (last.get("at", pos) as Vector2))
	return t

static func _same_surface(a: Dictionary, b: Dictionary) -> bool:
	if a.is_empty() or b.is_empty():
		return false
	return a.get("popup", -1) == b.get("popup", -1) and a.get("window", -1) == b.get("window", -1)

func _set_hover(t: Dictionary) -> void:
	if not t.is_empty():
		t["at"] = pos
	var old := _hover
	_hover = t
	# Plus rien sous le pointeur : la fenêtre quittée cesse de voir le survol.
	if not old.is_empty() and not old.has("bar") and (t.is_empty() or t.has("bar")):
		compositor.forward_pointer_leave()

func _button(btn: int, pressed: bool) -> void:
	if not _drag.is_empty():
		if btn == BTN_LEFT and not pressed:
			_drag = {}
			_update_hover()
		return
	if pressed:
		if _hover.is_empty():
			return
		if _hover.has("float"):
			screens.raise_float(int(_hover["window"]))
		# Barre de titre : fermer ou déplacer, rien pour le client.
		if _hover.has("bar"):
			if btn == BTN_LEFT:
				var bar_wid := int(_hover["window"])
				if _hover.has("guest"):
					# Débordement d'une fenêtre de la pile : tirée d'ici, elle passe sur cet écran.
					if focus.can_send_to_screen(bar_wid):
						var offset := _stack_offset(bar_wid, screen, pos)
						focus.remove_from_stack(bar_wid)
						_hold_float(bar_wid, offset)
				elif _hover.has("close"):
					screens.close_float(bar_wid)
				else:
					_take_keyboard(bar_wid)
					_drag = {"wid": bar_wid, "offset": screens.float_anchor(bar_wid, screen) - pos}
			return
		_pressed[btn] = _hover.duplicate()
		var wid := int(_hover["window"])
		if wid != _keyboard_wid:
			_keyboard_wid = wid
			compositor.set_window_keyboard_focus(wid)
		_send_button(_hover, btn, true)
		if focus != null and not _hover.has("popup"):
			focus.windows.window_interacted.emit(wid)
		# Clic dans un jeu qui a déjà verrouillé le pointeur (SDL le demande souvent dès son démarrage,
		# avant qu'on ne clique dedans) : capture immédiate, comme à l'entrée en mode focus.
		if _locked_wid == -1 and not _hover.has("popup") and compositor.is_window_pointer_locked(wid):
			_lock(wid)
	elif _pressed.has(btn):
		_send_button(_release_target(_pressed[btn]), btn, false)
		_pressed.erase(btn)

# Glisser-déposer venu de l'écran du jeu : aucune cible d'appui ici. Le seat route le
# relâchement vers ce qui a le focus du glisser ; il faut seulement nommer une fenêtre
# (sans elle, le compositeur le prendrait pour un dépôt de fichiers dans le monde).
func _release_target(t: Dictionary) -> Dictionary:
	if not t.has("drag"):
		return t
	return _hover if not _hover.is_empty() else {"window": screens.any_window_id()}

func _send_button(t: Dictionary, btn: int, pressed: bool) -> void:
	if t.has("popup"):
		compositor.forward_pointer_button_popup(t["popup"], btn, pressed)
	else:
		compositor.forward_pointer_button(t["window"], btn, pressed)

# axis 0 : vertical, 1 : horizontal.
func _axis(axis: int, amount: float) -> void:
	if _hover.is_empty() or _hover.has("bar"):
		return
	var dx := amount if axis == 1 else 0.0
	var dy := amount if axis == 0 else 0.0
	if _hover.has("popup"):
		compositor.forward_pointer_axis_popup(_hover["popup"], dx, dy)
	else:
		compositor.forward_pointer_axis(_hover["window"], dx, dy)

## Signal pointer_lock_changed du compositeur : la fenêtre cliquée sur l'écran secondaire verrouille
## (jeu FPS qui passe en vue souris) ou relâche (menu ouvert) le pointeur.
func on_pointer_lock_changed(wid: int, locked: bool) -> void:
	if not active:
		return
	if locked and wid == _keyboard_wid and _locked_wid == -1:
		_lock(wid)
	elif not locked and wid == _locked_wid:
		_unlock()

func _lock(wid: int) -> void:
	_locked_wid = wid
	# Boutons et molette vont au jeu, même si le pointeur virtuel survolait un de ses menus.
	if int(_hover.get("window", -1)) != wid or _hover.has("popup"):
		_hover = {"window": wid, "surf": Vector2.ZERO, "at": pos}
	screens.hide_pointer()

func _unlock() -> void:
	_locked_wid = -1
	_update_hover() # le pointeur virtuel réapparaît là où il était

## Fenêtre qui reçoit le clavier sur les écrans secondaires (-1 : aucune).
func keyboard_window() -> int:
	return _keyboard_wid

## Fenêtre fermée : elle ne reçoit plus rien.
func on_window_unmapped(wid: int) -> void:
	if int(_drag.get("wid", -1)) == wid:
		_drag = {}
	if _keyboard_wid == wid:
		_keyboard_wid = -1
	if _locked_wid == wid:
		_locked_wid = -1
		if active:
			_update_hover()
	if int(_hover.get("window", -1)) == wid:
		_hover = {}
	for btn in _pressed.keys():
		if int(_pressed[btn].get("window", -1)) == wid:
			_pressed.erase(btn)

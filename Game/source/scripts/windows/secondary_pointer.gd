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
const BTN_LEFT := 0x110
const BTN_RIGHT := 0x111
const BTN_MIDDLE := 0x112
const WHEEL_STEP := 120.0

var screens: Object = null    # secondary_screens.gd
var compositor: Object = null
var focus: Object = null      # focus_mode.gd : clavier (touches mortes, AZERTY) et retour du clavier en sortie
var player: Object = null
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

func _process(_delta: float) -> void:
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
			_update_hover() # la fenêtre sous le pointeur peut changer sans que la souris bouge
		return
	if not can_leave.call() or Input.mouse_mode == Input.MOUSE_MODE_CAPTURED \
			or Input.get_mouse_button_mask() != 0:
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
		_enter(target, probe - (rects[target] as Rect2).position)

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
		_send_button(_pressed[btn], btn, false)
	_pressed.clear()
	_set_hover({})
	_locked_wid = -1
	screens.hide_pointer()
	active = false
	Input.mouse_mode = _prev_mouse_mode
	if game_pos is Vector2:
		var game := Vector2(DisplayServer.screen_get_size(0))
		Input.warp_mouse(game_pos.clamp(Vector2.ZERO, game - Vector2.ONE))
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
		return false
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
		if other is String and other == "" and not _pressed.size():
			leave_to_game(g - (rects[""] as Rect2).position)
			return
		if other is String and other != "" and not _pressed.size():
			screen = other
			here = rects[other]
		g = g.clamp(here.position, here.end - Vector2.ONE)
	pos = g - here.position
	_update_hover()

func _update_hover() -> void:
	var t: Dictionary = screens.pointer_target(screen, pos)
	# Bouton enfoncé : la fenêtre (ou le menu) qui l'a reçu garde le pointeur (glisser une sélection…).
	if not _pressed.is_empty():
		var held: Dictionary = _pressed.values()[0]
		if not t.is_empty() and _same_surface(t, held):
			pass
		else:
			t = _project(held)
	_set_hover(t)
	if not t.is_empty():
		var surf: Vector2 = t["surf"]
		if t.has("popup"):
			compositor.forward_pointer_motion_popup(t["popup"], surf.x, surf.y)
		else:
			compositor.forward_pointer_motion(t["window"], surf.x, surf.y)
	var cursor: Dictionary = compositor.get_window_cursor(int(t["window"])) if not t.is_empty() else {}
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
	if not old.is_empty() and t.is_empty():
		compositor.forward_pointer_leave()

func _button(btn: int, pressed: bool) -> void:
	if pressed:
		if _hover.is_empty():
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
		_send_button(_pressed[btn], btn, false)
		_pressed.erase(btn)

func _send_button(t: Dictionary, btn: int, pressed: bool) -> void:
	if t.has("popup"):
		compositor.forward_pointer_button_popup(t["popup"], btn, pressed)
	else:
		compositor.forward_pointer_button(t["window"], btn, pressed)

# axis 0 : vertical, 1 : horizontal.
func _axis(axis: int, amount: float) -> void:
	if _hover.is_empty():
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

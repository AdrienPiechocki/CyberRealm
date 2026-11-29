extends GameMenu
class_name VirtualKeyboard
## Clavier virtuel on-screen, pilotable à la souris et au D-PAD.
## Le layout est synchronisé avec les paramètres de clavier du jeu.
## Les key events sont forwardés au compositor via forward_keyboard_key().

signal keyboard_closed()

var _compositor: Node = null
var _pause_menu: Node = null
var _radial_menu: PanelContainer = null
var _container: VBoxContainer
var _title_label: Label
var _shift_locked := false
var _ctrl_locked := false
var _alt_locked := false
var _key_buttons: Array[Button] = []
var _target_line_edit: LineEdit = null
# ── Key repeat (maintien d'une touche clavier/d'un bouton pad) ───────────
const REPEAT_DELAY := 0.4
const REPEAT_INTERVAL := 0.033
var _held_btn: Button = null
var _held_pad: int = -1
var _held_pad_device: int = -1
var _held_kc: int = -1
var _held_elapsed := 0.0
var _did_first_repeat := false

# ── Layout data : physical keycode → {normal, shift} label ──────────────
# Les keycodes sont les positions physiques (US QWERTY = référence).
# Le label est le caractère produit par XKB avec le layout actif.

const LAYOUTS := {
	"fr": {
		"label": "Français (AZERTY)",
		# Row 0: number row
		KEY_QUOTELEFT: {"n": "<", "s": ">"},
		KEY_1: {"n": "&", "s": "1"},
		KEY_2: {"n": "é", "s": "2"},
		KEY_3: {"n": "\"", "s": "3"},
		KEY_4: {"n": "'", "s": "4"},
		KEY_5: {"n": "(", "s": "5"},
		KEY_6: {"n": "-", "s": "6"},
		KEY_7: {"n": "è", "s": "7"},
		KEY_8: {"n": "_", "s": "8"},
		KEY_9: {"n": "ç", "s": "9"},
		KEY_0: {"n": "à", "s": "0"},
		KEY_MINUS: {"n": ")", "s": "°"},
		KEY_EQUAL: {"n": "=", "s": "+"},
		# Row 1: top letter row
		KEY_Q: {"n": "a", "s": "A"},
		KEY_W: {"n": "z", "s": "Z"},
		KEY_E: {"n": "e", "s": "E"},
		KEY_R: {"n": "r", "s": "R"},
		KEY_T: {"n": "t", "s": "T"},
		KEY_Y: {"n": "y", "s": "Y"},
		KEY_U: {"n": "u", "s": "U"},
		KEY_I: {"n": "i", "s": "I"},
		KEY_O: {"n": "o", "s": "O"},
		KEY_P: {"n": "p", "s": "P"},
		KEY_BRACKETLEFT: {"n": "^", "s": "¨"},
		KEY_BRACKETRIGHT: {"n": "$", "s": "£"},
		# Row 2: home row
		KEY_A: {"n": "q", "s": "Q"},
		KEY_S: {"n": "s", "s": "S"},
		KEY_D: {"n": "d", "s": "D"},
		KEY_F: {"n": "f", "s": "F"},
		KEY_G: {"n": "g", "s": "G"},
		KEY_H: {"n": "h", "s": "H"},
		KEY_J: {"n": "j", "s": "J"},
		KEY_K: {"n": "k", "s": "K"},
		KEY_L: {"n": "l", "s": "L"},
		KEY_SEMICOLON: {"n": "m", "s": "M"},
		KEY_APOSTROPHE: {"n": "ù", "s": "%"},
		# Row 3: bottom row
		KEY_Z: {"n": "w", "s": "W"},
		KEY_X: {"n": "x", "s": "X"},
		KEY_C: {"n": "c", "s": "C"},
		KEY_V: {"n": "v", "s": "V"},
		KEY_B: {"n": "b", "s": "B"},
		KEY_N: {"n": "n", "s": "N"},
		KEY_M: {"n": ",", "s": "?"},
		KEY_COMMA: {"n": ";", "s": "."},
		KEY_PERIOD: {"n": ":", "s": "/"},
		KEY_SLASH: {"n": "!", "s": "§"},
	},
	"us": {
		"label": "US (QWERTY)",
		KEY_QUOTELEFT: {"n": "`", "s": "~"},
		KEY_1: {"n": "1", "s": "!"},
		KEY_2: {"n": "2", "s": "@"},
		KEY_3: {"n": "3", "s": "#"},
		KEY_4: {"n": "4", "s": "$"},
		KEY_5: {"n": "5", "s": "%"},
		KEY_6: {"n": "6", "s": "^"},
		KEY_7: {"n": "7", "s": "&"},
		KEY_8: {"n": "8", "s": "*"},
		KEY_9: {"n": "9", "s": "("},
		KEY_0: {"n": "0", "s": ")"},
		KEY_MINUS: {"n": "-", "s": "_"},
		KEY_EQUAL: {"n": "=", "s": "+"},
		KEY_Q: {"n": "q", "s": "Q"},
		KEY_W: {"n": "w", "s": "W"},
		KEY_E: {"n": "e", "s": "E"},
		KEY_R: {"n": "r", "s": "R"},
		KEY_T: {"n": "t", "s": "T"},
		KEY_Y: {"n": "y", "s": "Y"},
		KEY_U: {"n": "u", "s": "U"},
		KEY_I: {"n": "i", "s": "I"},
		KEY_O: {"n": "o", "s": "O"},
		KEY_P: {"n": "p", "s": "P"},
		KEY_BRACKETLEFT: {"n": "[", "s": "{"},
		KEY_BRACKETRIGHT: {"n": "]", "s": "}"},
		KEY_A: {"n": "a", "s": "A"},
		KEY_S: {"n": "s", "s": "S"},
		KEY_D: {"n": "d", "s": "D"},
		KEY_F: {"n": "f", "s": "F"},
		KEY_G: {"n": "g", "s": "G"},
		KEY_H: {"n": "h", "s": "H"},
		KEY_J: {"n": "j", "s": "J"},
		KEY_K: {"n": "k", "s": "K"},
		KEY_L: {"n": "l", "s": "L"},
		KEY_SEMICOLON: {"n": ";", "s": ":"},
		KEY_APOSTROPHE: {"n": "'", "s": "\""},
		KEY_Z: {"n": "z", "s": "Z"},
		KEY_X: {"n": "x", "s": "X"},
		KEY_C: {"n": "c", "s": "C"},
		KEY_V: {"n": "v", "s": "V"},
		KEY_B: {"n": "b", "s": "B"},
		KEY_N: {"n": "n", "s": "N"},
		KEY_M: {"n": "m", "s": "M"},
		KEY_COMMA: {"n": ",", "s": "<"},
		KEY_PERIOD: {"n": ".", "s": ">"},
		KEY_SLASH: {"n": "/", "s": "?"},
	},
	"de": {
		"label": "Deutsch (QWERTZ)",
		KEY_QUOTELEFT: {"n": "^", "s": "°"},
		KEY_1: {"n": "1", "s": "!"},
		KEY_2: {"n": "2", "s": "\""},
		KEY_3: {"n": "3", "s": "§"},
		KEY_4: {"n": "4", "s": "$"},
		KEY_5: {"n": "5", "s": "%"},
		KEY_6: {"n": "6", "s": "&"},
		KEY_7: {"n": "7", "s": "/"},
		KEY_8: {"n": "8", "s": "("},
		KEY_9: {"n": "9", "s": ")"},
		KEY_0: {"n": "0", "s": "="},
		KEY_MINUS: {"n": "ß", "s": "?"},
		KEY_EQUAL: {"n": "´", "s": "`"},
		KEY_Q: {"n": "q", "s": "Q"},
		KEY_W: {"n": "w", "s": "W"},
		KEY_E: {"n": "e", "s": "E"},
		KEY_R: {"n": "r", "s": "R"},
		KEY_T: {"n": "t", "s": "T"},
		KEY_Z: {"n": "z", "s": "Z"},
		KEY_U: {"n": "u", "s": "U"},
		KEY_I: {"n": "i", "s": "I"},
		KEY_O: {"n": "o", "s": "O"},
		KEY_P: {"n": "p", "s": "P"},
		KEY_BRACKETLEFT: {"n": "ü", "s": "Ü"},
		KEY_BRACKETRIGHT: {"n": "+", "s": "*"},
		KEY_A: {"n": "a", "s": "A"},
		KEY_S: {"n": "s", "s": "S"},
		KEY_D: {"n": "d", "s": "D"},
		KEY_F: {"n": "f", "s": "F"},
		KEY_G: {"n": "g", "s": "G"},
		KEY_H: {"n": "h", "s": "H"},
		KEY_J: {"n": "j", "s": "J"},
		KEY_K: {"n": "k", "s": "K"},
		KEY_L: {"n": "l", "s": "L"},
		KEY_SEMICOLON: {"n": "ö", "s": "Ö"},
		KEY_APOSTROPHE: {"n": "ä", "s": "Ä"},
		KEY_Y: {"n": "y", "s": "Y"},
		KEY_X: {"n": "x", "s": "X"},
		KEY_C: {"n": "c", "s": "C"},
		KEY_V: {"n": "v", "s": "V"},
		KEY_B: {"n": "b", "s": "B"},
		KEY_N: {"n": "n", "s": "N"},
		KEY_M: {"n": "m", "s": "M"},
		KEY_COMMA: {"n": ",", "s": ";"},
		KEY_PERIOD: {"n": ".", "s": ":"},
		KEY_SLASH: {"n": "-", "s": "_"},
	},
}

# Row definitions by physical keycode positions
const ROWS := [
	# Row 0: numbers
	[KEY_QUOTELEFT, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0, KEY_MINUS, KEY_EQUAL, KEY_BACKSPACE],
	# Row 1: top letters
	[KEY_TAB, KEY_Q, KEY_W, KEY_E, KEY_R, KEY_T, KEY_Y, KEY_U, KEY_I, KEY_O, KEY_P, KEY_BRACKETLEFT, KEY_BRACKETRIGHT],
	# Row 2: home row
	[KEY_A, KEY_S, KEY_D, KEY_F, KEY_G, KEY_H, KEY_J, KEY_K, KEY_L, KEY_SEMICOLON, KEY_APOSTROPHE, KEY_ENTER],
	# Row 3: bottom row
	[KEY_SHIFT, KEY_Z, KEY_X, KEY_C, KEY_V, KEY_B, KEY_N, KEY_M, KEY_COMMA, KEY_PERIOD, KEY_SLASH, KEY_SHIFT],
	# Row 4: modifiers
	[KEY_CTRL, KEY_ALT, KEY_SPACE, KEY_ALT, KEY_CTRL],
]

const SPECIAL_LABELS := {
	KEY_BACKSPACE: "⌫",
	KEY_TAB: "⇥",
	KEY_ENTER: "↵",
	KEY_SHIFT: "⇧",
	KEY_CTRL: "Ctrl",
	KEY_ALT: "Alt",
	KEY_SPACE: "─────",
}

const MODIFIER_KEYS := [KEY_SHIFT, KEY_CTRL, KEY_ALT]

# ── Raccourcis manette (sans sélectionner de touche) ───────────────────
# Stick droit : flèches (répétées au maintien, même cadence que les touches) ; RT : ENTER. Les modificateurs verrouillés
# s'appliquent (SHIFT + flèche : sélection). Le stick droit ne pilote plus la caméra tant que le clavier est affiché
# (player.gd).
const ARROW_STICK_DEADZONE := 0.6
const RT_PRESS := 0.6
const RT_RELEASE := 0.3
var _arrow_kc := 0                  # flèche tenue au stick droit (0 : aucune ; -1 : bloqué jusqu'au retour au centre)
var _arrow_elapsed := 0.0
var _arrow_repeated := false
var _rt_down := false


func _ready() -> void:
	visible = false
	_build_ui()
	UITheme.stylesheet_reloaded.connect(_on_stylesheet_reloaded)


func setup(compositor_node: Node, pause_menu_node: Node, radial_menu_node: PanelContainer) -> void:
	_compositor = compositor_node
	_pause_menu = pause_menu_node
	_radial_menu = radial_menu_node


func _build_ui() -> void:
	# Panel stylé via CSS (menu-panel)
	theme = UITheme.theme
	set_meta("ui_class", "menu-panel keyboard-menu")
	UITheme.apply_class(self, "menu-panel keyboard-menu")

	_container = VBoxContainer.new()
	_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_container.add_theme_constant_override("separation", 3)
	add_child(_container)

	# Title
	_title_label = Label.new()
	_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title_label.set_meta("ui_class", "title-keyboard")
	UITheme.apply_class(_title_label, "title-keyboard")
	_title_label.custom_minimum_size = Vector2(0, 30)
	_container.add_child(_title_label)

	_rebuild_keys()


func _on_stylesheet_reloaded() -> void:
	theme = UITheme.theme
	UITheme.apply_css(self)


func _rebuild_keys() -> void:
	# Clear old buttons
	for btn in _key_buttons:
		btn.queue_free()
	_key_buttons.clear()
	for c in _container.get_children():
		if c != _title_label:
			c.queue_free()

	var layout_data := _get_current_layout()
	_title_label.text = "VIRTUAL KEYBOARD   ·   R-stick: arrows   RT: enter   X: ⌫   Y: space"

	var row_index := 0
	for row in ROWS:
		var row_box := HBoxContainer.new()
		row_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row_box.alignment = BoxContainer.ALIGNMENT_CENTER
		row_box.add_theme_constant_override("separation", 3)
		_container.add_child(row_box)

		for col in row.size():
			var kc: int = row[col]
			var btn := _make_key_button(kc, layout_data)
			btn.set_meta("row", row_index)
			btn.set_meta("col", col)
			row_box.add_child(btn)
			_key_buttons.append(btn)
		row_index += 1

func _nav_rows() -> int:
	return ROWS.size()

func _row_len(r: int) -> int:
	return ROWS[r].size()


func _get_current_layout() -> Dictionary:
	if _pause_menu == null:
		return LAYOUTS.get("us", {})
	var kl: Dictionary = _pause_menu.get_keyboard_layout()
	var id: String = kl.get("layout", "us")
	return LAYOUTS.get(id, LAYOUTS.get("us", {}))


func _make_key_button(keycode: int, layout_data: Dictionary) -> Button:
	var btn := Button.new()
	btn.focus_mode = Control.FOCUS_ALL

	# Label
	var is_mod: bool = keycode in MODIFIER_KEYS
	if SPECIAL_LABELS.has(keycode):
		btn.text = SPECIAL_LABELS[keycode]
	elif is_mod:
		btn.text = ""
	else:
		var entry: Dictionary = layout_data.get(keycode, {})
		btn.text = entry.get("n", "?")

	# Size
	match keycode:
		KEY_BACKSPACE, KEY_ENTER:
			btn.custom_minimum_size = Vector2(70, 36)
		KEY_TAB:
			btn.custom_minimum_size = Vector2(50, 36)
		KEY_SHIFT:
			btn.custom_minimum_size = Vector2(80, 36)
		KEY_SPACE:
			btn.custom_minimum_size = Vector2(300, 36)
		KEY_CTRL, KEY_ALT:
			btn.custom_minimum_size = Vector2(50, 36)
		_:
			btn.custom_minimum_size = Vector2(44, 36)
	btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER

	# Style via CSS (classe selon le type de touche)
	var kclass := "key-mod-button" if is_mod else "key-button"
	btn.set_meta("ui_class", kclass)
	UITheme.apply_class(btn, kclass)

	# Store keycode as metadata
	btn.set_meta("keycode", keycode)

	# Connect press / hold
	btn.pressed.connect(_on_key_pressed.bind(keycode, btn))
	btn.button_down.connect(_on_key_down.bind(keycode, btn))

	return btn


func _on_key_pressed(keycode: int, btn: Button) -> void:
	var layout_data := _get_current_layout()

	# Toggle modifiers
	match keycode:
		KEY_SHIFT:
			_shift_locked = not _shift_locked
			_sync_mod_buttons(KEY_SHIFT, _shift_locked)
			_update_all_labels(layout_data)
			return
		KEY_CTRL:
			_ctrl_locked = not _ctrl_locked
			_sync_mod_buttons(KEY_CTRL, _ctrl_locked)
			return
		KEY_ALT:
			_alt_locked = not _alt_locked
			_sync_mod_buttons(KEY_ALT, _alt_locked)
			return

	# Démarrer le maintien si aucun n'est actif — couvre le cas du gamepad A
	# via _pad_menu_activate qui émet pressed sans passer par button_down.
	if _held_btn == null and _held_pad == -1:
		_held_btn = btn
		_held_kc = keycode
		_held_elapsed = 0.0
		_did_first_repeat = false

	# Maintien déjà répété : le relâchement ne doit pas renvoyer un caractère
	# supplémentaire (sinon chaque maintien produirait 2x le dernier caractère).
	if _held_btn == btn and _held_kc == keycode and _did_first_repeat:
		_clear_hold()
		return

	_send_character(keycode)


func _send_character(keycode: int) -> void:
	# If a LineEdit in the pause menu has focus, write directly to it
	if _try_forward_to_line_edit(keycode, _get_current_layout()):
		return

	if _compositor == null:
		return

	# Apply active modifiers
	if _shift_locked:
		_compositor.forward_keyboard_key(KEY_SHIFT, 0, true)
	if _ctrl_locked:
		_compositor.forward_keyboard_key(KEY_CTRL, 0, true)
	if _alt_locked:
		_compositor.forward_keyboard_key(KEY_ALT, 0, true)

	# Press the key
	_compositor.forward_keyboard_key(keycode, 0, true)
	_compositor.forward_keyboard_key(keycode, 0, false)

	# Release modifiers
	if _alt_locked:
		_compositor.forward_keyboard_key(KEY_ALT, 0, false)
	if _ctrl_locked:
		_compositor.forward_keyboard_key(KEY_CTRL, 0, false)
	if _shift_locked:
		_compositor.forward_keyboard_key(KEY_SHIFT, 0, false)


func _on_key_down(keycode: int, btn: Button) -> void:
	# Les modifieurs sont des toggles : pas de répétition sur maintien
	if keycode in MODIFIER_KEYS:
		return
	_clear_hold()
	_held_btn = btn
	_held_kc = keycode
	_held_elapsed = 0.0
	_did_first_repeat = false


func _start_pad_hold(keycode: int, pad_button: int, device: int) -> void:
	_clear_hold()
	_held_pad = pad_button
	_held_pad_device = device
	_held_kc = keycode
	_held_elapsed = 0.0
	_did_first_repeat = false


func _clear_hold() -> void:
	_held_btn = null
	_held_pad = -1
	_held_pad_device = -1
	_held_kc = -1
	_held_elapsed = 0.0
	_did_first_repeat = false


func _is_hold_alive() -> bool:
	# Maintien OS : clic souris maintenu OU action d'activation (Enter/Espace/A)
	# encore pressée sur la touche focusée.
	return Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) or Input.is_action_pressed("ui_accept")


func _update_hold(delta: float) -> void:
	if _held_btn == null and _held_pad == -1:
		return
	if _held_btn != null:
		if not _is_hold_alive():
			_clear_hold()
			return
	elif not Input.is_joy_button_pressed(_held_pad_device, _held_pad):
		_clear_hold()
		return
	_held_elapsed += delta
	var delay := REPEAT_DELAY if not _did_first_repeat else REPEAT_INTERVAL
	if _held_elapsed < delay:
		return
	_send_character(_held_kc)
	_did_first_repeat = true
	_held_elapsed = 0.0


func _try_forward_to_line_edit(keycode: int, layout_data: Dictionary) -> bool:
	if _target_line_edit == null or not is_instance_valid(_target_line_edit):
		return false
	var le := _target_line_edit
	# Saisie et effacement à la position du curseur (déplacé par les flèches gauche/droite du stick droit).
	match keycode:
		KEY_BACKSPACE:
			var c := le.caret_column
			if c > 0:
				le.text = le.text.left(c - 1) + le.text.substr(c)
				le.caret_column = c - 1
		KEY_ENTER:
			le.text_submitted.emit(le.text)
			le.release_focus()
		KEY_LEFT:
			le.caret_column = maxi(le.caret_column - 1, 0)
		KEY_RIGHT:
			le.caret_column = mini(le.caret_column + 1, le.text.length())
		KEY_UP, KEY_DOWN:
			pass
		KEY_SPACE:
			_insert_at_caret(le, " ")
		_:
			var entry: Dictionary = layout_data.get(keycode, {})
			if not entry.is_empty():
				var ch: String = entry.get("s", "") if _shift_locked else entry.get("n", "")
				if not ch.is_empty():
					_insert_at_caret(le, ch)
	return true


func _insert_at_caret(le: LineEdit, s: String) -> void:
	var c := le.caret_column
	le.text = le.text.left(c) + s + le.text.substr(c)
	le.caret_column = c + s.length()


## Les deux touches d'un même modificateur (SHIFT, CTRL, ALT gauche et droite) partagent son état.
func _sync_mod_buttons(keycode: int, active: bool) -> void:
	for b in _key_buttons:
		if is_instance_valid(b) and b.get_meta("keycode", -1) == keycode:
			_update_mod_button_style(b, active)


## Flèche désignée par le stick droit (direction dominante), 0 sous la zone morte.
static func arrow_for_stick(rs: Vector2) -> int:
	if rs.length() < ARROW_STICK_DEADZONE:
		return 0
	if absf(rs.x) >= absf(rs.y):
		return KEY_RIGHT if rs.x > 0.0 else KEY_LEFT
	return KEY_DOWN if rs.y > 0.0 else KEY_UP


func _stick_arrow() -> int:
	return arrow_for_stick(Vector2(Input.get_joy_axis(0, JOY_AXIS_RIGHT_X), Input.get_joy_axis(0, JOY_AXIS_RIGHT_Y)))


## Stick droit (flèches) et RT (ENTER), appelé chaque frame tant que le clavier est affiché.
func _update_pad_shortcuts(delta: float) -> void:
	var kc := _stick_arrow()
	if _arrow_kc == -1:
		if kc == 0:
			_arrow_kc = 0
	elif kc != _arrow_kc:
		_arrow_kc = kc
		_arrow_elapsed = 0.0
		_arrow_repeated = false
		if kc != 0:
			_send_character(kc)
	elif kc != 0:
		_arrow_elapsed += delta
		if _arrow_elapsed >= (REPEAT_INTERVAL if _arrow_repeated else REPEAT_DELAY):
			_send_character(kc)
			_arrow_repeated = true
			_arrow_elapsed = 0.0
	var rt := Input.get_joy_axis(0, JOY_AXIS_TRIGGER_RIGHT)
	if not _rt_down and rt >= RT_PRESS:
		_rt_down = true
		_send_character(KEY_ENTER)
	elif _rt_down and rt <= RT_RELEASE:
		_rt_down = false


func _update_mod_button_style(btn: Button, active: bool) -> void:
	var kclass := "key-mod-active" if active else "key-mod-button"
	btn.set_meta("ui_class", kclass)
	UITheme.apply_class(btn, kclass)


func _update_all_labels(layout_data: Dictionary) -> void:
	for btn in _key_buttons:
		if not is_instance_valid(btn):
			continue
		var kc: int = btn.get_meta("keycode", -1)
		if kc == -1 or kc in MODIFIER_KEYS or SPECIAL_LABELS.has(kc):
			continue
		var entry: Dictionary = layout_data.get(kc, {})
		if _shift_locked:
			btn.text = entry.get("s", entry.get("n", "?"))
		else:
			btn.text = entry.get("n", "?")


func _can_stick_input() -> bool:
	return _radial_menu == null or not _radial_menu.visible


func _process(delta: float) -> void:
	if visible:
		_update_hold(delta)
		if _radial_menu == null or not _radial_menu.visible:
			_update_pad_shortcuts(delta)
	if _radial_menu != null and _radial_menu.visible:
		var current := get_viewport().gui_get_focus_owner()
		if current != null and current in _key_buttons:
			current.release_focus()
	super(delta)


func _input(event: InputEvent) -> void:
	if not visible or (_radial_menu != null and _radial_menu.visible):
		return
	# Consume gamepad stick to prevent passthrough
	if event is InputEventJoypadMotion:
		get_viewport().set_input_as_handled()
	# Let ui_accept (A button) pass through so the focused Button receives it
	if event is InputEventJoypadButton and event.pressed and event.button_index == JOY_BUTTON_A:
		return
	# Consume other gamepad buttons to prevent passthrough
	if event is InputEventJoypadButton:
		match event.button_index:
			JOY_BUTTON_X:
				if event.pressed:
					_start_pad_hold(KEY_BACKSPACE, JOY_BUTTON_X, event.device)
					_send_character(KEY_BACKSPACE)
				elif _held_pad == JOY_BUTTON_X:
					_clear_hold()
			JOY_BUTTON_Y:
				if event.pressed:
					_start_pad_hold(KEY_SPACE, JOY_BUTTON_Y, event.device)
					_send_character(KEY_SPACE)
				elif _held_pad == JOY_BUTTON_Y:
					_clear_hold()
			JOY_BUTTON_B, JOY_BUTTON_START:
				# B/START ferment le clavier (même sémantique que pause_menu).
				# Le signal keyboard_closed réarme _menu_just_closed côté
				# wayland_room pour que ce même appui n'ouvre pas un autre
				# menu (ex. radial) dans la même frame.
				if event.pressed:
					hide_menu()
		get_viewport().set_input_as_handled()


func toggle_menu() -> void:
	if visible:
		hide_menu()
	else:
		show_menu()


func show_menu(target_line_edit: LineEdit = null, focus_first_key: bool = true) -> void:
	_shift_locked = false
	_ctrl_locked = false
	_alt_locked = false
	_target_line_edit = target_line_edit
	# Stick droit / RT déjà tenus à l'ouverture (caméra, autre usage) : rien n'est envoyé avant leur relâchement.
	_arrow_kc = -1 if _stick_arrow() != 0 else 0
	_arrow_elapsed = 0.0
	_arrow_repeated = false
	_rt_down = Input.get_joy_axis(0, JOY_AXIS_TRIGGER_RIGHT) > RT_RELEASE
	var layout_data := _get_current_layout()
	_update_all_labels(layout_data)
	# Reset mod button styles
	for btn in _key_buttons:
		if is_instance_valid(btn) and btn.get_meta("keycode", -1) in MODIFIER_KEYS:
			_update_mod_button_style(btn, false)
	visible = true
	# Focus first letter key (sauf clavier montré en jeu depuis interact_mode :
	# A doit rester le toggle du mode interaction, pas activer la touche. La
	# nav au d-pad restaure le focus, la souris clique les touches.)
	if not focus_first_key:
		return
	for btn in _key_buttons:
		if is_instance_valid(btn):
			var kc: int = btn.get_meta("keycode", -1)
			if kc == KEY_A:
				btn.grab_focus()
				break


## `notify` false : fermeture automatique (champ de texte quitté, text_input_osk.gd) — ne coupe pas le mode
## interaction (keyboard_closed le ferait).
func hide_menu(notify := true) -> void:
	_clear_hold()
	visible = false
	if _target_line_edit != null and is_instance_valid(_target_line_edit):
		_target_line_edit.grab_focus()
	_target_line_edit = null
	if notify:
		keyboard_closed.emit()


func _get_focusable(action: String) -> Array:
	var current := get_viewport().gui_get_focus_owner()
	if current == null or not current.has_meta("row"):
		return _key_buttons

	var cur_row: int = current.get_meta("row", 0)
	var cur_col: int = current.get_meta("col", 0)
	var num_rows: int = _nav_rows()

	match action:
		"ui_up":
			return _find_in_row((cur_row - 1 + num_rows) % num_rows, cur_col)
		"ui_down":
			return _find_in_row((cur_row + 1) % num_rows, cur_col)
		"ui_left":
			var max_col: int = _row_len(cur_row) - 1
			return _find_in_row_col(cur_row, (cur_col - 1 + max_col + 1) % (max_col + 1))
		"ui_right":
			var max_col: int = _row_len(cur_row) - 1
			return _find_in_row_col(cur_row, (cur_col + 1) % (max_col + 1))
	return _key_buttons


func _find_in_row(target_row: int, prefer_col: int) -> Array:
	var candidates: Array = []
	for btn in _key_buttons:
		if not is_instance_valid(btn):
			continue
		if btn.get_meta("row", -1) == target_row:
			candidates.append(btn)
	if candidates.is_empty():
		return []
	# Pick the one closest to prefer_col
	var best = candidates[0]
	var best_dist := absf(best.get_meta("col", 0) - prefer_col)
	for i in range(1, candidates.size()):
		var d := absf(candidates[i].get_meta("col", 0) - prefer_col)
		if d < best_dist:
			best = candidates[i]
			best_dist = d
	return [best]


func _find_in_row_col(target_row: int, target_col: int) -> Array:
	for btn in _key_buttons:
		if not is_instance_valid(btn):
			continue
		if btn.get_meta("row", -1) == target_row and btn.get_meta("col", -1) == target_col:
			return [btn]
	return []

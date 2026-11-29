extends Node
## Clavier virtuel : modificateurs synchronisés (SHIFT/CTRL/ALT gauche et droite), raccourcis manette (stick droit :
## flèches, RT : ENTER) et saisie au curseur dans une ligne de texte du jeu.

const Runner := preload("res://tests/runner.gd")
const VK := preload("res://scripts/ui/virtual_keyboard.gd")

func _kb() -> Control:
	var vk: Control = VK.new()
	add_child(vk)
	return vk

func _buttons(vk: Node, keycode: int) -> Array:
	return vk._key_buttons.filter(func(b): return is_instance_valid(b) and b.get_meta("keycode", -1) == keycode)

func _axis(axis: int, value: float) -> void:
	var ev := InputEventJoypadMotion.new()
	ev.device = 0
	ev.axis = axis
	ev.axis_value = value
	Input.parse_input_event(ev)
	Input.flush_buffered_events()

func test_modifiers_are_synchronized():
	var vk := _kb()
	var res: Variant = true
	for kc in [KEY_SHIFT, KEY_CTRL, KEY_ALT]:
		var pair := _buttons(vk, kc)
		if pair.size() != 2:
			res = "deux touches attendues pour %s, %d trouvées" % [OS.get_keycode_string(kc), pair.size()]
			break
		vk._on_key_pressed(kc, pair[0])          # appui sur la touche de gauche
		var on: Array = pair.map(func(b): return String(b.get_meta("ui_class", "")))
		vk._on_key_pressed(kc, pair[1])          # relâche par la touche de droite
		var off: Array = pair.map(func(b): return String(b.get_meta("ui_class", "")))
		if on != ["key-mod-active", "key-mod-active"] or off != ["key-mod-button", "key-mod-button"]:
			res = "%s non synchronisé : %s puis %s" % [OS.get_keycode_string(kc), on, off]
			break
	vk.free()
	return res

func test_arrow_for_stick():
	var got := [VK.arrow_for_stick(Vector2(0.2, 0.1)), VK.arrow_for_stick(Vector2(0.9, 0.3)),
		VK.arrow_for_stick(Vector2(-0.8, 0.1)), VK.arrow_for_stick(Vector2(0.2, -0.9)), VK.arrow_for_stick(Vector2(0.1, 0.95))]
	return Runner.assert_eq(got, [0, KEY_RIGHT, KEY_LEFT, KEY_UP, KEY_DOWN], "zone morte puis direction dominante")

## Ligne du jeu (chat) : flèches gauche/droite déplacent le curseur, saisie et effacement à sa position.
func test_line_edit_caret_editing():
	var vk := _kb()
	var le := LineEdit.new()
	add_child(le)
	vk.show_menu(le, false)
	var layout: Dictionary = vk._get_current_layout()
	for kc in [KEY_A, KEY_B, KEY_C]:
		vk._try_forward_to_line_edit(kc, layout)
	vk._try_forward_to_line_edit(KEY_LEFT, layout)
	vk._try_forward_to_line_edit(KEY_LEFT, layout)
	vk._try_forward_to_line_edit(KEY_X, layout)       # « aXbc »
	vk._try_forward_to_line_edit(KEY_RIGHT, layout)
	vk._try_forward_to_line_edit(KEY_BACKSPACE, layout) # efface « b »
	var text := le.text
	var caret := le.caret_column
	vk.hide_menu(false)
	vk.free()
	le.free()
	if text != "axc":
		return "texte '%s' (attendu 'axc')" % text
	return Runner.assert_eq(caret, 2, "curseur après l'effacement")

## Stick droit : flèche au premier franchissement puis répétition au maintien ; RT : ENTER une fois par appui.
## Un stick ou RT déjà tenus à l'ouverture n'envoient rien avant d'être relâchés.
func test_pad_shortcuts_arrows_and_enter():
	var vk := _kb()
	var le := LineEdit.new()
	add_child(le)
	le.text = "abc"
	var submitted: Array = []
	le.text_submitted.connect(func(t): submitted.append(t))
	_axis(JOY_AXIS_RIGHT_X, -1.0)                       # tenu AVANT l'ouverture
	vk.show_menu(le, false)
	le.caret_column = 3
	vk._update_pad_shortcuts(0.016)
	vk._update_pad_shortcuts(1.0)
	var blocked := le.caret_column
	_axis(JOY_AXIS_RIGHT_X, 0.0)
	vk._update_pad_shortcuts(0.016)
	_axis(JOY_AXIS_RIGHT_X, -1.0)
	vk._update_pad_shortcuts(0.016)                     # 1re flèche immédiate
	var first := le.caret_column
	vk._update_pad_shortcuts(VK.REPEAT_DELAY + 0.01)     # répétition au maintien
	var repeated := le.caret_column
	_axis(JOY_AXIS_RIGHT_X, 0.0)
	_axis(JOY_AXIS_TRIGGER_RIGHT, 1.0)
	vk._update_pad_shortcuts(0.016)
	vk._update_pad_shortcuts(0.016)                     # toujours tenu : un seul ENTER
	_axis(JOY_AXIS_TRIGGER_RIGHT, 0.0)
	vk._update_pad_shortcuts(0.016)
	vk.hide_menu(false)
	vk.free()
	le.free()
	if blocked != 3:
		return "stick tenu à l'ouverture : flèche envoyée (curseur %d)" % blocked
	if first != 2 or repeated != 1:
		return "flèches au stick : curseur %d puis %d (attendu 2 puis 1)" % [first, repeated]
	return Runner.assert_eq(submitted, ["abc"], "RT : un seul ENTER par appui")

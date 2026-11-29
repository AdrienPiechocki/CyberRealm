extends Node
## Tests du clavier virtuel ouvert sur un champ de texte (scripts/main/text_input_osk.gd).

const Runner = preload("res://tests/runner.gd")
const Osk = preload("res://scripts/main/text_input_osk.gd")

func test_should_open():
	var r: Variant = Runner.assert_eq([Osk.should_open("pad", true, true), Osk.should_open("pad", false, true),
		Osk.should_open("never", true, true), Osk.should_open("pad", true, false)],
		[true, false, false, false], "manette seulement / jamais / clavier non routé")
	return r

class FakeKeyboard extends Node:
	signal keyboard_closed()
	var visible := false
	var closed_notify: Array = []
	var focus_first: Array = []
	func show_menu(_t = null, f := true) -> void: visible = true; focus_first.append(f)
	func hide_menu(notify := true) -> void:
		visible = false
		closed_notify.append(notify)
		if notify:
			keyboard_closed.emit()

class FakeSettings extends Node:
	var mode := "pad"
	func get_osk_on_text_input() -> String: return mode

func test_auto_open_and_close_without_cutting_interact():
	var kb := FakeKeyboard.new()
	var st := FakeSettings.new()
	var o: Node = Osk.new()
	o.setup(null, kb, st, func() -> bool: return true)
	o._last_was_pad = true
	o.on_text_input_changed(3, true, 0, 0, Rect2i())
	var r: Variant = Runner.assert_true(kb.visible, "champ actif + manette : clavier ouvert")
	if r is String: kb.free(); st.free(); o.free(); return r
	o.on_text_input_changed(3, false, 0, 0, Rect2i())
	r = Runner.assert_eq([kb.visible, kb.closed_notify], [false, [false]], "champ quitté : refermé sans keyboard_closed")
	if r is String: kb.free(); st.free(); o.free(); return r
	kb.visible = true                         # ouvert à la main
	o.on_text_input_changed(3, false, 0, 0, Rect2i())
	r = Runner.assert_true(kb.visible, "clavier ouvert à la main : jamais refermé par le script")
	kb.free(); st.free(); o.free()
	return r

## Plus de rangée d'emoji : le clavier virtuel ne contient que les touches des dispositions.
func test_no_emoji_row():
	var vk: Node = preload("res://scripts/ui/virtual_keyboard.gd").new()
	add_child(vk)
	var extra := 0
	for b in vk._key_buttons:
		if is_instance_valid(b) and b.get_meta("keycode", 0) == -1:
			extra += 1
	var rows: int = vk._nav_rows()
	var expected_rows: int = vk.ROWS.size()
	vk.free()
	if extra > 0:
		return "%d touche(s) hors disposition (emoji) encore présentes" % extra
	return Runner.assert_eq(rows, expected_rows, "navigation : seulement les rangées de touches")

## Mode focus : ouvert comme l'entrée VIRTUAL KEYBOARD du radial (touche focalisée : A tape). Mode interaction :
## aucune touche focalisée (A reste la bascule du mode interaction).
func test_focus_mode_opens_like_radial_keyboard():
	var kb := FakeKeyboard.new()
	var st := FakeSettings.new()
	var focus := [true]
	var o: Node = Osk.new()
	o.setup(null, kb, st, func() -> bool: return true, func() -> bool: return focus[0])
	o._last_was_pad = true
	o.on_text_input_changed(3, true, 0, 0, Rect2i())
	o.on_text_input_changed(3, false, 0, 0, Rect2i())
	focus[0] = false
	o.on_text_input_changed(3, true, 0, 0, Rect2i())
	var r: Variant = Runner.assert_eq(kb.focus_first, [true, false], "focus : touche focalisée ; interaction : non")
	kb.free(); st.free(); o.free()
	return r

## Clavier ouvert automatiquement puis fermé à la main (B) : un clavier rouvert ensuite à la main n'est pas refermé
## quand le champ est quitté.
func test_closed_by_hand_is_no_longer_auto():
	var kb := FakeKeyboard.new()
	var st := FakeSettings.new()
	var o: Node = Osk.new()
	o.setup(null, kb, st, func() -> bool: return true, func() -> bool: return true)
	o._last_was_pad = true
	o.on_text_input_changed(3, true, 0, 0, Rect2i())
	kb.hide_menu()                            # B : fermeture à la main (keyboard_closed)
	kb.visible = true                         # rouvert à la main (radial)
	o.on_text_input_changed(3, false, 0, 0, Rect2i())
	var r: Variant = Runner.assert_true(kb.visible, "clavier rouvert à la main : pas refermé par le script")
	kb.free(); st.free(); o.free()
	return r

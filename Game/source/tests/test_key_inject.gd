extends Node
## Tests de KeyInject : planification des touches de `cyberrealm-exec key|type`.

const Runner = preload("res://tests/runner.gd")
const KI = preload("res://scripts/ipc/key_inject.gd")

# Mini-layouts : même format que VirtualKeyboard.LAYOUTS (position physique -> n / s).
const FR := {
	"label": "Français (AZERTY)",
	KEY_Q: {"n": "a", "s": "A"},
	KEY_K: {"n": "k", "s": "K"},
	KEY_1: {"n": "&", "s": "1"},
	KEY_2: {"n": "é", "s": "2"},
}

func test_type_uses_physical_position_of_active_layout():
	var p := KI.plan_type("a", FR)
	var r = Runner.assert_eq(p.events, [[KEY_Q, true], [KEY_Q, false]], "'a' = touche Q en AZERTY")
	if r != true: return r
	return true

func test_type_uppercase_and_digit_use_shift():
	var p := KI.plan_type("A1", FR)
	var r = Runner.assert_eq(p.events, [
		[KEY_SHIFT, true], [KEY_Q, true], [KEY_Q, false], [KEY_SHIFT, false],
		[KEY_SHIFT, true], [KEY_1, true], [KEY_1, false], [KEY_SHIFT, false]], "shift pour A et 1")
	if r != true: return r
	return true

func test_type_rejects_untypable_char_without_events():
	var p := KI.plan_type("k@", FR)
	var r = Runner.assert_eq(p.ok, false, "'@' (AltGr) refusé")
	if r != true: return r
	r = Runner.assert_eq(p.events.size(), 0, "aucun événement partiel")
	if r != true: return r
	return true

func test_key_combo_ctrl_k():
	var p := KI.plan_key("ctrl+k", FR)
	var r = Runner.assert_eq(p.events, [[KEY_CTRL, true], [KEY_K, true], [KEY_K, false], [KEY_CTRL, false]], "ctrl+k")
	if r != true: return r
	return true

func test_key_combo_specials_and_function_keys():
	var p := KI.plan_key("ctrl+shift+Tab", FR)
	var r = Runner.assert_eq(p.events, [
		[KEY_CTRL, true], [KEY_SHIFT, true], [KEY_TAB, true], [KEY_TAB, false],
		[KEY_SHIFT, false], [KEY_CTRL, false]], "ctrl+shift+Tab")
	if r != true: return r
	r = Runner.assert_eq(KI.plan_key("F5", FR).events[0], [KEY_F5, true], "F5")
	if r != true: return r
	r = Runner.assert_eq(KI.plan_key("Return", FR).events[0], [KEY_ENTER, true], "Return")
	if r != true: return r
	return true

func test_key_errors():
	var r = Runner.assert_eq(KI.plan_key("hyper+k", FR).ok, false, "modificateur inconnu")
	if r != true: return r
	r = Runner.assert_eq(KI.plan_key("ctrl+zzz", FR).ok, false, "touche inconnue")
	if r != true: return r
	return true

func test_digit_in_combo_is_physical_key_without_shift():
	# KEY_3 n'est même pas dans ce mini-layout : le chiffre ne passe pas par le layout.
	var p := KI.plan_key("alt+3", FR)
	var r = Runner.assert_eq(p.events, [[KEY_ALT, true], [KEY_3, true], [KEY_3, false], [KEY_ALT, false]], "alt+3")
	if r != true: return r
	return true

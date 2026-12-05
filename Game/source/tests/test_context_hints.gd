extends Node
## Aide contextuelle (scripts/ui/context_hints.gd) : contenu selon la situation, binds manquants, affichage.

const Runner := preload("res://tests/runner.gd")
const Hints := preload("res://scripts/ui/context_hints.gd")

func _label(action: String, pad: bool) -> String:
	if pad:
		return "B" if action == "radial_menu" else ""
	return "" if action == "radial_menu" else action

func _keys(hint: Dictionary) -> Array:
	return (hint["rows"] as Array).map(func(r: Array) -> String: return r[0])

func test_window_hints_follow_session() -> Variant:
	var solo := _keys(Hints.hints_for({"mode": "window"}, _label))
	var r: Variant = Runner.assert_true(solo.has("focus_window") and not solo.has("share_window"), "solo : pas de partage")
	if r is String: return r
	var lan := _keys(Hints.hints_for({"mode": "window", "session": true}, _label))
	return Runner.assert_true(lan.has("share_window"), "session : partage proposé")

func test_rows_without_binding_are_omitted() -> Variant:
	var pad := _keys(Hints.hints_for({"mode": "window", "pad": true}, _label))
	return Runner.assert_eq(pad, ["B"], "manette : seules les actions liées")

func test_hint_stays_while_situation_lasts() -> Variant:
	var h := Control.new()
	h.set_script(Hints)
	add_child(h)
	h.propose(Hints.hints_for({"mode": "explore"}, _label))
	h.advance(Hints.SETTLE + 0.1)
	h.advance(3600.0)
	var r: Variant = Runner.assert_true(h.is_showing(), "toujours affichée")
	h.free()
	return r

func test_azerty_letters_on_kms() -> Variant:
	var r: Variant = Runner.assert_eq(Hints.logical_key(KEY_W, "kms", "fr", ""), KEY_Z, "AZERTY")
	if r is String: return r
	return Runner.assert_eq(Hints.logical_key(KEY_W, "kms", "us", ""), KEY_W, "QWERTY")

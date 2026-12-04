extends Node

const Runner := preload("res://tests/runner.gd")
const Shortcuts := preload("res://scripts/input/global_shortcuts.gd")

const DIR := "user://tests/shortcuts"

func _path(name: String) -> String:
	DirAccess.make_dir_recursive_absolute(DIR)
	var p := ProjectSettings.globalize_path(DIR + "/" + name)
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)
	return p

func _key(code: Key, ctrl := false, shift := false, meta := false) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.ctrl_pressed = ctrl
	ev.shift_pressed = shift
	ev.meta_pressed = meta
	ev.pressed = true
	return ev

func test_trigger_round_trip() -> Variant:
	for code: Key in [KEY_O, KEY_TAB, KEY_F9, KEY_PAGEUP, KEY_SPACE, KEY_KP_1, KEY_PLUS, KEY_AMPERSAND, KEY_PRINT]:
		var trigger := Shortcuts.trigger_from_event(_key(code, true, true))
		var parsed := Shortcuts.parse_trigger(trigger)
		var r: Variant = Runner.assert_eq(parsed.get("code", 0), code, "code de " + trigger)
		if r is String: return r
		r = Runner.assert_true(parsed["mods"]["ctrl"] and parsed["mods"]["shift"], "modificateurs de " + trigger)
		if r is String: return r
	return Runner.assert_eq(Shortcuts.trigger_from_event(_key(KEY_SHIFT, false, true)), "", "modificateur seul")

func test_trigger_label() -> Variant:
	return Runner.assert_eq(Shortcuts.trigger_label("CTRL+LOGO+O"), "Ctrl+Super+O")

func test_override_save_and_reset() -> Variant:
	var path := _path("over.json")
	Shortcuts.save_override("host/a", "CTRL+O", path)
	Shortcuts.save_override("host/b", "", path)
	var r: Variant = Runner.assert_eq(Shortcuts.load_overrides(path), {"host/a": "CTRL+O", "host/b": ""})
	if r is String: return r
	Shortcuts.save_override("host/a", null, path)
	return Runner.assert_eq(Shortcuts.load_overrides(path), {"host/b": ""})

func test_unreadable_overrides_are_kept() -> Variant:
	var path := _path("broken.json")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string("{ pas du json")
	f.close()
	var r: Variant = Runner.assert_ne(Shortcuts.save_override("host/a", "O", path), OK)
	if r is String: return r
	return Runner.assert_eq(FileAccess.get_file_as_string(path), "{ pas du json")

func test_list_merges_registry_and_overrides() -> Variant:
	var reg := _path("registry.json")
	var over := _path("merge.json")
	var f := FileAccess.open(reg, FileAccess.WRITE)
	f.store_string(JSON.stringify([{"ref": 1, "app": "", "id": "overlay", "description": "Overlay",
		"preferred": "SHIFT+Tab", "trigger": "SHIFT+Tab"}]))
	f.close()
	Shortcuts.save_override("host/overlay", "", over)
	Shortcuts.save_override("org.example.App/mute", "CTRL+M", over)
	var list := Shortcuts.list_shortcuts(reg, over)
	var r: Variant = Runner.assert_eq(list.size(), 2)
	if r is String: return r
	r = Runner.assert_eq([list[0]["key"], list[0]["trigger"], list[0]["running"]], ["host/overlay", "", true])
	if r is String: return r
	return Runner.assert_eq([list[1]["app"], list[1]["id"], list[1]["running"]], ["org.example.App", "mute", false])

extends Node
## Tests : une fenêtre qui quitte la pile du mode focus retrouve sa taille d'avant, si le focus l'a retaillée.

const Runner := preload("res://tests/runner.gd")
const FocusScript := preload("res://scripts/windows/focus_mode.gd")
const WindowsStub := preload("res://tests/fixtures/windows_stub.gd")
const CompStub := preload("res://tests/fixtures/focus_compositor_stub.gd")
const PlayerStub := preload("res://tests/fixtures/player_stub.gd")

const MAIN := 1
const OTHER := 2
const ORIGINAL := [OTHER, 800, 600]   # surface_size du stub de windows_3d

var focus
var comp: Node
var winstub: Node3D
var ui: CanvasLayer
var player

# MAIN ouvre le focus, puis OTHER (plus grande que l'écran) rejoint la pile,
# éventuellement maximisée ou réduite avant d'y entrer.
func _setup(new_window: bool, fullscreen := false, maximized := false, hidden := false) -> void:
	focus = Node3D.new()
	focus.set_script(FocusScript)
	get_tree().root.add_child(focus)
	comp = CompStub.new()
	winstub = WindowsStub.new()
	ui = CanvasLayer.new()
	get_tree().root.add_child(ui)
	player = PlayerStub.new()
	get_tree().root.add_child(player)
	focus.setup(comp, player, ui, winstub, null)
	for id in [MAIN, OTHER]:
		winstub.ensure_quad(id, "App", "app", Vector2(800, 600))
	focus.enter_focus(MAIN)
	comp.geometry_sizes[OTHER] = Vector2(9000, 7000)
	if fullscreen:
		comp.request_fullscreen(OTHER, true)
		focus.focus_fullscreen_id = -1
	comp.maximized[OTHER] = maximized
	winstub.quads[OTHER].visible = not hidden
	focus.enter_focus(OTHER, new_window)

func _teardown() -> void:
	for n in [focus, comp, winstub, ui, player]:
		if n != null and is_instance_valid(n):
			n.free()

func _sizes_of(id: int) -> Array:
	return comp.size_calls.filter(func(c: Array) -> bool: return c[0] == id)

func _refit_of(id: int) -> Variant:
	for r in winstub.released_frozen:
		if r["id"] == id:
			return r["refit"]
	return null

func _check_restored() -> Variant:
	var r: Variant = Runner.assert_eq(_sizes_of(OTHER).back(), ORIGINAL, "taille d'origine rendue")
	if r is String: return r
	return Runner.assert_eq(_refit_of(OTHER), false, "quad recalé sur la prochaine texture")

func test_reduced_existing_window_gets_its_size_back() -> Variant:
	_setup(false)
	var r: Variant = Runner.assert_true(_sizes_of(OTHER).size() == 1, "réduite pour tenir à l'écran")
	if not r is String:
		focus.remove_from_stack(OTHER)
		r = _check_restored()
	_teardown()
	return r

func test_exit_focus_restores_existing_window() -> Variant:
	_setup(false)
	focus.exit_focus()
	var r: Variant = _check_restored()
	_teardown()
	return r

func test_new_window_keeps_its_fitted_size() -> Variant:
	_setup(true)
	var before: Array = _sizes_of(OTHER).duplicate()
	focus.exit_focus()
	var r: Variant = Runner.assert_eq(_sizes_of(OTHER), before, "pas de taille d'avant à rendre")
	_teardown()
	return r

func test_promoted_existing_window_keeps_its_first_size() -> Variant:
	_setup(false)
	focus.promote_to_focus(OTHER)
	focus.exit_focus()
	var r: Variant = Runner.assert_eq(_sizes_of(OTHER).back(), ORIGINAL, "taille d'avant le focus, pas la réduite")
	_teardown()
	return r

func test_existing_fullscreen_window_gets_its_size_back() -> Variant:
	_setup(false, true)
	focus.remove_from_stack(OTHER)
	var r: Variant = _check_restored()
	_teardown()
	return r

func test_maximized_existing_window_stays_maximized() -> Variant:
	_setup(false, false, true)
	focus.remove_from_stack(OTHER)
	var r: Variant = _check_restored()
	if not r is String:
		r = Runner.assert_eq(comp.maximized[OTHER], true, "toujours maximisée")
	_teardown()
	return r

func test_exit_focus_keeps_window_maximized() -> Variant:
	_setup(false, false, true)
	focus.exit_focus()
	var r: Variant = Runner.assert_eq(comp.maximized[OTHER], true, "toujours maximisée")
	_teardown()
	return r

func test_hidden_window_is_shown_then_hidden_again() -> Variant:
	_setup(false, false, false, true)
	var r: Variant = Runner.assert_true(winstub.quads[OTHER].visible, "affichée dans la pile")
	if not r is String:
		focus.remove_from_stack(OTHER)
		r = Runner.assert_true(not winstub.quads[OTHER].visible, "de nouveau réduite")
	_teardown()
	return r

func test_exit_focus_hides_window_again() -> Variant:
	_setup(false, false, false, true)
	focus.exit_focus()
	var r: Variant = Runner.assert_true(not winstub.quads[OTHER].visible, "de nouveau réduite")
	_teardown()
	return r

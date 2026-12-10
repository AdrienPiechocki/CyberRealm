extends Node
## Fin d'un grab de groupe au clavier (Super+Shift+G).
##
## Si Maj est relâché AVANT G, Godot ne voit que le relâchement de « grab » et
## pas celui de « grab_group ». Le mode groupe doit quand même se terminer :
## resté actif, le grab suivant d'un membre appliquait à la fenêtre son ancien
## décalage dans le groupe à chaque frame, et elle partait au loin.

const Runner := preload("res://tests/runner.gd")
const Windows3DScript := preload("res://scripts/windows/windows_3d.gd")

const WID := 51
const NEI := 52
const FRAME := 1.0 / 60.0
const ORIGIN := Vector3.ZERO
const AIM := Vector3(0.0, 0.0, -3.0)

var win3d: Node3D
var player: Node3D
var compositor: Node

func _build_world() -> void:
	win3d = Node3D.new()
	win3d.set_script(Windows3DScript)
	player = Node3D.new()
	player.name = "Player"
	var cam := Camera3D.new()
	cam.name = "Camera3D"
	player.add_child(cam)
	compositor = ClassDB.instantiate("WlrCompositor")
	get_tree().root.add_child(player)
	get_tree().root.add_child(win3d)
	win3d.setup(compositor, player)
	win3d.on_window_mapped(WID, "Test Window", "app")
	win3d.on_window_mapped(NEI, "Neighbour", "app")
	win3d.quads[WID].position = AIM
	win3d.quads[NEI].position = AIM + Vector3(3.2, 0.0, 0.0)
	win3d.snapped_to[NEI] = {"wid": WID, "side": "right", "our_side": "left"}

func _teardown(res: Variant) -> Variant:
	win3d.free()
	player.free()
	compositor.free()
	return res

func _key(code: Key, pressed: bool, meta: bool, shift: bool) -> void:
	var ev := InputEventKey.new()
	ev.physical_keycode = code
	ev.pressed = pressed
	ev.meta_pressed = meta
	ev.shift_pressed = shift
	Input.parse_input_event(ev)
	Input.flush_buffered_events()

func _frame() -> void:
	win3d.pointer.process_raycast(ORIGIN, AIM.normalized(), FRAME, false)

# Grab de groupe sur WID, puis relâchement dans l'ordre donné.
func _group_grab_then_release(shift_first: bool) -> void:
	await get_tree().process_frame
	_key(KEY_G, true, true, true)
	win3d.grab._start_group_grab(WID, win3d.quads[WID])
	_frame()
	await get_tree().process_frame
	if shift_first:
		_key(KEY_SHIFT, false, true, false)
		_key(KEY_G, false, true, false)
	else:
		_key(KEY_G, false, true, true)
		_key(KEY_SHIFT, false, true, false)
	_frame()
	await get_tree().process_frame

func test_releasing_g_first_ends_the_group_grab() -> Variant:
	_build_world()
	await _group_grab_then_release(false)
	var res: Variant = Runner.assert_true(not win3d.is_moving and not win3d._group_grab,
		"relâcher G doit terminer le grab de groupe")
	return _teardown(res)

func test_releasing_shift_first_ends_the_group_grab() -> Variant:
	_build_world()
	await _group_grab_then_release(true)
	var res: Variant = Runner.assert_true(not win3d.is_moving and not win3d._group_grab,
		"relâcher Maj avant G doit aussi terminer le grab de groupe")
	return _teardown(res)

func test_member_grabbed_afterwards_follows_the_pointer() -> Variant:
	## Après un grab de groupe, un membre saisi seul doit rester au bout du
	## viseur, pas dériver de son ancien décalage dans le groupe.
	_build_world()
	await _group_grab_then_release(true)
	win3d.toggle_grab_window(NEI)
	var wanted: Vector3 = AIM.normalized() * win3d.move_depth
	for i in 60:
		_frame()
		await get_tree().process_frame
	var pos: Vector3 = win3d.quads[NEI].global_position
	var res: Variant = Runner.assert_true(pos.distance_to(wanted) < 0.1,
		"la fenêtre doit suivre le viseur (%s au lieu de %s)" % [pos, wanted])
	return _teardown(res)

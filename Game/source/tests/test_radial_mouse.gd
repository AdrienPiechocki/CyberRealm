extends Node
## Menu radial à la souris : les déplacements (souris capturée) visent une entrée comme le stick ; clic gauche
## valide, clic droit ferme. La validation n'a lieu qu'à l'image SUIVANT le relâchement : le jeu lit les clics par
## Input (just_pressed/just_released) et ignore la souris tant que le menu est visible ; fermer sur l'image du clic
## laisserait ce clic partir aussi vers la fenêtre ou l'objet visé.

const Runner := preload("res://tests/runner.gd")
const RadialMenu := preload("res://scripts/ui/radial_menu.gd")

func _open_menu() -> PanelContainer:
	var menu := PanelContainer.new()
	menu.set_script(RadialMenu)
	add_child(menu)
	menu.size = Vector2(800, 600)
	var list: Array = []
	for id in ["a", "b", "c", "d"]:
		list.append({"id": id, "emoji": "🙂"})
	menu.show_menu("emotes", -1, list)
	return menu

func _motion(menu: Node, rel: Vector2) -> void:
	var ev := InputEventMouseMotion.new()
	ev.relative = rel
	menu._input(ev)

func _button(menu: Node, button: int, pressed: bool) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = button
	ev.pressed = pressed
	menu._input(ev)

## Index que le stick sélectionnerait dans la direction `dir` (même convention).
func _stick_index(menu: Node, dir: Vector2) -> int:
	var saved: int = menu._selected_index
	menu._select_toward(dir)
	var idx: int = menu._selected_index
	menu._selected_index = saved
	return idx

func test_mouse_motion_selects_like_the_stick():
	var menu := _open_menu()
	var start: int = menu._selected_index
	_motion(menu, Vector2(10, 0))                 # sous la zone morte : rien ne bouge
	var r: Variant = Runner.assert_eq(menu._selected_index, start, "petit mouvement ignoré")
	if r is String:
		menu.free()
		return r
	var res: Variant = true
	for dir in [Vector2(1, 0), Vector2(0, -1), Vector2(-1, 0), Vector2(0, 1)]:
		menu._mouse_vec = Vector2.ZERO
		_motion(menu, dir * 200.0)
		if menu._selected_index != _stick_index(menu, dir):
			res = "direction %s : entrée %d, le stick donnerait %d" % [dir, menu._selected_index, _stick_index(menu, dir)]
			break
	# Le vecteur reste borné : revenir en arrière change de direction sans « réserve » cachée.
	if res == true and menu._mouse_vec.length() > RadialMenu.MOUSE_RADIUS + 0.01:
		res = "vecteur souris non borné (%s)" % menu._mouse_vec
	menu.free()
	return res

func test_left_click_confirms_after_release_frame():
	var menu := _open_menu()
	var got: Array = []
	var emitted_frame := [-1]
	menu.radial_action.connect(func(a):
		got.append(a)
		emitted_frame[0] = Engine.get_process_frames())
	_motion(menu, Vector2(200, 0))
	var expected: String = menu._items[menu._selected_index].action
	_button(menu, MOUSE_BUTTON_LEFT, true)
	_button(menu, MOUSE_BUTTON_LEFT, false)
	# En jeu, les événements sont distribués avant le traitement de l'image, et le compteur d'images n'avance qu'à sa
	# fin : un relâchement reçu à l'image N porte N, comme Input.is_action_just_released. La validation doit
	# attendre une image ultérieure (> N), où le jeu ne voit plus ce relâchement.
	var release_frame := Engine.get_process_frames()
	menu._process(0.016)                          # même image que le relâchement : rien encore
	var still_open: bool = menu.visible and got.is_empty()
	for i in 5:
		if not got.is_empty():
			break
		await get_tree().process_frame
	var r: Variant = true
	if not still_open:
		r = "le menu s'est fermé sur l'image du relâchement (le clic partirait vers le jeu)"
	elif got != [expected]:
		r = "action validée : %s (attendu %s)" % [got, expected]
	elif emitted_frame[0] <= release_frame:
		r = "validation à l'image %d, celle du relâchement (%d)" % [emitted_frame[0], release_frame]
	elif menu.visible:
		r = "menu toujours ouvert après validation"
	menu.free()
	return r

func test_right_click_closes_without_action():
	var menu := _open_menu()
	var got: Array = []
	menu.radial_action.connect(func(a): got.append(a))
	_motion(menu, Vector2(0, 200))
	_button(menu, MOUSE_BUTTON_RIGHT, true)
	_button(menu, MOUSE_BUTTON_RIGHT, false)
	for i in 5:
		if not menu.visible:
			break
		await get_tree().process_frame
	var r: Variant = true
	if not got.is_empty():
		r = "clic droit a validé %s" % [got]
	elif menu.visible:
		r = "clic droit n'a pas fermé le menu"
	menu.free()
	return r

## Bouton déjà enfoncé à l'ouverture : son relâchement ne valide rien (seul un clic fait menu ouvert compte).
func test_release_without_press_is_ignored():
	var menu := _open_menu()
	var got: Array = []
	menu.radial_action.connect(func(a): got.append(a))
	_button(menu, MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	await get_tree().process_frame
	var r: Variant = Runner.assert_true(got.is_empty() and menu.visible, "relâchement sans clic ignoré")
	menu.free()
	return r

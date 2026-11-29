extends Node
## Caméra TPS : quand le corps pivote vers sa direction de marche (mouvement directionnel), l'orbite compense et la
## vue ne doit pas bouger À L'ÉCRAN. La caméra est placée en coordonnées monde (top_level, sans interpolation
## physique) depuis la position interpolée de la tête : avant, elle héritait de l'orientation INTERPOLÉE du joueur,
## en retard d'une fraction de tick, et faisait un va-et-vient de plusieurs centimètres à chaque tick.

const Runner := preload("res://tests/runner.gd")

func test_tps_camera_stays_still_while_body_turns():
	var floor_body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(20, 0.1, 20)
	shape.shape = box
	floor_body.add_child(shape)
	floor_body.position = Vector3(0, -0.55, 0)
	add_child(floor_body)
	var p: CharacterBody3D = (load("res://scenes/player.tscn") as PackedScene).instantiate()
	add_child(p)
	for k in 30:
		await get_tree().physics_frame     # le joueur se pose au sol
	p.set_tps(true)
	await get_tree().process_frame
	var cam: Camera3D = p.get_view_camera()
	var res: Variant = true
	if not cam.top_level or cam.physics_interpolation_mode != Node.PHYSICS_INTERPOLATION_MODE_OFF:
		res = "caméra TPS encore liée à la transformation/interpolation du joueur"
	var start := cam.get_global_transform_interpolated()
	var worst_pos := 0.0
	var worst_rot := 0.0
	for i in 40:
		p._tps_turn_body_to(PI * 0.75, 1.0 / 60.0)
		await get_tree().process_frame
		var now := cam.get_global_transform_interpolated()
		worst_pos = maxf(worst_pos, now.origin.distance_to(start.origin))
		worst_rot = maxf(worst_rot, now.basis.get_rotation_quaternion().angle_to(start.basis.get_rotation_quaternion()))
	var turned := absf(p.rotation.y)
	p.free()
	floor_body.free()
	if res is String:
		return res
	if turned < deg_to_rad(90):
		return "le corps n'a pas pivoté (%.0f°)" % rad_to_deg(turned)
	if worst_pos > 0.001 or worst_rot > deg_to_rad(0.05):
		return "la caméra bouge pendant que le corps pivote (%.4f m, %.3f°)" % [worst_pos, rad_to_deg(worst_rot)]
	return true

## Stick analogique : marche sur les 3/4 de la course du stick, course sur le dernier quart ; clavier inchangé.
func test_stick_speed_curve():
	var P := preload("res://scripts/player/player.gd")
	var walk := 1.8 / 5.0
	if not is_equal_approx(P.stick_speed_factor(1.0, walk), 1.0):
		return "stick à fond / clavier : pleine vitesse attendue"
	if not is_equal_approx(P.stick_speed_factor(0.75, walk), walk):
		return "fin de la zone de marche : vitesse de marche attendue"
	if P.stick_speed_factor(0.0, walk) != 0.0:
		return "stick au repos : vitesse nulle"
	var prev := 0.0
	for i in 101:
		var f := P.stick_speed_factor(i / 100.0, walk)
		if f < prev - 1e-6:
			return "courbe non monotone à %d %%" % i
		prev = f
	# Jiub court naturellement à 2,67 m/s : avant, atteint à 53 % du stick ; désormais seulement au-delà de 75 %.
	var run_fraction := 2.67 / 5.0
	for i in 76:
		if P.stick_speed_factor(i / 100.0, walk) >= run_fraction:
			return "vitesse de course déjà atteinte à %d %% du stick" % i
	return true

## Clavier virtuel affiché (mode interaction à la manette) : le stick droit envoie les flèches et ne tourne plus la
## caméra ; clavier fermé, il la tourne de nouveau.
func test_right_stick_ignored_by_camera_while_virtual_keyboard():
	var p: CharacterBody3D = (load("res://scenes/player.tscn") as PackedScene).instantiate()
	add_child(p)
	var kb: Control = p.get_node("KeyboardLayer/VirtualKeyboard")
	await get_tree().physics_frame
	kb.show_menu(null, false)
	var ev := InputEventJoypadMotion.new()
	ev.device = 0
	ev.axis = JOY_AXIS_RIGHT_X
	ev.axis_value = 1.0
	Input.parse_input_event(ev)
	Input.flush_buffered_events()
	var yaw0 := p.rotation.y
	for i in 10:
		await get_tree().physics_frame
	var yaw_kb := p.rotation.y
	kb.hide_menu(false)
	for i in 10:
		await get_tree().physics_frame
	var yaw_after := p.rotation.y
	ev = InputEventJoypadMotion.new()
	ev.device = 0
	ev.axis = JOY_AXIS_RIGHT_X
	ev.axis_value = 0.0
	Input.parse_input_event(ev)
	Input.flush_buffered_events()
	p.free()
	if not is_equal_approx(yaw_kb, yaw0):
		return "la caméra a tourné au stick droit avec le clavier virtuel affiché"
	if is_equal_approx(yaw_after, yaw_kb):
		return "clavier fermé : le stick droit devrait de nouveau tourner la caméra"
	return true

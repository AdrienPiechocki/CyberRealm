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

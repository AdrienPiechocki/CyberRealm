extends Node
## Avatar par défaut (scenes/avatar.tscn, mannequin assets/avatar/avatar.glb) : animations présentes et en boucle,
## modèle tourné vers l'avant (-Z), pieds au sol du joueur, et inclinaison de la tête portée par l'os « Head »
## (avatar skinné sans pivot de tête séparé).

const Runner = preload("res://tests/runner.gd")
const AVATAR := "res://scenes/avatar.tscn"

var _up := Vector3.ZERO

func _spawn() -> Node3D:
	var av: Node3D = (load(AVATAR) as PackedScene).instantiate()
	add_child(av)
	av.setup(2, "test")
	return av

func test_animations_exist_and_loop():
	var av := _spawn()
	var ap: AnimationPlayer = av.get("_anim_player")
	var res: Variant = true
	for nm in [av.get("anim_idle"), av.get("anim_walk"), av.get("anim_jump"), av.get("anim_run")]:
		if ap == null or not ap.has_animation(nm):
			res = "animation absente : %s" % nm
			break
		if ap.get_animation(nm).loop_mode == Animation.LOOP_NONE:
			res = "animation sans boucle : %s" % nm
			break
	av.free()
	return res

func test_model_faces_forward_and_stands_on_floor():
	var av := _spawn()
	var sk: Skeleton3D = av.call("_find_skeleton", av)
	var foot := (sk.global_transform * sk.get_bone_global_rest(sk.find_bone("foot_l"))).origin
	var toe := (sk.global_transform * sk.get_bone_global_rest(sk.find_bone("ball_l"))).origin
	av.free()
	if toe.z >= foot.z:
		return "les orteils ne pointent pas vers -Z (avant de l'avatar)"
	# Capsule du joueur : origine 0,5 m au-dessus du sol ; la cheville est ~10 cm au-dessus de la semelle.
	return Runner.assert_approx(foot.y, -0.4, 0.06, "hauteur de la cheville")

func test_head_pitch_tilts_head_bone():
	var av := _spawn()
	var hp: Node = av.get("_head_pitch")
	if hp == null:
		av.free()
		return "pas de modificateur d'inclinaison de la tête"
	var sk: Skeleton3D = av.call("_find_skeleton", av)
	var hb := sk.find_bone(String(hp.get("bone_name")))
	hp.modification_processed.connect(func():
		_up = (sk.global_transform.basis * sk.get_bone_global_pose(hb).basis).y.normalized())
	await get_tree().process_frame
	hp.set("pitch", 0.0)
	await get_tree().process_frame
	var up0 := _up
	hp.set("pitch", 0.5)
	await get_tree().process_frame
	var up1 := _up
	av.free()
	# Tête relevée : son axe haut part vers l'arrière (+Z), d'environ 0,5 rad.
	if up1.z <= up0.z:
		return "pitch positif n'a pas relevé la tête (up0=%s up1=%s)" % [up0, up1]
	return Runner.assert_approx(up0.angle_to(up1), 0.5, 0.05, "angle de la tête")

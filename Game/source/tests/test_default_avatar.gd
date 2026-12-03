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

## Le prewarm GPU rend l'avatar dans un SubViewport : celui-ci doit avoir son propre monde 3D, sinon sa lumière
## et son environnement s'ajoutent au niveau pendant quelques frames (flash à l'entrée en vue libre).
func test_prewarm_does_not_touch_level_world():
	var av := _spawn()
	av.call("start_prewarm")
	await get_tree().process_frame
	var main_world := get_viewport().world_3d
	var leaked := 0
	for n in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		if (n as Node3D).get_world_3d() == main_world:
			leaked += 1
	for f in 4:
		await get_tree().process_frame
	av.free()
	if leaked > 0:
		return "le prewarm a ajouté %d lumière(s) au monde du niveau" % leaked
	return true

class FakePlayer extends Node3D:
	var follow := Vector3(9, 9, 9)
	var velocity := Vector3.ZERO
	func set_head_follow(o: Vector3) -> void:
		follow = o

func _body_avatar(p: Node3D) -> Node3D:
	var av: Node3D = (load(AVATAR) as PackedScene).instantiate()
	av.set("follow_parent", true)
	p.add_child(av)
	av.setup(0, "test")
	av.call("set_first_person", true)
	# Pose de marche figée : la tête est décalée de sa position de repos.
	var ap: AnimationPlayer = av.get("_anim_player")
	ap.play(av.get("anim_walk"))
	ap.seek(0.3, true)
	return av

## Head bobbing : suivi complet de la tête, y compris corps caché (full body awareness coupée).
func test_head_bob_full_even_when_body_hidden():
	var p := FakePlayer.new()
	add_child(p)
	var av := _body_avatar(p)
	av.call("set_suppressed", true)
	av.set("head_follow_mode", 2)
	av.call("_track_head_camera")
	var res: Variant = true
	if p.follow == Vector3(9, 9, 9) or p.follow == Vector3.ZERO:
		res = "corps caché + head bobbing : la caméra devrait suivre la tête (%s)" % p.follow
	elif is_zero_approx(p.follow.y):
		res = "head bobbing complet : composante verticale attendue (%s)" % p.follow
	p.free()
	return res

## Full body awareness sans head bobbing : la caméra prend la position de la tête une fois immobile, puis ne la
## suit plus, y compris après un passage par le mode coupé.
func test_head_follow_fixed_keeps_start_position():
	var p := FakePlayer.new()
	add_child(p)
	var av := _body_avatar(p)
	var ap: AnimationPlayer = av.get("_anim_player")
	av.set("head_follow_mode", 1)
	p.velocity = Vector3(2, 0, 0)
	av.call("_track_head_camera", 1.0)
	var moving_anchored: bool = av.get("_head_anchored")
	p.velocity = Vector3.ZERO
	av.call("_track_head_camera", 0.3)
	av.call("_track_head_camera", 0.3)
	var start := p.follow
	ap.seek(0.8, true)
	av.call("_track_head_camera", 0.3)
	var later := p.follow
	av.set("head_follow_mode", 2)
	av.call("_track_head_camera", 0.3)
	var full := p.follow
	av.set("head_follow_mode", 0)
	av.call("_track_head_camera", 0.3)
	var off := p.follow
	av.set("head_follow_mode", 1)
	av.call("_track_head_camera", 0.3)
	var back := p.follow
	p.free()
	if moving_anchored:
		return "la position ne doit pas être retenue pendant un déplacement"
	if start == Vector3.ZERO or full.is_equal_approx(start):
		return "pose de test sans effet (start=%s full=%s)" % [start, full]
	if later != start or back != start:
		return "caméra fixe : elle ne doit plus suivre la tête (start=%s later=%s back=%s)" % [start, later, back]
	if off != Vector3.ZERO:
		return "mode coupé : écart non remis à zéro (%s)" % off
	return true

## Sans head bobbing : la caméra est replacée sur la tête une fois à chaque début d'animation (déplacement, emote),
## ne la suit plus ensuite, et reprend la position de départ à l'arrêt.
func test_head_follow_fixed_reanchors_on_each_animation():
	var p := FakePlayer.new()
	add_child(p)
	var av := _body_avatar(p)
	var ap: AnimationPlayer = av.get("_anim_player")
	av.set("head_follow_mode", 1)
	av.set("_is_grounded", true)
	av.set("_loco_vel", Vector2.ZERO)
	av.set("_current_anim", av.get("anim_idle"))
	av.call("_track_head_camera", 0.6)
	var start := p.follow
	var walk := func() -> void:
		av.set("_loco_vel", Vector2(0, 1.5))
		av.set("_current_anim", av.get("anim_walk"))
	var stop := func() -> void:
		av.set("_loco_vel", Vector2.ZERO)
		av.set("_current_anim", av.get("anim_idle"))
	var steps: Array = []     # [position placée, position après que la tête a bougé]
	for trigger in [[walk, 0.8], [func() -> void: av.call("play_emote", "dance", "x", true), 0.05],
			[func() -> void: av.call("play_emote", "dance", "x", true), 0.55]]:
		(trigger[0] as Callable).call()
		ap.seek(trigger[1], true)
		for f in 40:
			av.call("_track_head_camera", 0.05)
		var placed := p.follow
		ap.seek(float(trigger[1]) + 0.4, true)
		for f in 20:
			av.call("_track_head_camera", 0.05)
		steps.append([placed, p.follow])
	av.set("_emote_anim", &"")
	stop.call()
	for f in 40:
		av.call("_track_head_camera", 0.05)
	var after := p.follow
	p.free()
	var previous := start
	for s in steps:
		if (s[0] as Vector3).distance_to(s[1]) > 0.0005:
			return "caméra fixe pendant l'animation (%s)" % [steps]
		if (s[0] as Vector3).distance_to(previous) < 0.002:
			return "caméra non replacée au début de l'animation (départ %s, %s)" % [start, steps]
		previous = s[0]
	if after.distance_to(start) > 0.0005:
		return "à l'arrêt : retour à la position de départ (%s, attendu %s)" % [after, start]
	return true

## Emotes : chaque emote du catalogue a son animation sur l'avatar par défaut (dont la bibliothèque « emotes »).
func test_emote_animations_mapped():
	var av := _spawn()
	var dance: StringName = av.call("emote_animation_for", "dance")
	var wave: StringName = av.call("emote_animation_for", "wave")
	var mapped := {}
	for id in preload("res://scripts/network/lan/chat.gd").EMOTES:
		mapped[id] = av.call("emote_animation_for", id)
	av.call("play_emote", "dance", "💃", true)
	for f in 3:
		await get_tree().process_frame
	var pb: AnimationNodeStateMachinePlayback = av.get("_tree_playback")
	var playing: StringName = pb.get_current_node() if pb != null else (av.get("_anim_player") as AnimationPlayer).current_animation
	av.free()
	if dance != &"Dance":
		return "correspondance inattendue : dance=%s" % dance
	if wave != &"emotes/Wave":
		return "wave : animation emotes/Wave attendue (%s)" % wave
	for id in mapped:
		if mapped[id] == &"":
			return "emote sans animation : %s" % id
	return Runner.assert_eq(String(playing), "Dance", "animation jouée pour /dance")

## Emote ponctuelle sur une animation qui boucle : terminée après un cycle.
func test_one_shot_emote_ends_after_one_cycle():
	var av := _spawn()
	av.set("emote_animations", {"wave": &"Idle_Talking"} as Dictionary[String, StringName])
	av.call("play_emote", "wave", "👋", false)
	var len: float = av.get("_emote_len")
	var mid: bool = av.call("_emote_cycle_done", len * 0.5)
	var end: bool = av.call("_emote_cycle_done", len * 0.6)
	av.free()
	if mid or not end:
		return "fin d'emote ponctuelle incorrecte (mi-cycle=%s, après un cycle=%s)" % [mid, end]
	return true

## Copie LAN de l'avatar (même chemin que players.gd _bake_avatar : clone LevelBaker, pack, enregistrement, relecture) :
## la bibliothèque d'emotes doit voyager avec l'avatar, embarquée (le pair la rejoue sans dépendre du fichier).
func test_emote_library_survives_lan_bake():
	var src: Node3D = (load(AVATAR) as PackedScene).instantiate()
	var cache := {}
	var baked := LevelBaker._clone(src, null, cache) as Node3D
	baked.name = "Avatar"
	baked.owner = null
	LevelBaker._own_all(baked, baked)
	LevelBaker._relink(src, null, cache)
	LevelBaker._scrub_node(baked, "Avatar", cache, {})
	var scene := PackedScene.new()
	var err := scene.pack(baked)
	baked.free()
	src.free()
	if err != OK:
		return "pack de l'avatar échoué (%s)" % error_string(err)
	var tmp := "user://test_avatar_bake.scn"
	ResourceSaver.save(scene, tmp)
	var reloaded := ResourceLoader.load(tmp, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	var av: Node3D = reloaded.instantiate()
	add_child(av)
	av.setup(3, "peer")
	var anim: StringName = av.call("emote_animation_for", "wave")
	var lib: AnimationLibrary = av.get("emote_library")
	var external := lib != null and lib.resource_path.begins_with("res://")
	av.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
	if anim != &"emotes/Wave":
		return "après copie LAN, wave n'a plus son animation (%s)" % anim
	if external:
		return "bibliothèque d'emotes référencée en externe (%s) au lieu d'être embarquée" % lib.resource_path
	return true

## Outil de transfert Mixamo : correspondance des noms d'os.
func test_retarget_bone_map():
	var R := preload("res://scripts/tools/retarget_mixamo.gd")
	var cases := {"mixamorig_Hips": "pelvis", "mixamorig_LeftArm": "upperarm_l", "mixamorig_RightForeArm": "lowerarm_r",
			"mixamorig_RightHandIndex2": "index_02_r", "mixamorig_LeftHandThumb1": "thumb_01_l",
			"mixamorig_LeftHandPinky4": "", "mixamorig_HeadTop_End": "", "mixamorig_RightToeBase": "ball_r"}
	for k in cases:
		if R.map_bone(k) != cases[k]:
			return "%s -> %s (attendu %s)" % [k, R.map_bone(k), cases[k]]
	# Rig « Bip01 » (Morrowind) : un seul doigt pour majeur/annulaire/auriculaire, pas d'orteils.
	var bip := {"mixamorig_Hips": "Bip01 Pelvis", "mixamorig_LeftForeArm": "Bip01 Forearm.L",
			"mixamorig_RightHandThumb2": "Bip01 Finger01.R", "mixamorig_LeftHandMiddle1": "Bip01 Finger2.L",
			"mixamorig_LeftHandRing1": "", "mixamorig_RightToeBase": ""}
	for k in bip:
		if R.map_bone(k, "bip01") != bip[k]:
			return "bip01 : %s -> %s (attendu %s)" % [k, R.map_bone(k, "bip01"), bip[k]]
	return true

## Emote d'une bibliothèque nommée (« emotes/Wave ») jouée par la machine à états de l'avatar par défaut : l'état
## (nom sans « / ») est atteint et l'emote tient tant que l'avatar reste immobile au sol.
func test_library_emote_plays_in_state_machine():
	var floor_body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(10, 0.1, 10)
	shape.shape = box
	floor_body.add_child(shape)
	floor_body.position = Vector3(0, -0.55, 0)
	add_child(floor_body)
	var av := _spawn()
	av.apply_transform(Vector3.ZERO, 0.0, 0.0)
	for f in 4:
		await get_tree().physics_frame
	av.call("play_emote", "wave", "👋", false)
	for f in 10:
		await get_tree().process_frame
	var pb: AnimationNodeStateMachinePlayback = av.get("_tree_playback")
	var state: StringName = pb.get_current_node() if pb != null else &""
	var emote: StringName = av.get("_emote_anim")
	av.free()
	floor_body.free()
	if state != &"emotes_Wave":
		return "état de l'arbre : %s (attendu emotes_Wave)" % state
	return Runner.assert_eq(String(emote), "emotes_Wave", "emote toujours en cours")

## Outil de transfert : les pistes de nœud (hors os) de l'idle de la cible sont reprises en pistes constantes. Sans
## elles, l'AnimationTree (mélange déterministe) ramène ces nœuds à zéro pendant l'emote (Jiub : enfoncé et tourné).
func test_retarget_keeps_idle_node_tracks():
	var R := preload("res://scripts/tools/retarget_mixamo.gd")
	var root_node := Node3D.new()
	var holder := Node3D.new()
	holder.name = "Holder"
	root_node.add_child(holder)
	var ap := AnimationPlayer.new()
	root_node.add_child(ap)
	ap.root_node = ^".."
	var idle := Animation.new()
	var tp := idle.add_track(Animation.TYPE_POSITION_3D)
	idle.track_set_path(tp, ^"Holder")
	idle.position_track_insert_key(tp, 0.0, Vector3(0, 0.76, 0))
	var tb := idle.add_track(Animation.TYPE_ROTATION_3D)
	idle.track_set_path(tb, ^"Holder/Skeleton3D:pelvis")     # piste d'os : non reprise
	idle.rotation_track_insert_key(tb, 0.0, Quaternion.IDENTITY)
	var lib := AnimationLibrary.new()
	lib.add_animation(&"Idle", idle)
	ap.add_animation_library(&"", lib)
	add_child(root_node)
	var tracks: Array = R.idle_node_tracks(ap, &"Idle")
	R.apply_node_tracks(ap, tracks)
	var posed := holder.position
	var emote := Animation.new()
	emote.length = 2.0
	R.add_node_tracks(emote, tracks)
	root_node.free()
	if tracks.size() != 1 or tracks[0][0] != ^"Holder":
		return "pistes de nœud attendues : [Holder], obtenues %s" % [tracks]
	if not posed.is_equal_approx(Vector3(0, 0.76, 0)):
		return "cible non posée comme l'idle (%s)" % posed
	var i := emote.find_track(^"Holder", Animation.TYPE_POSITION_3D)
	if i < 0 or not emote.position_track_interpolate(i, 1.5).is_equal_approx(Vector3(0, 0.76, 0)):
		return "piste constante absente de l'emote"
	return true

## Emote ponctuelle (machine à états) interrompue dès que l'avatar se déplace : le retour à la locomotion ne doit
## pas attendre la fin de l'animation (transition « à la fin », qui faisait durer Wave 4,7 s malgré la marche).
func test_one_shot_emote_cancelled_by_movement():
	var floor_body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(40, 0.1, 40)
	shape.shape = box
	floor_body.add_child(shape)
	floor_body.position = Vector3(0, -0.55, 0)
	add_child(floor_body)
	var av := _spawn()
	av.apply_transform(Vector3.ZERO, 0.0, 0.0)
	for f in 4:
		await get_tree().physics_frame
	av.call("play_emote", "wave", "👋", false)
	for f in 10:
		await get_tree().process_frame
	var pb: AnimationNodeStateMachinePlayback = av.get("_tree_playback")
	var before: StringName = pb.get_current_node()
	# Marche à 3 m/s pendant 0,5 s (positions réseau, comme un joueur distant).
	var pos := Vector3.ZERO
	for f in 30:
		pos += Vector3(0, 0, -0.05)
		av.apply_transform(pos, 0.0, 0.0)
		await get_tree().physics_frame
	var after: StringName = pb.get_current_node()
	var emote: StringName = av.get("_emote_anim")
	av.free()
	floor_body.free()
	if before != &"emotes_Wave":
		return "l'emote n'a pas démarré (%s)" % before
	if after != &"loco" or emote != &"":
		return "toujours dans l'emote après 0,5 s de marche (état %s)" % after
	return true

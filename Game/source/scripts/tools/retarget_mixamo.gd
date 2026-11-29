extends SceneTree
## Transfère des animations Mixamo (FBX, squelette « mixamorig ») sur le squelette d'un avatar et les enregistre
## dans une AnimationLibrary (à brancher sur l'avatar via emote_library + emote_animations, cf. avatar.gd).
##
##   godot --headless --path Game/source --script scripts/tools/retarget_mixamo.gd -- \
##       [--target=res://…/avatar.tscn] <sortie.res> [loop:]Nom=fichier.fbx …
##
## Cible par défaut : l'avatar par défaut (res://scenes/avatar.tscn). Squelettes reconnus : mannequin Universal
## Animation Library (os façon UE : pelvis, spine_01, upperarm_l…) et rig « Bip01 » (Morrowind/3ds Max : Bip01
## Pelvis, Bip01 UpperArm.L…). « loop: » rend l'animation bouclée (emotes qui durent : dance). La bibliothèque
## de sortie est complétée si elle existe déjà.
##
## Pistes de nœud : certains avatars animent aussi des nœuds hors squelette (Jiub : le nœud Bip01_001 qui porte le
## squelette, en position et en rotation). Une animation sans ces pistes les ramènerait à zéro dans l'AnimationTree
## (mélange déterministe) : avatar enfoncé dans le sol et tourné. L'outil reprend donc leur valeur dans l'animation
## d'idle de l'avatar (anim_idle, à t = 0), y pose la cible avant le transfert et les ajoute en pistes constantes.
##
## Principe : pour chaque image, la rotation de chaque os Mixamo par rapport à sa pose de repos (repère monde) est
## appliquée au même os de la cible par rapport à SA pose de repos. Les deux squelettes doivent être en T-pose au
## repos ; la source est tournée pour regarder dans la même direction que la cible. Le bassin suit en plus le
## déplacement des hanches, mis à l'échelle de la taille de la cible. Les pistes sont calculées depuis les pistes de
## l'animation source (aucun AnimationPlayer) : résultat déterministe. Un contrôle compare ensuite la direction de
## chaque segment (bras, doigts, jambes…) entre source et cible.

const DEFAULT_TARGET := "res://scenes/avatar.tscn"
const FPS := 30.0

## Os Mixamo (sans préfixe ni côté) -> os de la cible. « %s » = côté (Left/Right converti par SIDES).
const RIGS := {
	"ual": {
		"probe": "pelvis",
		"pelvis": "pelvis",
		"feet": ["foot_l", "foot_r"],
		"hips": ["thigh_l", "thigh_r"],
		"sides": {"Left": "_l", "Right": "_r"},
		"center": {"Hips": "pelvis", "Spine": "spine_01", "Spine1": "spine_02", "Spine2": "spine_03",
				"Neck": "neck_01", "Head": "Head"},
		"limbs": {"Shoulder": "clavicle%s", "Arm": "upperarm%s", "ForeArm": "lowerarm%s", "Hand": "hand%s",
				"UpLeg": "thigh%s", "Leg": "calf%s", "Foot": "foot%s", "ToeBase": "ball%s",
				"HandThumb1": "thumb_01%s", "HandThumb2": "thumb_02%s", "HandThumb3": "thumb_03%s",
				"HandIndex1": "index_01%s", "HandIndex2": "index_02%s", "HandIndex3": "index_03%s",
				"HandMiddle1": "middle_01%s", "HandMiddle2": "middle_02%s", "HandMiddle3": "middle_03%s",
				"HandRing1": "ring_01%s", "HandRing2": "ring_02%s", "HandRing3": "ring_03%s",
				"HandPinky1": "pinky_01%s", "HandPinky2": "pinky_02%s", "HandPinky3": "pinky_03%s"},
	},
	"bip01": {
		"probe": "Bip01 Pelvis",
		"pelvis": "Bip01 Pelvis",
		"feet": ["Bip01 Foot.L", "Bip01 Foot.R"],
		"hips": ["Bip01 Thigh.L", "Bip01 Thigh.R"],
		"sides": {"Left": ".L", "Right": ".R"},
		"center": {"Hips": "Bip01 Pelvis", "Spine": "Bip01 Spine", "Spine1": "Bip01 Spine1",
				"Spine2": "Bip01 Spine2", "Neck": "Bip01 Neck", "Head": "Bip01 Head"},
		# Main Bip01 : pouce (Finger0/01), index (Finger1/11), et un seul doigt pour les trois autres (Finger2/21).
		"limbs": {"Shoulder": "Bip01 Clavicle%s", "Arm": "Bip01 UpperArm%s", "ForeArm": "Bip01 Forearm%s",
				"Hand": "Bip01 Hand%s", "UpLeg": "Bip01 Thigh%s", "Leg": "Bip01 Calf%s", "Foot": "Bip01 Foot%s",
				"HandThumb1": "Bip01 Finger0%s", "HandThumb2": "Bip01 Finger01%s",
				"HandIndex1": "Bip01 Finger1%s", "HandIndex2": "Bip01 Finger11%s",
				"HandMiddle1": "Bip01 Finger2%s", "HandMiddle2": "Bip01 Finger21%s"},
	},
}


func _init() -> void:
	var args := Array(OS.get_cmdline_user_args())
	var target_path := DEFAULT_TARGET
	if not args.is_empty() and String(args[0]).begins_with("--target="):
		target_path = String(args.pop_front()).trim_prefix("--target=")
	if args.size() < 2:
		push_error("usage : -- [--target=avatar.tscn] <sortie.res> [loop:]Nom=fichier.fbx …")
		quit(2)
		return
	await process_frame
	var out_path := String(args[0])
	var target := (load(target_path) as PackedScene).instantiate() as Node3D
	root.add_child(target)
	var tsk: Skeleton3D = target.find_children("*", "Skeleton3D", true, false)[0]
	var tap: AnimationPlayer = target.find_children("*", "AnimationPlayer", true, false)[0]
	var rig := detect_rig(tsk)
	if rig == "":
		push_error("squelette cible non reconnu (ni mannequin UAL ni Bip01)")
		quit(2)
		return
	var prefix := track_prefix(tap, tsk)
	print("cible %s : rig %s, pistes « %s<os> »" % [target_path, rig, prefix])
	var node_tracks := idle_node_tracks(tap, StringName(target.get("anim_idle")) if "anim_idle" in target else &"")
	apply_node_tracks(tap, node_tracks)
	if not node_tracks.is_empty():
		print("pistes de nœud reprises de l'idle : %s" % ", ".join(node_tracks.map(func(t): return String(t[0]))))
	var lib := AnimationLibrary.new()
	if ResourceLoader.exists(out_path):
		var old := load(out_path) as AnimationLibrary
		if old != null:
			lib = old       # on complète / remplace dans la bibliothèque existante
	for i in range(1, args.size()):
		var spec := String(args[i])
		var loop := spec.begins_with("loop:")
		var pair := spec.trim_prefix("loop:").split("=", true, 1)
		if pair.size() != 2:
			push_error("argument invalide ([loop:]Nom=fichier.fbx attendu) : " + spec)
			quit(2)
			return
		var src := load_fbx(pair[1].replace("~", OS.get_environment("HOME")))
		if src == null:
			quit(1)
			return
		root.add_child(src)
		var ssk: Skeleton3D = src.find_children("*", "Skeleton3D", true, false)[0]
		var sap: AnimationPlayer = src.find_children("*", "AnimationPlayer", true, false)[0]
		var sanim := sap.get_animation(sap.get_animation_list()[0])
		var anim := retarget(sanim, ssk, tsk, rig, prefix)
		add_node_tracks(anim, node_tracks)
		anim.loop_mode = Animation.LOOP_LINEAR if loop else Animation.LOOP_NONE
		var check := verify(sanim, ssk, anim, tsk, rig, prefix)
		src.free()
		if lib.has_animation(pair[0]):
			lib.remove_animation(pair[0])
		lib.add_animation(pair[0], anim)
		print("%s : %.2f s%s, %d pistes — écart des segments : moyen %.1f°, pire %.1f° (%s)" % [
			pair[0], anim.length, " (boucle)" if loop else "", anim.get_track_count(),
			check["mean"], check["worst"], check["worst_seg"]])
	var err := ResourceSaver.save(lib, out_path)
	print("enregistré : %s (%s)" % [out_path, error_string(err)])
	quit(0 if err == OK else 1)


## Pistes de nœud (chemin sans « :os ») de l'animation d'idle : [[chemin, type, valeur à t = 0], …].
static func idle_node_tracks(ap: AnimationPlayer, idle: StringName) -> Array:
	var out := []
	if idle == &"" or not ap.has_animation(idle):
		return out
	var a := ap.get_animation(idle)
	for t in a.get_track_count():
		var path := a.track_get_path(t)
		if path.get_subname_count() > 0:
			continue
		match a.track_get_type(t):
			Animation.TYPE_POSITION_3D: out.append([path, Animation.TYPE_POSITION_3D, a.position_track_interpolate(t, 0.0)])
			Animation.TYPE_ROTATION_3D: out.append([path, Animation.TYPE_ROTATION_3D, a.rotation_track_interpolate(t, 0.0)])
			Animation.TYPE_SCALE_3D: out.append([path, Animation.TYPE_SCALE_3D, a.scale_track_interpolate(t, 0.0)])
	return out


## Pose les nœuds de la cible comme dans l'idle (le transfert se calcule alors dans la position réelle en jeu).
static func apply_node_tracks(ap: AnimationPlayer, tracks: Array) -> void:
	var base := ap.get_node(ap.root_node)
	for tr in tracks:
		var n := base.get_node_or_null(tr[0]) as Node3D
		if n == null:
			continue
		match int(tr[1]):
			Animation.TYPE_POSITION_3D: n.position = tr[2]
			Animation.TYPE_ROTATION_3D: n.quaternion = tr[2]
			Animation.TYPE_SCALE_3D: n.scale = tr[2]


## Ajoute les pistes de nœud en valeurs constantes (deux clés : début et fin).
static func add_node_tracks(anim: Animation, tracks: Array) -> void:
	for tr in tracks:
		var i := anim.add_track(int(tr[1]))
		anim.track_set_path(i, tr[0])
		for time in [0.0, anim.length]:
			match int(tr[1]):
				Animation.TYPE_POSITION_3D: anim.position_track_insert_key(i, time, tr[2])
				Animation.TYPE_ROTATION_3D: anim.rotation_track_insert_key(i, time, tr[2])
				Animation.TYPE_SCALE_3D: anim.scale_track_insert_key(i, time, tr[2])


static func load_fbx(path: String) -> Node3D:
	var doc := FBXDocument.new()
	var state := FBXState.new()
	if doc.append_from_file(path, state) != OK:
		push_error("FBX illisible : " + path)
		return null
	return doc.generate_scene(state) as Node3D


static func detect_rig(sk: Skeleton3D) -> String:
	for rig in RIGS:
		if sk.find_bone(RIGS[rig]["probe"]) >= 0:
			return rig
	return ""


## Préfixe des chemins de piste : chemin du nœud racine de l'AnimationPlayer au squelette, suivi de « : ».
static func track_prefix(ap: AnimationPlayer, sk: Skeleton3D) -> String:
	var base := ap.get_node(ap.root_node)
	return String(base.get_path_to(sk)) + ":"


## Os Mixamo -> os de la cible (nom vide si l'os n'a pas d'équivalent).
static func map_bone(mixamo_name: String, rig := "ual") -> String:
	var r: Dictionary = RIGS[rig]
	var n := mixamo_name.trim_prefix("mixamorig_").trim_prefix("mixamorig:")
	if r["center"].has(n):
		return r["center"][n]
	for side in r["sides"]:
		if n.begins_with(side) and r["limbs"].has(n.substr(side.length())):
			return String(r["limbs"][n.substr(side.length())]) % r["sides"][side]
	return ""


## Direction « avant » d'un squelette au repos (repère monde) : perpendiculaire à l'axe hanche droite -> gauche.
static func _forward(sk: Skeleton3D, left: String, right: String) -> Vector3:
	var gt := sk.global_transform
	var lateral := (gt * sk.get_bone_global_rest(sk.find_bone(left)).origin) \
			- (gt * sk.get_bone_global_rest(sk.find_bone(right)).origin)
	lateral.y = 0.0
	return lateral.normalized().cross(Vector3.UP).normalized()


static func _bone(sk: Skeleton3D, mixamo: String) -> int:
	var b := sk.find_bone("mixamorig_" + mixamo)
	return b if b >= 0 else sk.find_bone("mixamorig:" + mixamo)


## Repère commun : rotation (autour de Y) qui fait regarder la source dans la direction de la cible.
static func _align(ssk: Skeleton3D, tsk: Skeleton3D, rig: String) -> Basis:
	var sf := _forward(ssk, ssk.get_bone_name(_bone(ssk, "LeftUpLeg")), ssk.get_bone_name(_bone(ssk, "RightUpLeg")))
	var tf := _forward(tsk, RIGS[rig]["hips"][0], RIGS[rig]["hips"][1])
	return Basis(Vector3.UP, atan2(sf.cross(tf).y, sf.dot(tf)))


## Hauteur (monde) du bassin au-dessus de la cheville la plus basse, au repos.
static func _pelvis_height(sk: Skeleton3D, pelvis: int, feet: Array) -> float:
	var gt := sk.global_transform
	var low := INF
	for f in feet:
		low = minf(low, (gt * sk.get_bone_global_rest(f).origin).y)
	return (gt * sk.get_bone_global_rest(pelvis).origin).y - low


## Cœur du transfert : `sanim` anime `ssk` ; retourne une animation pour `tsk` (pistes « <prefix><os> »).
static func retarget(sanim: Animation, ssk: Skeleton3D, tsk: Skeleton3D, rig: String, prefix: String) -> Animation:
	var pairs := {}     # index os cible -> index os source
	for i in ssk.get_bone_count():
		var tname := map_bone(ssk.get_bone_name(i), rig)
		var ti := tsk.find_bone(tname) if tname != "" else -1
		if ti >= 0:
			pairs[ti] = i
	var st := _tracks(sanim, ssk)
	var s_hips := _bone(ssk, "Hips")
	var t_pelvis := tsk.find_bone(RIGS[rig]["pelvis"])
	var s_feet := [_bone(ssk, "LeftFoot"), _bone(ssk, "RightFoot")]
	var t_feet := [tsk.find_bone(RIGS[rig]["feet"][0]), tsk.find_bone(RIGS[rig]["feet"][1])]
	var scale := _pelvis_height(tsk, t_pelvis, t_feet) / maxf(_pelvis_height(ssk, s_hips, s_feet), 0.001)
	var align := _align(ssk, tsk, rig)

	var out := Animation.new()
	out.length = sanim.length
	var t_rot_track := {}
	for ti in pairs:
		var tr := out.add_track(Animation.TYPE_ROTATION_3D)
		out.track_set_path(tr, NodePath(prefix + tsk.get_bone_name(ti)))
		t_rot_track[ti] = tr
	var pelvis_track := out.add_track(Animation.TYPE_POSITION_3D)
	out.track_set_path(pelvis_track, NodePath(prefix + tsk.get_bone_name(t_pelvis)))

	# Repères monde (rotation seule pour les os ; base complète, échelle comprise, pour le déplacement du bassin).
	var sw := align * ssk.global_transform.basis.orthonormalized()
	var tw := tsk.global_transform.basis.orthonormalized()
	var tw_full_inv := tsk.global_transform.basis.inverse()
	var order := _hierarchy_order(tsk)
	var frames := int(ceil(sanim.length * FPS))
	for f in frames + 1:
		var time := minf(f / FPS, sanim.length)
		var sg := pose_globals(sanim, ssk, st, time)
		var tg: Array[Transform3D] = []
		tg.resize(tsk.get_bone_count())
		for tb in order:
			var rest := tsk.get_bone_rest(tb)
			var p := tsk.get_bone_parent(tb)
			var parent_g := tg[p] if p >= 0 else Transform3D.IDENTITY
			var local_pos := rest.origin
			var global_basis: Basis
			if pairs.has(tb):
				var sb: int = pairs[tb]
				# Écart à la pose de repos, en repère monde, transposé sur le repos de l'os cible.
				var delta := (sw * sg[sb].basis.orthonormalized()) * (sw * ssk.get_bone_global_rest(sb).basis.orthonormalized()).inverse()
				global_basis = tw.inverse() * (delta * (tw * tsk.get_bone_global_rest(tb).basis.orthonormalized()))
			else:
				global_basis = parent_g.basis * rest.basis
			if tb == t_pelvis:
				var d := align * (ssk.global_transform.basis * (sg[s_hips].origin - ssk.get_bone_global_rest(s_hips).origin)) * scale
				var want := tsk.get_bone_global_rest(tb).origin + tw_full_inv * d
				local_pos = parent_g.affine_inverse() * want
			var local_basis := (parent_g.basis.orthonormalized().inverse() * global_basis.orthonormalized()).orthonormalized()
			tg[tb] = parent_g * Transform3D(local_basis, local_pos)
			if t_rot_track.has(tb):
				out.rotation_track_insert_key(t_rot_track[tb], time, local_basis.get_rotation_quaternion())
			if tb == t_pelvis:
				out.position_track_insert_key(pelvis_track, time, local_pos)
	return out


## Contrôle : écart angulaire (monde, source alignée) de la direction des segments os -> enfant, sur 11 instants.
static func verify(sanim: Animation, ssk: Skeleton3D, tanim: Animation, tsk: Skeleton3D, rig: String, prefix: String) -> Dictionary:
	var align := _align(ssk, tsk, rig)
	var st := _tracks(sanim, ssk)
	var tt := _tracks(tanim, tsk, prefix)
	var segs := []     # [os source, enfant source, os cible, enfant cible]
	for sb in ssk.get_bone_count():
		var tb := tsk.find_bone(map_bone(ssk.get_bone_name(sb), rig))
		if tb < 0:
			continue
		for sc in ssk.get_bone_children(sb):
			var tc := tsk.find_bone(map_bone(ssk.get_bone_name(sc), rig))
			if tc >= 0 and tsk.get_bone_parent(tc) == tb:
				segs.append([sb, sc, tb, tc])
	var sum := 0.0
	var n := 0
	var worst := 0.0
	var worst_seg := ""
	for k in 11:
		var time := sanim.length * k / 10.0
		var sg := pose_globals(sanim, ssk, st, time)
		var tg := pose_globals(tanim, tsk, tt, time)
		for s in segs:
			var ds: Vector3 = align * (ssk.global_transform.basis * (sg[s[1]].origin - sg[s[0]].origin))
			var dt: Vector3 = tsk.global_transform.basis * (tg[s[3]].origin - tg[s[2]].origin)
			var rs: Vector3 = align * (ssk.global_transform.basis * (ssk.get_bone_global_rest(s[1]).origin - ssk.get_bone_global_rest(s[0]).origin))
			var rt: Vector3 = tsk.global_transform.basis * (tsk.get_bone_global_rest(s[3]).origin - tsk.get_bone_global_rest(s[2]).origin)
			# Écart propre au transfert : celui du mouvement, moins celui qui existe déjà au repos.
			var ang := maxf(rad_to_deg(ds.angle_to(dt)) - rad_to_deg(rs.angle_to(rt)), 0.0)
			sum += ang
			n += 1
			if ang > worst:
				worst = ang
				worst_seg = "%s -> %s" % [tsk.get_bone_name(s[2]), tsk.get_bone_name(s[3])]
	return {"mean": sum / maxf(n, 1), "worst": worst, "worst_seg": worst_seg}


## Pistes d'une animation par os : [rotations, positions] (os -> index de piste).
static func _tracks(anim: Animation, sk: Skeleton3D, prefix := "") -> Array:
	var rot := {}
	var pos := {}
	for t in anim.get_track_count():
		var path := String(anim.track_get_path(t))
		if prefix != "" and not path.begins_with(prefix):
			continue
		var bone := sk.find_bone(String(anim.track_get_path(t).get_concatenated_subnames()))
		if bone < 0:
			continue
		match anim.track_get_type(t):
			Animation.TYPE_ROTATION_3D: rot[bone] = t
			Animation.TYPE_POSITION_3D: pos[bone] = t
	return [rot, pos]


## Poses globales (repère du squelette) de tous les os à l'instant `time`, d'après les pistes de `anim`.
static func pose_globals(anim: Animation, sk: Skeleton3D, tracks: Array, time: float) -> Array[Transform3D]:
	var g: Array[Transform3D] = []
	g.resize(sk.get_bone_count())
	for b in _hierarchy_order(sk):
		var rest := sk.get_bone_rest(b)
		var rot := rest.basis.get_rotation_quaternion()
		var pos := rest.origin
		if tracks[0].has(b):
			rot = anim.rotation_track_interpolate(tracks[0][b], time)
		if tracks[1].has(b):
			pos = anim.position_track_interpolate(tracks[1][b], time)
		var p := sk.get_bone_parent(b)
		var local := Transform3D(Basis(rot), pos)
		g[b] = g[p] * local if p >= 0 else local
	return g


## Os triés parents d'abord.
static func _hierarchy_order(sk: Skeleton3D) -> PackedInt32Array:
	var order := PackedInt32Array()
	var queue := sk.get_parentless_bones()
	while not queue.is_empty():
		var b := queue[0]
		queue.remove_at(0)
		order.append(b)
		queue.append_array(sk.get_bone_children(b))
	return order

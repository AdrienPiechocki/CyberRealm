extends SkeletonModifier3D
## Inclinaison (pitch) de la tête d'un avatar skinné d'un seul tenant : fait pivoter l'os de la tête APRÈS
## l'animation, autour de l'axe latéral de l'avatar (son X local). Sert quand l'avatar n'a pas de nœud de tête
## séparé à faire tourner (pitch_pivot_path vide, cf. avatar.gd).

var bone_name := ""
var pitch := 0.0          # rad ; positif = la tête se relève
var avatar: Node3D = null # repère dont l'axe X sert d'axe de rotation

func _process_modification_with_delta(_delta: float) -> void:
	if absf(pitch) < 0.0001 or avatar == null:
		return
	var sk := get_skeleton()
	if sk == null:
		return
	var bone := sk.find_bone(bone_name)
	if bone < 0:
		return
	var axis := (sk.global_basis.inverse() * avatar.global_basis.x).normalized()
	if axis == Vector3.ZERO:
		return
	var global_rot := sk.get_bone_global_pose(bone).basis.orthonormalized()
	var rotated := Basis(axis, pitch) * global_rot
	var parent := sk.get_bone_parent(bone)
	var parent_rot := sk.get_bone_global_pose(parent).basis.orthonormalized() if parent >= 0 else Basis.IDENTITY
	sk.set_bone_pose_rotation(bone, (parent_rot.inverse() * rotated).get_rotation_quaternion())

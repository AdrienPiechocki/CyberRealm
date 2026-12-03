extends Node
## Avatar en fondu : dessiné après les fenêtres situées derrière lui.

const Runner = preload("res://tests/runner.gd")
const Sorting = preload("res://scripts/windows/windows_3d/sorting.gd")

func _quad(z: float) -> MeshInstance3D:
	var q := MeshInstance3D.new()
	add_child(q)
	q.global_position = Vector3(0, 0, z)
	return q

func test_priority_after_windows_behind_avatar():
	# Caméra à l'origine regardant vers -Z ; ordre du fond vers l'avant.
	var far := _quad(-6.0)
	var behind := _quad(-4.0)
	var front := _quad(-1.0)
	var order := [[6.0, far, 1], [4.0, behind, 2], [1.0, front, 3]]
	var between := Sorting.faded_priority(order, Vector3.ZERO, Vector3(0, 0, -2))
	var nearest := Sorting.faded_priority(order, Vector3.ZERO, Vector3(0, 0, -0.5))
	var beyond := Sorting.faded_priority(order, Vector3.ZERO, Vector3(0, 0, -9))
	for q in [far, behind, front]:
		q.free()
	var r: Variant = Runner.assert_eq(between, 7, "après les deux fenêtres du fond, avant celle de devant")
	if r is String: return r
	r = Runner.assert_eq(nearest, 11, "devant tout")
	if r is String: return r
	return Runner.assert_eq(beyond, 0, "derrière tout")

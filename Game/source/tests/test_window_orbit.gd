extends Node
## Tests : fenêtres en orbite du joueur (scripts/windows/windows_3d/orbit.gd).

const Runner := preload("res://tests/runner.gd")
const Windows3D := preload("res://scripts/windows/windows_3d.gd")

func _setup() -> Array:
	var w3d := Windows3D.new()
	add_child(w3d)
	var player := Node3D.new()
	add_child(player)
	w3d.player = player
	var quad := Node3D.new()
	add_child(quad)
	quad.global_position = Vector3(1, 1, -2)
	quad.rotation = Vector3(0, 0.5, 0)
	w3d.quads[7] = quad
	return [w3d, player, quad]

func _free(nodes: Array) -> void:
	for n in nodes:
		n.queue_free()

func test_suit_la_position_pas_la_rotation() -> Variant:
	var n := _setup()
	var w3d: Windows3D = n[0]
	var player: Node3D = n[1]
	var quad: Node3D = n[2]
	var r = Runner.assert_true(w3d.toggle_orbit(7) and w3d.is_window_orbiting(7), "orbite activée")
	if r is String: return r
	player.global_position = Vector3(10, 2, 0)
	player.rotation = Vector3(0, 2.0, 0)
	w3d.orbit._physics_process(0.0)
	r = Runner.assert_true(quad.global_position.is_equal_approx(Vector3(11, 3, -2)), "suit la position : %s" % quad.global_position)
	if r is String: return r
	r = Runner.assert_true(is_equal_approx(quad.rotation.y, 0.5), "rotation inchangée")
	if r is String: return r
	# Déplacée par autre chose (saisie…) : le nouveau décalage est gardé.
	quad.global_position = Vector3(10, 2, 5)
	w3d.orbit._physics_process(0.0)
	player.global_position = Vector3(0, 0, 0)
	w3d.orbit._physics_process(0.0)
	r = Runner.assert_true(quad.global_position.is_equal_approx(Vector3(0, 0, 5)), "nouvelle place reprise : %s" % quad.global_position)
	if r is String: return r
	# Désactivée : reste sur place.
	r = Runner.assert_true(not w3d.toggle_orbit(7), "orbite désactivée")
	if r is String: return r
	player.global_position = Vector3(50, 0, 0)
	w3d.orbit._physics_process(0.0)
	r = Runner.assert_true(quad.global_position.is_equal_approx(Vector3(0, 0, 5)), "ne suit plus")
	_free(n)
	return r

func test_fenetre_fermee_oubliee() -> Variant:
	var n := _setup()
	var w3d: Windows3D = n[0]
	w3d.toggle_orbit(7)
	w3d.quads.erase(7)
	w3d.orbit._physics_process(0.0)
	var r = Runner.assert_true(not w3d.is_window_orbiting(7), "oubliée")
	_free(n)
	return r

func test_groupe_suit_et_garde_sa_forme() -> Variant:
	var n := _setup()
	var w3d: Windows3D = n[0]
	var player: Node3D = n[1]
	var quad: Node3D = n[2]
	var q2 := Node3D.new()
	add_child(q2)
	q2.global_position = Vector3(3, 1, -2)
	w3d.quads[8] = q2
	n.append(q2)
	var r = Runner.assert_true(w3d.orbit.toggle_group(7, [7, 8]), "groupe en orbite")
	if r is String: _free(n); return r
	r = Runner.assert_true(w3d.is_window_orbiting(7) and w3d.is_window_orbiting(8), "toutes les fenêtres du groupe")
	if r is String: _free(n); return r
	player.global_position = Vector3(5, 0, 0)
	w3d.orbit._physics_process(0.0)
	r = Runner.assert_true(quad.global_position.is_equal_approx(Vector3(6, 1, -2)) \
			and q2.global_position.is_equal_approx(Vector3(8, 1, -2)), "forme du groupe gardée")
	if r is String: _free(n); return r
	# Une seule fenêtre en orbite (Super+O) : Super+Maj+O depuis elle sort tout le groupe.
	w3d.toggle_orbit(8)
	r = Runner.assert_true(not w3d.orbit.toggle_group(7, [7, 8]) and not w3d.is_window_orbiting(7) \
			and not w3d.is_window_orbiting(8), "groupe sorti de l'orbite")
	if r is String: _free(n); return r
	w3d.toggle_orbit(8)
	r = Runner.assert_true(w3d.orbit.toggle_group(7, [7, 8]) and w3d.is_window_orbiting(7) \
			and w3d.is_window_orbiting(8), "groupe partiellement en orbite : tout le groupe y entre")
	_free(n)
	return r

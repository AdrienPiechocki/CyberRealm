extends Node
## Tests : mode vol du joueur (scripts/player/player.gd, fly_direction).

const Runner := preload("res://tests/runner.gd")
const Player := preload("res://scripts/player/player.gd")

func _approx(a: Vector3, b: Vector3, msg: String):
	return Runner.assert_true(a.is_equal_approx(b), "%s : %s" % [msg, a])

func test_fly_direction() -> Variant:
	var fwd := Vector2(0, -1)
	var r = _approx(Player.fly_direction(0.0, 0.0, fwd, false), Vector3(0, 0, -1), "avancer à l'horizontale")
	if r is String: return r
	r = _approx(Player.fly_direction(0.0, PI / 2.0, fwd, false), Vector3(0, 1, 0), "regard en haut : monter")
	if r is String: return r
	r = _approx(Player.fly_direction(0.0, -PI / 4.0, fwd, false), Vector3(0, -sqrt(0.5), -sqrt(0.5)), "regard en bas : descendre")
	if r is String: return r
	r = _approx(Player.fly_direction(PI / 2.0, 0.0, fwd, false), Vector3(-1, 0, 0), "lacet de la vue")
	if r is String: return r
	r = _approx(Player.fly_direction(0.0, 0.0, Vector2.ZERO, true), Vector3.UP, "saut tenu : monter")
	if r is String: return r
	r = _approx(Player.fly_direction(0.0, 0.0, Vector2.ZERO, false, true), Vector3.DOWN, "fly_down tenu : descendre")
	if r is String: return r
	r = _approx(Player.fly_direction(0.0, 0.0, Vector2.ZERO, true, true), Vector3.ZERO, "monter + descendre : s'annulent")
	if r is String: return r
	r = Runner.assert_true(is_equal_approx(Player.fly_direction(0.0, 0.0, fwd, true).length(), 1.0), "vitesse bornée")
	if r is String: return r
	return _approx(Player.fly_direction(1.0, 0.3, Vector2.ZERO, false), Vector3.ZERO, "sans entrée : sur place")

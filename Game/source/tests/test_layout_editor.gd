extends Node
## Tests : éditeur de disposition des écrans secondaires (scripts/ui/pause/layout_editor.gd).

const Runner := preload("res://tests/runner.gd")
const Editor := preload("res://scripts/ui/pause/layout_editor.gd")

var _emitted: Array = []

func _click(e, pos: Vector2, to = null, button := MOUSE_BUTTON_LEFT) -> void:
	var b := InputEventMouseButton.new()
	b.button_index = button
	b.pressed = true
	b.position = pos
	e._gui_input(b)
	if button != MOUSE_BUTTON_LEFT:
		return
	if to != null:
		var m := InputEventMouseMotion.new()
		m.position = to
		e._gui_input(m)
	var u := InputEventMouseButton.new()
	u.button_index = MOUSE_BUTTON_LEFT
	u.position = to if to != null else pos
	e._gui_input(u)

# Trois cases superposées au centre : A (0) dessous, B (1), C (2) dessus.
func _editor() -> Control:
	var e = Editor.new()
	add_child(e)
	e.setup([Rect2(0.3, 0.3, 0.4, 0.4), Rect2(0.2, 0.2, 0.6, 0.6), Rect2(0, 0, 1, 1)], ["A", "B", "C"], Vector2(1000, 1000), 1000.0)
	e.size = Vector2(1000, 1000)
	_emitted.clear()
	e.layout_changed.connect(func(r, o): _emitted.append([r, o]))
	return e

func test_clic_fait_passer_devant() -> Variant:
	var e := _editor()
	var center := Vector2(500, 500)
	_click(e, center)
	var r = Runner.assert_eq([e.selected, _emitted.size()], [2, 0], "1er clic : C (déjà dessus), rien à enregistrer")
	if r is String: return r
	# Re-clics : la plus en dessous passe devant, toutes y passent tour à tour.
	var tops := []
	for i in 3:
		_click(e, center)
		tops.append(e.labels[-1])
	r = Runner.assert_eq(tops, ["A", "B", "C"], "rotation des cases superposées")
	if r is String: return r
	r = Runner.assert_eq(_emitted[0][1], [1, 2, 0], "ordre émis : A passe devant (ancien index 0 en dernier)")
	if r is String: return r
	# Clic sur la partie visible d'une case en dessous (hors des autres) : elle passe devant.
	e.queue_free()
	e = _editor()
	_click(e, Vector2(250, 250)) # dans B et C, pas dans A ; C dessus
	_click(e, Vector2(250, 250))
	r = Runner.assert_eq([e.labels[-1], _emitted[-1][1]], ["B", [0, 2, 1]], "re-clic : B devant")
	e.queue_free()
	return r

func test_glisser_ne_fait_pas_tourner() -> Variant:
	var e := _editor()
	_click(e, Vector2(500, 500))
	_click(e, Vector2(500, 500)) # A (la plus petite) passe devant
	_emitted.clear()
	_click(e, Vector2(500, 500), Vector2(600, 500)) # glissé : A bouge, pas de rotation
	var r = Runner.assert_true(e.labels[-1] == "A" and _emitted.size() == 1 and _emitted[0][1] == [0, 1, 2] \
		and _emitted[0][0][2].position.is_equal_approx(Vector2(0.4, 0.3)), "glissé : %s" % [_emitted])
	e.queue_free()
	return r

func test_clic_droit_retire() -> Variant:
	var e := _editor()
	_click(e, Vector2(500, 500), null, MOUSE_BUTTON_RIGHT)
	var r = Runner.assert_eq(_emitted[0][1], [0, 1], "C retirée")
	e.queue_free()
	return r

func test_ratio_garde() -> Variant:
	var e = Editor.new()
	add_child(e)
	# Portrait : le plus grand côté (hauteur) fait la taille demandée.
	e.setup([Rect2(0, 0, 0.5, 0.5)], [], Vector2(1080, 1920), 560.0)
	var r = Runner.assert_eq(e.custom_minimum_size, Vector2(315, 560), "portrait : 315×560")
	if r is String: return r
	# Paysage étiré par le conteneur (plus large que le ratio) : la miniature reste en 16:9, centrée.
	e.setup([Rect2(0, 0, 0.5, 0.5)], [], Vector2(1920, 1080), 960.0)
	e.size = Vector2(1200, 540)
	r = Runner.assert_eq(e._area(), Rect2(120, 0, 960, 540), "zone au ratio de l'écran")
	if r is String: return r
	# Case 0 = quart haut-gauche de la miniature : (120..600, 0..270). Un clic juste à gauche n'y est pas.
	r = Runner.assert_eq([e._hits(Vector2(400, 150)), e._hits(Vector2(100, 150))], [[0], []], "souris dans la zone")
	if r is String: return r
	r = Runner.assert_true(e._to_norm(Vector2(600, 270)).is_equal_approx(Vector2(0.5, 0.5)), "coordonnées normalisées")
	e.queue_free()
	return r

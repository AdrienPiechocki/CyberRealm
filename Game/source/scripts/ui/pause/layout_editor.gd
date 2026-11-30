extends Control
## Éditeur de disposition d'un écran secondaire (menu pause > Display) : l'écran
## en miniature, une case par fenêtre, dans l'ordre d'empilement (la dernière
## dessus). Glisser une case la déplace, glisser l'un de ses 4 coins la
## redimensionne, le coin opposé restant fixe (aimantation sur la grille de
## SecondaryScreenConfig.GRID_STEP) ; clic droit la retire.
##
## Superpositions, tout au clic : la case cliquée passe devant (sa fenêtre aussi
## sur l'écran) ; un clic sans glisser sur des cases superposées dont celle du
## dessus est déjà sélectionnée fait passer devant la plus en dessous — des clics
## répétés font donc tourner toutes les cases sous le pointeur.
##
## Les changements sont émis au relâchement (layout_changed) ; le menu enregistre
## et reconstruit la page : la sélection lui est remontée (selection_changed)
## pour être rendue à l'éditeur reconstruit.

const Config := preload("res://scripts/secondary_screen_config.gd")
const HANDLE_PX := 14.0
const COLORS := [
	Color(0.29, 0.59, 1.0), Color(0.95, 0.55, 0.2), Color(0.4, 0.8, 0.45),
	Color(0.85, 0.35, 0.75), Color(0.95, 0.85, 0.3), Color(0.35, 0.85, 0.85),
]

## rects : [Rect2 normalisés] ; order[i] : ancien index de la case i (une case
## retirée en est absente), pour réordonner les fenêtres des cases.
signal layout_changed(rects: Array, order: Array)
signal selection_changed(index: int)

var rects: Array = [] # Rect2 normalisés 0..1, dans l'ordre d'empilement
var labels: Array = [] # texte affiché dans chaque case
var screen_size := Vector2(1920, 1080)
var selected := -1
var orientation := 0 # degrés (Config.ORIENTATIONS) : bord du bas d'origine de la dalle dessiné

var _drag := -1 # case en cours de glissement
var _corner := -1 # coin saisi (Config.Corner), -1 : déplacement
var _grab_offset := Vector2.ZERO # position de la souris dans la case (normalisée)
var _changed := false
var _moved := false # la case a bougé pendant ce clic (pas de rotation de la pile)
var _cycle: Array = [] # cases sous le clic, du dessus vers le dessous (clic sans glisser)
var _order: Array = [] # ancien index de chaque case (réordonnancement en cours)

## `extent` : plus grand côté de la miniature (px) ; l'autre suit le ratio de l'écran.
func setup(p_rects: Array, p_labels: Array, p_screen_size: Vector2, extent: float = 560.0, p_selected: int = -1) -> void:
	rects = p_rects.duplicate()
	labels = p_labels
	screen_size = p_screen_size
	selected = p_selected if p_selected < rects.size() else -1
	_order = range(rects.size())
	var k := extent / maxf(maxf(screen_size.x, screen_size.y), 1.0)
	custom_minimum_size = (screen_size * k).round()
	size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mouse_filter = Control.MOUSE_FILTER_STOP
	queue_redraw()

# Miniature de l'écran : le plus grand rectangle au ratio de l'écran centré dans le
# contrôle. Tout (dessin, souris) passe par elle : le ratio est gardé même si le
# conteneur étire le contrôle.
func _area() -> Rect2:
	var k := minf(size.x / maxf(screen_size.x, 1.0), size.y / maxf(screen_size.y, 1.0))
	var a := screen_size * k
	return Rect2((size - a) / 2.0, a)

# Position du contrôle -> coordonnées normalisées de l'écran.
func _to_norm(pos: Vector2) -> Vector2:
	var a := _area()
	return (pos - a.position) / a.size

func _to_px(r: Rect2) -> Rect2:
	var a := _area()
	return Rect2(a.position + r.position * a.size, r.size * a.size)

# Cases sous `pos`, du dessus vers le dessous.
func _hits(pos: Vector2) -> Array:
	var out := []
	for i in range(rects.size() - 1, -1, -1):
		if _to_px(rects[i]).grow(2.0).has_point(pos):
			out.append(i)
	return out

# Carrés des poignées d'une case, dans l'ordre de Config.Corner.
func _handles(i: int) -> Array:
	var px := _to_px(rects[i])
	var h := Vector2(HANDLE_PX, HANDLE_PX)
	return [Rect2(px.position, h), Rect2(Vector2(px.end.x - HANDLE_PX, px.position.y), h),
		Rect2(px.end - h, h), Rect2(Vector2(px.position.x, px.end.y - HANDLE_PX), h)]

func _corner_at(i: int, pos: Vector2) -> int:
	var hs := _handles(i)
	for c in hs.size():
		if hs[c].grow(2.0).has_point(pos):
			return c
	return -1

# Case et coin saisis par un clic en `pos` : [case, coin] (coin -1 : déplacement).
# Poignées d'abord (du dessus vers le dessous : un coin dépassant d'une case
# recouverte reste saisissable), puis la case du dessus.
func _pick(pos: Vector2, hits: Array) -> Array:
	for i in range(rects.size() - 1, -1, -1):
		var c := _corner_at(i, pos)
		if c >= 0:
			return [i, c]
	if hits.is_empty():
		return [-1, -1]
	return [hits[0], -1]

# La case `i` passe devant (dernière de la pile) ; renvoie son nouvel index.
func _raise(i: int) -> int:
	var last := rects.size() - 1
	if i < 0 or i == last:
		return i
	rects.append(rects.pop_at(i))
	_order.append(_order.pop_at(i))
	if i < labels.size():
		labels.append(labels.pop_at(i))
	_changed = true
	return last

func _emit_layout() -> void:
	_changed = false
	layout_changed.emit(rects.duplicate(), _order.duplicate())
	_order = range(rects.size())

func _select(i: int) -> void:
	if i == selected:
		return
	selected = i
	selection_changed.emit(i)
	queue_redraw()

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				var hits := _hits(mb.position)
				var picked := _pick(mb.position, hits)
				# Re-clic sur la case du dessus déjà sélectionnée : au relâchement sans
				# glisser, la plus en dessous passe devant.
				_cycle = hits if picked[1] < 0 and picked[0] == selected and hits.size() > 1 else []
				_drag = _raise(picked[0])
				if not _cycle.is_empty():
					_cycle = _hits(mb.position) # index après _raise
				_corner = picked[1]
				if _drag >= 0:
					_grab_offset = _to_norm(mb.position) - rects[_drag].position
				_select(_drag)
				queue_redraw()
			elif _drag >= 0:
				var moved := _moved
				_drag = -1
				_moved = false
				if not moved and not _cycle.is_empty():
					_select(_raise(_cycle[-1]))
				_cycle = []
				if _changed:
					_emit_layout()
				queue_redraw()
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			var hits := _hits(mb.position)
			if not hits.is_empty():
				var i: int = hits[0]
				rects.remove_at(i)
				_order.remove_at(i)
				selected = -1
				selection_changed.emit(-1)
				_emit_layout()
			accept_event()
	elif event is InputEventMouseMotion:
		var pos := (event as InputEventMouseMotion).position
		if _drag < 0:
			_update_cursor(pos)
			return
		var p := _to_norm(pos)
		var r: Rect2 = rects[_drag]
		var moved: Rect2
		if _corner >= 0:
			moved = Config.resize_corner(r, _corner, p)
		else:
			moved = Config.snap_rect(Rect2(p - _grab_offset, r.size))
		if moved != rects[_drag]:
			rects[_drag] = moved
			_changed = true
			_moved = true
			queue_redraw()
		accept_event()

func _update_cursor(pos: Vector2) -> void:
	var picked := _pick(pos, _hits(pos))
	match picked[1]:
		Config.Corner.TOP_LEFT, Config.Corner.BOTTOM_RIGHT:
			mouse_default_cursor_shape = Control.CURSOR_FDIAGSIZE
		Config.Corner.TOP_RIGHT, Config.Corner.BOTTOM_LEFT:
			mouse_default_cursor_shape = Control.CURSOR_BDIAGSIZE
		_:
			mouse_default_cursor_shape = Control.CURSOR_MOVE if picked[0] >= 0 else Control.CURSOR_ARROW

func _draw() -> void:
	var font := get_theme_default_font()
	var area := _area()
	draw_rect(area, Color(0.07, 0.08, 0.1))
	# Grille d'aimantation, un trait tous les 4 pas (20 %).
	var grid := Color(1, 1, 1, 0.06)
	var steps := int(round(1.0 / Config.GRID_STEP))
	for k in range(4, steps, 4):
		var f := k * Config.GRID_STEP
		var x := area.position.x + f * area.size.x
		var y := area.position.y + f * area.size.y
		draw_line(Vector2(x, area.position.y), Vector2(x, area.end.y), grid)
		draw_line(Vector2(area.position.x, y), Vector2(area.end.x, y), grid)
	if rects.is_empty():
		draw_string(font, Vector2(area.position.x, area.get_center().y), "Wallpaper only — add a window below", HORIZONTAL_ALIGNMENT_CENTER,
			area.size.x, 14, Color(0.6, 0.65, 0.75))
	for i in rects.size():
		var px := _to_px(rects[i])
		var c: Color = COLORS[i % COLORS.size()]
		draw_rect(px, Color(c, 0.45 if i == selected else 0.28))
		draw_rect(px, c, false, 2.0)
		for h in _handles(i):
			draw_rect(h, Color(c, 0.9))
		var text := "%d" % (i + 1)
		if i < labels.size() and String(labels[i]) != "":
			text += "  " + String(labels[i])
		draw_string(font, px.position + Vector2(HANDLE_PX + 4, 18), text, HORIZONTAL_ALIGNMENT_LEFT, maxf(px.size.x - HANDLE_PX * 2 - 8, 1.0), 13, Color(0.92, 0.94, 0.97))
		var pct := "%d×%d %%" % [int(round(rects[i].size.x * 100)), int(round(rects[i].size.y * 100))]
		draw_string(font, px.position + Vector2(HANDLE_PX + 4, 34), pct, HORIZONTAL_ALIGNMENT_LEFT, maxf(px.size.x - HANDLE_PX * 2 - 8, 1.0), 11, Color(0.7, 0.74, 0.8))
	# Case sélectionnée : contour et poignées par-dessus les autres cases, pour
	# rester visible et saisissable même recouverte.
	if selected >= 0 and selected < rects.size():
		var c: Color = COLORS[selected % COLORS.size()]
		draw_rect(_to_px(rects[selected]), Color.WHITE, false, 2.0)
		for h in _handles(selected):
			draw_rect(h, c)
			draw_rect(h, Color.WHITE, false, 1.0)
	draw_rect(area, Color(1, 1, 1, 0.25), false, 1.0)
	draw_native_bottom(self, area, orientation)

## Pose physique de l'écran sur une miniature (contenu droit) : bandeau épais sur
## le côté où se trouve le bas d'origine de la dalle (pied, logo), comme le bord
## inférieur épais d'un moniteur. Partagé avec le sélecteur de Super+M.
static func draw_native_bottom(ci: CanvasItem, area: Rect2, degrees: int) -> void:
	const T := 6.0
	var band: Rect2
	match Config.native_bottom_side(degrees):
		SIDE_LEFT:
			band = Rect2(area.position, Vector2(T, area.size.y))
		SIDE_TOP:
			band = Rect2(area.position, Vector2(area.size.x, T))
		SIDE_RIGHT:
			band = Rect2(Vector2(area.end.x - T, area.position.y), Vector2(T, area.size.y))
		_:
			band = Rect2(Vector2(area.position.x, area.end.y - T), Vector2(area.size.x, T))
	ci.draw_rect(band, Color(0.55, 0.6, 0.7, 0.85))

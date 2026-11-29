extends Control
## Éditeur de disposition libre d'un écran secondaire (menu pause > Display) :
## l'écran en miniature, une case par fenêtre. Glisser une case la déplace,
## glisser son coin bas-droit la redimensionne (aimantation sur la grille de
## SecondaryScreenConfig.GRID_STEP), clic droit la retire. Les changements sont
## émis au relâchement (rects_changed) ; le menu enregistre et reconstruit la page.

const Config := preload("res://scripts/secondary_screen_config.gd")
const HANDLE_PX := 14.0
const COLORS := [
	Color(0.29, 0.59, 1.0), Color(0.95, 0.55, 0.2), Color(0.4, 0.8, 0.45),
	Color(0.85, 0.35, 0.75), Color(0.95, 0.85, 0.3), Color(0.35, 0.85, 0.85),
]

## rects : [Rect2 normalisés], removed : index de la case retirée (-1 : aucune).
signal rects_changed(rects: Array, removed: int)

var rects: Array = [] # Rect2 normalisés 0..1, dans l'ordre d'empilement
var labels: Array = [] # texte affiché dans chaque case
var screen_size := Vector2(1920, 1080)

var _drag := -1 # case en cours de glissement
var _resizing := false
var _grab_offset := Vector2.ZERO # position de la souris dans la case (normalisée)
var _changed := false

func setup(p_rects: Array, p_labels: Array, p_screen_size: Vector2, width: float = 560.0) -> void:
	rects = p_rects.duplicate()
	labels = p_labels
	screen_size = p_screen_size
	custom_minimum_size = Vector2(width, width * screen_size.y / maxf(screen_size.x, 1.0))
	size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	mouse_filter = Control.MOUSE_FILTER_STOP
	queue_redraw()

func _to_px(r: Rect2) -> Rect2:
	return Rect2(r.position * size, r.size * size)

func _hit(pos: Vector2) -> int:
	for i in range(rects.size() - 1, -1, -1): # la case du dessus d'abord
		if _to_px(rects[i]).grow(2.0).has_point(pos):
			return i
	return -1

func _on_handle(i: int, pos: Vector2) -> bool:
	var end := _to_px(rects[i]).end
	return pos.x >= end.x - HANDLE_PX and pos.y >= end.y - HANDLE_PX

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_drag = _hit(mb.position)
				if _drag >= 0:
					_resizing = _on_handle(_drag, mb.position)
					_grab_offset = mb.position / size - rects[_drag].position
			elif _drag >= 0:
				_drag = -1
				if _changed:
					_changed = false
					rects_changed.emit(rects.duplicate(), -1)
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			var i := _hit(mb.position)
			if i >= 0 and rects.size() > 1:
				rects.remove_at(i)
				rects_changed.emit(rects.duplicate(), i)
			accept_event()
	elif event is InputEventMouseMotion and _drag >= 0:
		var p := (event as InputEventMouseMotion).position / size
		var r: Rect2 = rects[_drag]
		if _resizing:
			r.size = p - r.position
		else:
			r.position = p - _grab_offset
		var snapped := Config.snap_rect(r)
		if snapped != rects[_drag]:
			rects[_drag] = snapped
			_changed = true
			queue_redraw()
		accept_event()

func _draw() -> void:
	var font := get_theme_default_font()
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.07, 0.08, 0.1))
	# Grille d'aimantation, un trait tous les 4 pas (20 %).
	var grid := Color(1, 1, 1, 0.06)
	var steps := int(round(1.0 / Config.GRID_STEP))
	for k in range(4, steps, 4):
		var f := k * Config.GRID_STEP
		draw_line(Vector2(f * size.x, 0), Vector2(f * size.x, size.y), grid)
		draw_line(Vector2(0, f * size.y), Vector2(size.x, f * size.y), grid)
	for i in rects.size():
		var px := _to_px(rects[i])
		var c: Color = COLORS[i % COLORS.size()]
		draw_rect(px, Color(c, 0.28 if i != _drag else 0.45))
		draw_rect(px, c, false, 2.0)
		# Poignée de redimensionnement.
		draw_rect(Rect2(px.end - Vector2(HANDLE_PX, HANDLE_PX), Vector2(HANDLE_PX, HANDLE_PX)), Color(c, 0.9))
		var text := "%d" % (i + 1)
		if i < labels.size() and String(labels[i]) != "":
			text += "  " + String(labels[i])
		draw_string(font, px.position + Vector2(6, 18), text, HORIZONTAL_ALIGNMENT_LEFT, maxf(px.size.x - 12, 1.0), 13, Color(0.92, 0.94, 0.97))
		var pct := "%d×%d %%" % [int(round(rects[i].size.x * 100)), int(round(rects[i].size.y * 100))]
		draw_string(font, px.position + Vector2(6, 34), pct, HORIZONTAL_ALIGNMENT_LEFT, maxf(px.size.x - 12, 1.0), 11, Color(0.7, 0.74, 0.8))
	draw_rect(Rect2(Vector2.ZERO, size), Color(1, 1, 1, 0.25), false, 1.0)

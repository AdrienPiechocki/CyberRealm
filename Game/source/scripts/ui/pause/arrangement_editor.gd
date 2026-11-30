extends Control
## Disposition des écrans (menu pause > Display) : l'écran du jeu, fixe, et les
## écrans secondaires à placer autour en les glissant ; leurs bords s'aimantent à
## ceux des autres (SecondaryScreenConfig.snap_screen). La souris passe d'un écran
## à l'autre par les bords qui se touchent (secondary_pointer.gd). Le nouvel
## emplacement est émis au relâchement (screen_moved) ; le menu l'enregistre.

const Config := preload("res://scripts/secondary_screen_config.gd")

signal screen_moved(screen_name: String, position: Vector2)

var rects: Dictionary = {} # nom -> Rect2 (espace commun, px logiques) ; "" : écran du jeu
var game_label := "Game"

var _view := Rect2()      # zone de l'espace commun affichée
var _k := 1.0             # px du contrôle par px d'écran
var _drag := ""
var _grab := Vector2.ZERO # écart souris -> coin de l'écran saisi (espace commun)

func setup(p_rects: Dictionary, width: float = 560.0, height: float = 240.0) -> void:
	rects = p_rects.duplicate()
	# Vue : tous les écrans, plus une marge pour en glisser un à côté des autres.
	var bbox: Rect2 = rects[""]
	var biggest := 0.0
	for n in rects:
		bbox = bbox.merge(rects[n])
		biggest = maxf(biggest, maxf(rects[n].size.x, rects[n].size.y))
	_view = bbox.grow(biggest * 0.6)
	_k = minf(width / _view.size.x, height / _view.size.y)
	custom_minimum_size = (_view.size * _k).round()
	size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	mouse_filter = Control.MOUSE_FILTER_STOP
	queue_redraw()

func _to_px(r: Rect2) -> Rect2:
	return Rect2((r.position - _view.position) * _k, r.size * _k)

func _to_space(p: Vector2) -> Vector2:
	return p / _k + _view.position

func _others(name: String) -> Array:
	var out := []
	for n in rects:
		if n != name:
			out.append(rects[n])
	return out

## Écran secondaire sous `p` (px du contrôle), le dernier dessiné d'abord ; "" : aucun.
func screen_at_px(p: Vector2) -> String:
	var names := rects.keys()
	for i in range(names.size() - 1, -1, -1):
		var n: String = names[i]
		if n != "" and _to_px(rects[n]).has_point(p):
			return n
	return ""

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_drag = screen_at_px(event.position)
			if _drag != "":
				_grab = _to_space(event.position) - (rects[_drag] as Rect2).position
		elif _drag != "":
			var moved := _drag
			_drag = ""
			screen_moved.emit(moved, (rects[moved] as Rect2).position)
		accept_event()
	elif event is InputEventMouseMotion:
		if _drag == "":
			mouse_default_cursor_shape = Control.CURSOR_MOVE if screen_at_px(event.position) != "" else Control.CURSOR_ARROW
			return
		var r: Rect2 = rects[_drag]
		r.position = _to_space(event.position) - _grab
		r.position = Config.snap_screen(r, _others(_drag))
		rects[_drag] = r
		queue_redraw()
		accept_event()

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.06, 0.07, 0.1))
	var font := get_theme_default_font()
	for n in rects:
		var px := _to_px(rects[n])
		var game: bool = n == ""
		var fill := Color(0.22, 0.3, 0.45, 0.9) if game else Color(0.16, 0.19, 0.28, 0.9)
		if n == _drag:
			fill = Color(0.25, 0.45, 0.85, 0.7)
		draw_rect(px, fill)
		draw_rect(px, Color(0.55, 0.7, 1.0) if game else Color(0.4, 0.48, 0.65), false, 2.0)
		var label: String = game_label if game else n
		var sz := (rects[n] as Rect2).size
		draw_string(font, px.position + Vector2(6, 17), label, HORIZONTAL_ALIGNMENT_LEFT, maxf(px.size.x - 12, 1.0), 13,
			Color(0.92, 0.94, 1.0))
		draw_string(font, px.position + Vector2(6, 33), "%d×%d" % [int(sz.x), int(sz.y)], HORIZONTAL_ALIGNMENT_LEFT,
			maxf(px.size.x - 12, 1.0), 11, Color(0.7, 0.74, 0.8))
	draw_rect(Rect2(Vector2.ZERO, size), Color(1, 1, 1, 0.2), false, 1.0)

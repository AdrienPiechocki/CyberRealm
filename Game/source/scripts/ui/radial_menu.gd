extends GameMenu
class_name RadialMenu
## Menu radial contextuel (style anneau/segments).
## B toggle l'ouverture, stick gauche pour naviguer, A pour valider, ECHAP pour quitter.

signal radial_action(action: String)

const STICK_DEADZONE := 0.5
## Souris : ses déplacements (souris capturée) s'accumulent en un « stick virtuel » borné à MOUSE_RADIUS pixels ;
## au-delà de MOUSE_DEADZONE, l'entrée visée suit sa direction. Clic gauche : valide ; clic droit : ferme.
const MOUSE_RADIUS := 120.0
const MOUSE_DEADZONE := 25.0

var _items: Array[Dictionary] = []
var _selected_index: int = 0
var _is_open := false
var _open_scale := 0.0
var _center_offset := Vector2.ZERO
var _emoji_font: Font
var _mouse_vec := Vector2.ZERO      # stick virtuel de la souris (pixels, borné à MOUSE_RADIUS)
var _mouse_used := false            # la souris a visé depuis l'ouverture (affiche son repère)
var _mouse_pressed: int = 0         # bouton (gauche/droit) enfoncé menu ouvert, en attente de son relâchement
var _commit_frame := -1             # image du relâchement : validation/fermeture à l'image suivante
var _commit_cancel := false
# Positionné par wayland_room.gd avant show_menu() : un pin est-il épinglé en
# ce moment ? L'entrée « ZOOM PIN » n'apparaît que dans ce cas — sans pin, le
# radial proposerait une action morte. Posé ici plutôt que calculé dans le
## radial pour que ce script reste indépendant de pinned_windows.
var pin_active := false

# Un groupe collé est-il saisissable depuis la fenêtre visée ? Même principe que
# pin_active : le radial ne connait pas windows_3d, wayland_room lui passe donc
# l'état, pas la référence. Posé avant show_menu(), qui construit les entrées.
var group_grab_available := false

# La fenêtre visée est-elle EN CE MOMENT saisie avec son groupe ? Bascule le
# libellé de l'entrée : « GRAB GROUP » ne propose rien pendant la saisie, il faut
# que le joueur voie que l'action est de lâcher.
var group_grab_active := false
## Session multijoueur en cours : entrées CHAT (contexte « fps ») et SHARE (contexte « window ») (posé par
## wayland_room). EMOTES y est toujours
## (emotes jouées localement en solo).
var social_available := false
## Libellé de l'entrée « contrôle » d'une fenêtre partagée (lot J) : posé par wayland_room avant show_menu selon la
## fenêtre visée (« REQUEST CONTROL », « RELEASE CONTROL », « TAKE BACK CONTROL ») ; vide = pas d'entrée.
var control_label := ""
## Annotations (lot K) : « ANNOTATE » / « STOP ANNOTATING » ; clear_annotations : propriétaire avec des traits.
var annotate_label := ""
var clear_annotations := false


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Charger une police supportant les emoji (disponible via fontconfig)
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["Noto Color Emoji", "DejaVu Sans", "Noto Sans Symbols 2"])
	_emoji_font = sf
	# Recalcule la géométrie quand le thème CSS est rechargé
	UITheme.stylesheet_reloaded.connect(_on_stylesheet_reloaded)


func _on_stylesheet_reloaded() -> void:
	_calc_geometry()
	queue_redraw()


func _num(prop: String, default: float) -> float:
	return UITheme.get_number("radial", prop, default)


func _col(prop: String, default: Color) -> Color:
	return UITheme.get_color("radial", prop, default)


func _can_stick_input() -> bool:
	return false


func show_menu(context: String, target_wid: int = -1, binds: Array = []) -> void:
	_build_items(context, target_wid, binds)
	_selected_index = 0
	_mouse_vec = Vector2.ZERO
	_mouse_used = false
	_mouse_pressed = 0
	_commit_frame = -1
	_is_open = true
	_open_scale = 0.0
	_calc_geometry()
	visible = true
	queue_redraw()


func hide_menu() -> void:
	_is_open = false
	visible = false
	_items.clear()
	_selected_index = 0
	queue_redraw()


func _build_items(context: String, _target_wid: int = -1, binds: Array = []) -> void:
	_items.clear()
	match context:
		"fps":
			_items.append({label = "WINDOW MENU", emoji = "🪟", action = "window_menu"})
			_items.append({label = "MOUSE MODE", emoji = "🖱️", action = "layer_interact"})
			_items.append({label = "KEYBOARD MODE", emoji = "⌨️", action = "interact"})
			_items.append({label = "BINDS", emoji = "🎮", action = "binds"})
			_items.append({label = "WAYPOINTS", emoji = "📍", action = "waypoints"})
			if social_available:
				_items.append({label = "CHAT", emoji = "💬", action = "chat"})
			_items.append({label = "EMOTES", emoji = "🙂", action = "emotes"})
		"window":
			_items.append({label = "WINDOW MENU", emoji = "🪟", action = "window_menu"})
			_items.append({label = "MOUSE MODE", emoji = "🖱️", action = "layer_interact"})
			_items.append({label = "KEYBOARD MODE", emoji = "⌨️", action = "interact"})
			_items.append({label = "BINDS", emoji = "🎮", action = "binds"})
			_items.append({label = "GRAB", emoji = "✊", action = "grab"})
			_items.append({label = "FOCUS", emoji = "🔍", action = "focus"})
			_items.append({label = "HIDE", emoji = "🫣", action = "hide"})
			_items.append({label = "KILL", emoji = "💀", action = "kill"})
			_items.append({label = "PIN", emoji = "📌", action = "pin"})
			# Partage de fenêtre : seulement en session (aucun pair à qui partager en solo).
			if social_available:
				_items.append({label = "SHARE", emoji = "🔗", action = "share"})
			_items.append({label = "WAYPOINTS", emoji = "📍", action = "waypoints"})
		"focus":
			_items.append({label = "EXIT FOCUS", emoji = "↩️", action = "exit_focus"})
			_items.append({label = "VIRTUAL KEYBOARD", emoji = "⌨️", action = "keyboard"})
			_items.append({label = "KILL", emoji = "💀", action = "kill_focused"})
		"waypoints":
			# `binds` = numéros des slots enregistrés (wayland_room les fournit).
			_items.append({label = "ADD HERE", emoji = "➕", action = "waypoint_add"})
			for slot in binds:
				_items.append({label = "WAYPOINT %d" % int(slot), emoji = "📍", action = "waypoint:%d" % int(slot)})
		"emotes":
			# `binds` = [{id, emoji}] du catalogue (wayland_room le fournit, cf. scripts/network/lan/chat.gd).
			for e in binds:
				_items.append({label = String(e["id"]).to_upper(), emoji = String(e["emoji"]), action = "emote:" + String(e["id"])})
		"waypoint_slot":
			var slot := int(binds[0]) if binds.size() > 0 else 0
			_items.append({label = "GO TO %d" % slot, emoji = "📍", action = "waypoint_go:%d" % slot})
			_items.append({label = "REDEFINE %d" % slot, emoji = "🔄", action = "waypoint_set:%d" % slot})
			_items.append({label = "DELETE %d" % slot, emoji = "🗑️", action = "waypoint_del:%d" % slot})
		"binds":
			if binds.size() > 0:
				for bind in binds:
					var cmd: String = bind.get("command", "")
					var label := ""
					var emoji := "⌨️"
					var code: int = bind.get("code", 0)
					var is_mouse: bool = bind.get("type", "") == "mouse"
					if is_mouse:
						emoji = "🖱️"
						label = "Mouse %d" % code
					else:
						var mods: Dictionary = bind.get("mods", {})
						var mod_str := ""
						if mods.get("ctrl", false): mod_str += "Ctrl+"
						if mods.get("shift", false): mod_str += "Shift+"
						if mods.get("alt", false): mod_str += "Alt+"
						if mods.get("super", false): mod_str += "Super+"
						label = mod_str + OS.get_keycode_string(code)
					_items.append({label = label, emoji = emoji, action = "bind:" + cmd})
			else:
				hide_menu()
	# Hors du match : en GDScript on ne peut pas intercaler d'instruction entre
	# deux motifs, et les entrées conditionnelles doivent venir APRÈS les autres
	# du contexte.
	#
	# « ZOOM PIN » est proposée dans tous les contextes SAUF « binds » : « focus »
	# y a sa place (on est deja en plein ecran sur la fenetre, c'est le moment
	# utile pour zoomer dans un detail), mais « binds » est une liste de
	# raccourcis, pas un menu d'actions — y mettre la loupe la ferait apparaitre
	# parmi les bind clavier et la confirmer la declencherait depuis l'ecran des
	# raccourcis.
	#
	# « GRAB GROUP » n'existe que dans le contexte « window » : ailleurs le
	# radial ne vise aucune fenêtre, l'entrée serait morte.
	if context != "binds" and context != "waypoints" and context != "waypoint_slot" and context != "emotes":
		_append_group_grab(context)
		if control_label != "" and context in ["window", "focus"]:
			_items.append({label = control_label, emoji = "🕹️", action = "control"})
		if annotate_label != "" and context in ["window", "focus"]:
			_items.append({label = annotate_label, emoji = "✏️", action = "annotate"})
		if clear_annotations and context in ["window", "focus"]:
			_items.append({label = "CLEAR ANNOTATIONS", emoji = "🧽", action = "clear_annotations"})
		_append_pin_zoom()


## Ajoute l'entrée « GRAB GROUP » — saisir toute la chaîne de fenêtres collées
## plutôt que la seule fenêtre visée. Deux conditions, toutes deux nécessaires :
## le contexte « window », et le signal de wayland_room — sans voisine collée le
## « groupe » se réduit au grab ordinaire proposé dans le même anneau.
## Appendue AVANT « ZOOM PIN », qui reste le dernier (cf. _append_pin_zoom).
func _append_group_grab(context: String) -> void:
	if context != "window" or not group_grab_available:
		return
	# Même action dans les deux sens : c'est windows_3d qui bascule, le radial ne
	# fait qu'afficher l'état réel. Le libellé, lui, doit dire ce qui va se passer.
	var label := "DROP GROUP" if group_grab_active else "GRAB GROUP"
	_items.append({label = label, emoji = "👥", action = "grab_group"})

## Ajoute l'entrée « ZOOM PIN » — uniquement si un pin est épinglé, sinon le
## radial proposerait une action morte. Appendue en DERNIER : le nombre
## d'entrées détermine les angles de l'anneau, on ne veut pas décaler les
## entrées existantes pour quelqu'un qui n'a pas de pin. Présente dans les
## contextes « window » ET « fps » : la condition est « un pin est actif », pas
## « on regarde la fenêtre épinglée » — sans cela, regarder ailleurs ferait
## disparaître le seul moyen de revenir dans la loupe.
func _append_pin_zoom() -> void:
	if not pin_active:
		return
	_items.append({label = "ZOOM PIN", emoji = "🔎", action = "pin_zoom"})

func _calc_geometry() -> void:

	var n := _items.size()
	if n == 0:
		return
	# Le control est full-rect, donc le centre local = centre de l'écran
	_center_offset = size / 2.0


func _process(delta: float) -> void:
	if not _is_open:
		return

	# Animation d'ouverture (toujours, avant les early returns)
	if _open_scale < 1.0:
		_open_scale = minf(_open_scale + delta * 12.0, 1.0)
		queue_redraw()

	# Clic souris relâché à l'image précédente : on ne valide/ferme qu'APRÈS l'image du relâchement. Le jeu lit les
	# clics en interrogeant Input (just_pressed/just_released) : tant que le menu est visible, wayland_room ignore la
	# souris ; fermer sur l'image du clic laisserait ce clic partir aussi vers la fenêtre ou l'objet visé.
	if _commit_frame >= 0 and Engine.get_process_frames() > _commit_frame:
		_commit_frame = -1
		if _commit_cancel:
			hide_menu()
		else:
			_confirm()
		return

	# ECHAP : fermer sans valider (PAS B — B est géré par wayland_room pour le toggle)
	if Input.is_action_just_pressed("ui_cancel", true) and not Input.is_joy_button_pressed(0, JOY_BUTTON_B):
		hide_menu()
		return

	# A pour confirmer la sélection
	if Input.is_action_just_pressed("ui_accept", true):
		_confirm()
		return

	# Stick gauche : sélection par angle, garde la dernière sélection au centre
	var stick := Vector2(
		Input.get_joy_axis(0, JOY_AXIS_LEFT_X),
		Input.get_joy_axis(0, JOY_AXIS_LEFT_Y)
	)
	if stick.length() < STICK_DEADZONE:
		return

	_select_toward(stick)


## Valide l'entrée sélectionnée (ou ferme si aucune).
func _confirm() -> void:
	if _selected_index >= 0 and _selected_index < _items.size():
		var action_name: String = _items[_selected_index].action
		hide_menu()
		radial_action.emit(action_name)
	else:
		hide_menu()


## Sélectionne l'entrée dans la direction `dir` (repère écran : x à droite, y vers le bas).
func _select_toward(dir: Vector2) -> void:
	# atan2(y, x) : 0 = droite, PI/2 = bas, PI = gauche, 3PI/2 = haut
	# Correspond à la convention de dessin (cos, sin) dans les coords écran.
	var angle := atan2(dir.y, dir.x)
	if angle < 0:
		angle += TAU

	var n := _items.size()
	if n == 0:
		return
	var item_angle := TAU / float(n)
	# start_angle = premier bord de l'item 0 (haut, sens horaire)
	var start_angle := -PI / 2.0 - item_angle * (n / 2.0)
	var rel_angle := fmod(angle - start_angle + TAU, TAU)
	var index := int(rel_angle / item_angle) % n
	if index != _selected_index:
		_selected_index = index
		queue_redraw()


func _input(event: InputEvent) -> void:
	if not _is_open:
		return
	# Laisser B et A passer pour le toggle et la validation
	if event is InputEventJoypadButton:
		if event.button_index == JOY_BUTTON_B or event.button_index == JOY_BUTTON_A:
			return
	# Laisser ECHAP passer
	if event is InputEventKey and event.keycode == KEY_ESCAPE:
		return
	# Consommer le reste
	if event is InputEventJoypadButton or event is InputEventJoypadMotion:
		get_viewport().set_input_as_handled()
	if event is InputEventMouseMotion:
		_mouse_vec = (_mouse_vec + (event as InputEventMouseMotion).relative).limit_length(MOUSE_RADIUS)
		_mouse_used = true
		if _mouse_vec.length() >= MOUSE_DEADZONE:
			_select_toward(_mouse_vec)
		queue_redraw()
		get_viewport().set_input_as_handled()
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				_mouse_pressed = mb.button_index
			elif _mouse_pressed == mb.button_index and _commit_frame < 0:
				_mouse_pressed = 0
				_commit_cancel = mb.button_index == MOUSE_BUTTON_RIGHT
				_commit_frame = Engine.get_process_frames()
		get_viewport().set_input_as_handled()


func _draw() -> void:
	if not _is_open or _items.is_empty():
		return

	var n := _items.size()
	var item_angle := TAU / float(n)
	var ease := _ease_out_cubic(_open_scale)
	if ease < 0.05:
		return
	var s := maxf(ease, 0.01)
	var inner := (_num("ring-radius", 180.0) - _num("ring-width", 50.0) - _num("selector-width", 5.0) - _num("decorator-width", 4.0)) * s
	var outer := (_num("ring-radius", 180.0) - _num("selector-width", 5.0) - _num("decorator-width", 4.0)) * s
	var half_n := n / 2.0
	var start_angle := -PI / 2.0 - item_angle * half_n

	# 1. Decorator ring
	for i in range(n):
		var sa := start_angle + i * item_angle
		var ea := start_angle + (i + 1) * item_angle
		var dec_inner := inner - _num("decorator-width", 4.0) * s
		var dec_outer := inner
		var coords: PackedVector2Array
		if _has_gaps():
			coords = _calc_faux_ring_segment(dec_inner, dec_outer, _num("gap-size", 4.0) * 0.5, sa, ea, _center_offset)
		else:
			coords = _calc_ring_segment(dec_inner, dec_outer, sa, ea, _center_offset)
		if coords.size() >= 3:
			_draw_poly(coords, _col("decorator-color", Color(0.0, 0.45, 0.73, 1.0)))

	# 2. Item ring segments
	for i in range(n):
		var sa := start_angle + i * item_angle
		var ea := start_angle + (i + 1) * item_angle
		var bg := _col("ring-selected-color", Color(0.22, 0.58, 0.89, 0.9)) if i == _selected_index else _col("ring-color", Color(0.125, 0.125, 0.125, 0.9))
		var stroke := _col("selector-color", Color(0.53, 0.78, 1.0, 1.0)) if i == _selected_index else _col("ring-stroke-color", Color(0.16, 0.32, 0.48, 1.0))
		var coords: PackedVector2Array
		if _has_gaps():
			coords = _calc_faux_ring_segment(inner, outer, _num("gap-size", 4.0), sa, ea, _center_offset)
		else:
			coords = _calc_ring_segment(inner, outer, sa, ea, _center_offset)
		if coords.size() >= 3:
			_draw_poly(coords, bg)
			_draw_polyline(coords, stroke, 1.0)

	# 2.5. Emojis on ring segments
	var emoji_size := int(_num("emoji-size", 20.0))
	for i in range(n):
		var emoji_text: String = _items[i].get("emoji", "")
		if emoji_text.is_empty():
			continue
		var mid_angle := start_angle + (i + 0.5) * item_angle
		var mid_radius := (inner + outer) * 0.5
		var emoji_pos := Vector2(cos(mid_angle), sin(mid_angle)) * mid_radius * s + _center_offset
		var es := _emoji_font.get_string_size(emoji_text, HORIZONTAL_ALIGNMENT_CENTER, -1, emoji_size)
		draw_string(_emoji_font, emoji_pos - Vector2(es.x / 2.0, -es.y / 2.5), emoji_text, HORIZONTAL_ALIGNMENT_LEFT, -1, emoji_size, Color.WHITE)

	# 3. Selector ring segment
	if _selected_index >= 0 and _selected_index < n:
		var sa := start_angle + _selected_index * item_angle
		var ea := start_angle + (_selected_index + 1) * item_angle
		var sel_inner := outer
		var sel_outer := outer + _num("selector-width", 5.0) * s
		var coords := _calc_ring_segment(sel_inner, sel_outer, sa, ea, _center_offset)
		if coords.size() >= 3:
			_draw_poly(coords, _col("selector-color", Color(0.53, 0.78, 1.0, 1.0)))

	# 4. Center circle
	var center_r := _num("center-radius", 100.0) * s
	draw_circle(_center_offset, center_r, _col("center-color", Color(0.098, 0.098, 0.098, 0.83)))
	draw_arc(_center_offset, center_r, 0, TAU, int(center_r), _col("center-stroke-color", Color(0.19, 0.56, 0.78, 1.0)), 2.0, true)
	# Repère de la souris : point sur le bord du cercle central, dans la direction visée.
	if _mouse_used and _mouse_vec.length() >= MOUSE_DEADZONE:
		draw_circle(_center_offset + _mouse_vec.normalized() * (center_r - 8.0 * s), 5.0 * s,
				_col("selector-color", Color(0.53, 0.78, 1.0, 1.0)))

	# 5. Titre de l'item sélectionné dans le centre
	if _selected_index >= 0 and _selected_index < _items.size():
		var label: String = _items[_selected_index].label
		var font := ThemeDB.fallback_font
		var font_size := int(_num("title-font-size", 14.0))
		var text_size := font.get_string_size(label, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size)
		var max_text_w := center_r * 1.6
		if text_size.x < max_text_w:
			var pos := _center_offset - Vector2(text_size.x / 2.0, -font.get_descent())
			draw_string(font, pos, label, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size, _col("title-color", Color(0.55, 0.55, 0.55, 1.0)))
		else:
			var words := label.split(" ")
			var line := ""
			var lines: PackedStringArray = []
			for w in words:
				var test := line + (" " if line != "" else "") + w
				if font.get_string_size(test, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x < max_text_w:
					line = test
				else:
					if line != "":
						lines.append(line)
					line = w
			if line != "":
				lines.append(line)
			if lines.is_empty():
				lines.append("...")
			var total_h := lines.size() * (font_size + 2)
			var y_start := _center_offset.y - total_h / 2.0 + font_size
			for li in lines.size():
				var ls := font.get_string_size(lines[li], HORIZONTAL_ALIGNMENT_CENTER, -1, font_size)
				var pos := Vector2(_center_offset.x - ls.x / 2.0, y_start + li * (font_size + 2))
				draw_string(font, pos, lines[li], HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, _col("title-color", Color(0.55, 0.55, 0.55, 1.0)))


# ── Drawing helpers ────────────────────────────────────────────────

func _has_gaps() -> bool:
	return _num("gap-size", 4.0) > 0 and _items.size() > 2


func _draw_poly(coords: PackedVector2Array, color: Color) -> void:
	if coords.size() < 3:
		return
	draw_colored_polygon(coords, color)


func _draw_polyline(coords: PackedVector2Array, color: Color, w: float) -> void:
	if coords.size() < 2:
		return
	draw_polyline(coords, color, w, true)
	draw_line(coords[-1], coords[0], color, w, true)


func _calc_ring_segment(inner: float, outer: float, start: float, end: float, offset: Vector2) -> PackedVector2Array:
	if abs(outer - inner) < 0.5 or outer < 1.0:
		return PackedVector2Array()
	var coords := PackedVector2Array()
	var n_outer = max(2, int(outer * abs(end - start) / TAU))
	var n_inner = max(2, int(inner * abs(end - start) / TAU))
	var step := (end - start) / float(n_outer)
	for i in range(n_outer + 1):
		var a := start + i * step
		coords.append(Vector2(cos(a), sin(a)) * outer + offset)
	step = (end - start) / float(n_inner)
	for i in range(n_inner + 1):
		var a := end - i * step
		coords.append(Vector2(cos(a), sin(a)) * inner + offset)
	return coords


func _calc_faux_ring_segment(inner: float, outer: float, sep: float, start: float, end: float, offset: Vector2) -> PackedVector2Array:
	if abs(outer - inner) < 0.5 or outer < 1.0:
		return PackedVector2Array()
	var sep_inner := asin(clampf(sep / maxf(inner, 0.1), -1.0, 1.0))
	var sep_outer := asin(clampf(sep / maxf(outer, 0.1), -1.0, 1.0))
	var limit := 0.18 * (end - start)
	sep_inner = minf(sep_inner, limit)
	sep_outer = minf(sep_outer, limit)
	var inner_start := start + sep_inner
	var inner_end := end - sep_inner
	var outer_start := start + sep_outer
	var outer_end := end - sep_outer
	var coords := PackedVector2Array()
	var n_outer = max(2, int(outer * (outer_end - outer_start) / TAU))
	var step := (outer_end - outer_start) / float(n_outer)
	for i in range(n_outer + 1):
		var a := outer_start + i * step
		coords.append(Vector2(cos(a), sin(a)) * outer + offset)
	var n_inner = max(2, int(inner * (inner_end - inner_start) / TAU))
	step = (inner_end - inner_start) / float(n_inner)
	for i in range(n_inner + 1):
		var a := inner_end - i * step
		coords.append(Vector2(cos(a), sin(a)) * inner + offset)
	return coords


func _ease_out_cubic(t: float) -> float:
	return 1.0 - pow(1.0 - t, 3.0)

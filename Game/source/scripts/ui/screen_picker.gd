extends GameMenu
## Sélecteur du bind send_to_screen (« mettre cette fenêtre sur un écran
## secondaire ») : la disposition de chaque écran secondaire en miniature, côte
## à côte ; un clic dans une case y envoie la fenêtre visée / focalisée (écran et
## place en un clic). Un écran sans case (fond d'écran seul) se clique en entier :
## la fenêtre y sera seule. Clavier / manette : flèches ou d-pad / stick pour
## changer de case, Entrée / Espace / A pour valider.
## Le réglage résultant (secondary_screen_config.gd assign_window) est
## enregistré par wayland_room comme s'il avait été fait dans le menu pause.

signal slot_chosen(screen: String, slot: int)
signal picker_closed

const Config := preload("res://scripts/secondary_screen_config.gd")
const LayoutEditor := preload("res://scripts/ui/pause/layout_editor.gd")
const PREVIEW_HEIGHT := 200.0

var _window: Dictionary = {} # {id, app_id, title}
var _screens: Array = [] # secondary_screens.gd get_picker_screens()
var _targets: Array = [] # [index d'écran, case], dans l'ordre de navigation
var _cursor := 0 # index dans _targets
var _previews: Array = [] # LayoutPreview par écran
var _hint_label: Label
var _row: HBoxContainer
var _prev_mouse_mode := Input.MOUSE_MODE_CAPTURED

## Miniature cliquable de la disposition d'un écran : cases numérotées avec la
## fenêtre qu'elles affichent, la case visée en surbrillance.
class LayoutPreview extends Control:
	signal cell_hovered(slot: int)
	signal cell_pressed(slot: int)

	var setting: Dictionary = {}
	var screen_size := Vector2(16, 9)
	var orientation := 0
	var labels: Array = []
	var highlight := -1

	func _area() -> Rect2:
		var k := minf(size.x / screen_size.x, size.y / screen_size.y)
		var area := screen_size * k
		return Rect2((size - area) / 2.0, area)

	func _cells() -> Array:
		var area := _area()
		var k := area.size.x / screen_size.x
		var out := []
		for r: Rect2 in Config.setting_cells(setting, screen_size):
			out.append(Rect2(area.position + r.position * k, r.size * k).grow(-1.0))
		return out

	# Case sous `pos` : la dernière dessinée (dessus) d'abord.
	func cell_at(pos: Vector2) -> int:
		var cells := _cells()
		for i in range(cells.size() - 1, -1, -1):
			if cells[i].has_point(pos):
				return i
		return -1

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var i := cell_at(event.position)
			mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if i >= 0 else Control.CURSOR_ARROW
			if i >= 0 and i != highlight:
				cell_hovered.emit(i)
		elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			var i := cell_at(event.position)
			if i >= 0:
				cell_pressed.emit(i)
			accept_event()

	func _draw() -> void:
		if setting.is_empty():
			return
		var area := _area()
		draw_rect(area, Color(0.06, 0.07, 0.1))
		draw_rect(area, Color(0.3, 0.4, 0.6, 0.6), false, 1.0)
		var font := get_theme_default_font()
		var cells := _cells()
		for i in cells.size():
			var cell: Rect2 = cells[i]
			var on := i == highlight
			draw_rect(cell, Color(0.25, 0.45, 0.85, 0.7) if on else Color(0.16, 0.19, 0.28, 0.95))
			draw_rect(cell, Color(0.55, 0.75, 1.0) if on else Color(0.35, 0.42, 0.6), false, 3.0 if on else 1.0)
			var text := str(i + 1)
			if i < labels.size() and labels[i] != "":
				text += "  " + labels[i]
			draw_string(font, cell.position + Vector2(6, 17), text, HORIZONTAL_ALIGNMENT_LEFT,
				maxf(cell.size.x - 12.0, 0.0), 13, Color(0.92, 0.94, 1.0))
		LayoutEditor.draw_native_bottom(self, area, orientation)

func _ready() -> void:
	process_mode = PROCESS_MODE_ALWAYS
	visible = false
	set_anchors_preset(Control.PRESET_CENTER)
	_build_ui()
	UITheme.stylesheet_reloaded.connect(_on_stylesheet_reloaded)

func _apply_styling() -> void:
	theme = UITheme.theme
	set_meta("ui_class", "menu-panel screen-menu")
	UITheme.apply_class(self, "menu-panel screen-menu")

func _on_stylesheet_reloaded() -> void:
	theme = UITheme.theme
	UITheme.apply_css(self)

func _build_ui() -> void:
	_apply_styling()
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 10)
	add_child(vbox)

	var title := Label.new()
	title.text = "SEND TO A SECONDARY SCREEN"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.set_meta("ui_class", "title")
	UITheme.apply_class(title, "title")
	vbox.add_child(title)

	_hint_label = Label.new()
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint_label.set_meta("ui_class", "hint")
	UITheme.apply_class(_hint_label, "hint")
	vbox.add_child(_hint_label)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(scroll)
	_row = HBoxContainer.new()
	_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_row.add_theme_constant_override("separation", 18)
	scroll.add_child(_row)

	var cancel := Button.new()
	cancel.text = "CANCEL (ESCAPE)"
	cancel.custom_minimum_size.y = 38
	cancel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cancel.set_meta("ui_class", "action-button")
	UITheme.apply_class(cancel, "action-button")
	cancel.pressed.connect(close_picker)
	vbox.add_child(cancel)

## Ouvre le sélecteur pour `window` ({id, app_id, title}) ; `screens` :
## secondary_screens.gd get_picker_screens() (non vide).
func open_picker(window: Dictionary, screens: Array) -> void:
	_window = window
	_screens = screens
	_prev_mouse_mode = Input.mouse_mode
	visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_build_screens()

func close_picker() -> void:
	if not visible:
		return
	visible = false
	Input.mouse_mode = _prev_mouse_mode
	picker_closed.emit()

func _window_label() -> String:
	var title := String(_window.get("title", ""))
	return title if title != "" else String(_window.get("app_id", "?"))

static func _short(w: Dictionary) -> String:
	var title := String(w.get("title", ""))
	if title == "":
		title = String(w.get("app_id", ""))
	return title.substr(0, 37) + "…" if title.length() > 38 else title

func _build_screens() -> void:
	for c in _row.get_children():
		_row.remove_child(c)
		c.queue_free()
	_previews.clear()
	_targets.clear()
	_hint_label.text = "Click where « %s » should go." % _window_label()
	for s in _screens.size():
		var scr: Dictionary = _screens[s]
		var slots: Array = scr["slots"]
		var setting: Dictionary = scr["setting"]
		var labels := []
		for w in slots:
			if w.is_empty():
				labels.append("(empty)")
			elif int(w.get("id", -1)) == int(_window.get("id", -2)):
				labels.append("this window")
			else:
				labels.append(_short(w))
		if slots.is_empty():
			# Fond d'écran seul : tout l'écran est une case, la fenêtre y sera seule.
			setting = {"layout": "custom", "windows": [{}], "rects": [Rect2(0, 0, 1, 1)], "gap": setting["gap"]}
			labels = ["show it alone (wallpaper only now)"]
		var box := VBoxContainer.new()
		box.add_theme_constant_override("separation", 4)
		var name_label := Label.new()
		name_label.text = String(scr["name"])
		name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(name_label)
		var pv := LayoutPreview.new()
		var sz := Vector2(maxi(scr["size"].x, 1), maxi(scr["size"].y, 1))
		pv.setting = setting
		pv.screen_size = sz
		pv.orientation = int(scr["setting"].get("orientation", 0))
		pv.labels = labels
		pv.custom_minimum_size = Vector2(PREVIEW_HEIGHT * sz.x / sz.y, PREVIEW_HEIGHT)
		pv.mouse_filter = Control.MOUSE_FILTER_STOP
		pv.cell_hovered.connect(func(i: int): _set_cursor(_targets.find([s, i])))
		pv.cell_pressed.connect(func(i: int): _choose_target([s, i]))
		box.add_child(pv)
		_row.add_child(box)
		_previews.append(pv)
		for i in maxi(slots.size(), 1):
			_targets.append([s, i])
	_set_cursor(0)

func _set_cursor(i: int) -> void:
	if i < 0 or _targets.is_empty():
		return
	_cursor = posmod(i, _targets.size())
	var t: Array = _targets[_cursor]
	for s in _previews.size():
		var pv: LayoutPreview = _previews[s]
		pv.highlight = t[1] if s == t[0] else -1
		pv.queue_redraw()

func _choose_target(t: Array) -> void:
	slot_chosen.emit(String(_screens[t[0]]["name"]), int(t[1]))
	close_picker()

# Manette (d-pad / stick, via GameMenu) : de case en case, tous écrans confondus.
func _move_focus(action: String) -> void:
	_set_cursor(_cursor + (1 if action in ["ui_right", "ui_down"] else -1))

func _input(event: InputEvent) -> void:
	super(event) # GameMenu : consomme les JoypadMotion
	if not visible:
		return
	if event is InputEventKey and event.pressed:
		match event.keycode:
			KEY_ESCAPE:
				if not event.echo:
					close_picker()
			KEY_LEFT, KEY_UP:
				_set_cursor(_cursor - 1)
			KEY_RIGHT, KEY_DOWN:
				_set_cursor(_cursor + 1)
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
				if not event.echo and not _targets.is_empty():
					_choose_target(_targets[_cursor])
			_:
				return
		get_viewport().set_input_as_handled()
	elif event is InputEventJoypadButton and event.pressed:
		match event.button_index:
			JOY_BUTTON_A:
				if not _targets.is_empty():
					_choose_target(_targets[_cursor])
			JOY_BUTTON_B, JOY_BUTTON_START:
				close_picker()
			_:
				return
		get_viewport().set_input_as_handled()

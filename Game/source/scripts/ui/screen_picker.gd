extends GameMenu
## Sélecteur du bind send_to_screen (« mettre cette fenêtre sur un écran
## secondaire ») : choix de l'écran, puis de la case de sa disposition où
## afficher la fenêtre visée / focalisée. Une seule étape s'il n'y a qu'un écran.
## Le réglage résultant (secondary_screen_config.gd assign_window) est
## enregistré par wayland_room comme s'il avait été fait dans le menu pause.

signal slot_chosen(screen: String, slot: int)
signal picker_closed

const Config := preload("res://scripts/secondary_screen_config.gd")

var _window: Dictionary = {} # {id, app_id, title}
var _screens: Array = [] # secondary_screens.gd get_picker_screens()
var _title_label: Label
var _hint_label: Label
var _options: VBoxContainer
var _preview: LayoutPreview
var _back_btn: Button
var _prev_mouse_mode := Input.MOUSE_MODE_CAPTURED

## Miniature de la disposition d'un écran : cases numérotées, la case survolée /
## focalisée en surbrillance.
class LayoutPreview extends Control:
	var setting: Dictionary = {}
	var screen_size := Vector2(16, 9)
	var labels: Array = []
	var highlight := -1

	func _draw() -> void:
		if setting.is_empty():
			return
		var k := minf(size.x / screen_size.x, size.y / screen_size.y)
		var area := screen_size * k
		var origin := (size - area) / 2.0
		draw_rect(Rect2(origin, area), Color(0.06, 0.07, 0.1))
		draw_rect(Rect2(origin, area), Color(0.3, 0.4, 0.6, 0.6), false, 1.0)
		var font := get_theme_default_font()
		var cells := Config.setting_cells(setting, screen_size)
		for i in cells.size():
			var r: Rect2 = cells[i]
			var cell := Rect2(origin + r.position * k, r.size * k).grow(-1.0)
			var on := i == highlight
			draw_rect(cell, Color(0.25, 0.45, 0.85, 0.55) if on else Color(0.16, 0.19, 0.28, 0.9))
			draw_rect(cell, Color(0.55, 0.75, 1.0) if on else Color(0.35, 0.42, 0.6), false, 2.0 if on else 1.0)
			var text := str(i + 1)
			if i < labels.size() and labels[i] != "":
				text += "  " + labels[i]
			var fs := 13
			draw_string(font, cell.position + Vector2(6, fs + 4), text, HORIZONTAL_ALIGNMENT_LEFT,
				maxf(cell.size.x - 12.0, 0.0), fs, Color(0.92, 0.94, 1.0))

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

	_title_label = Label.new()
	_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title_label.set_meta("ui_class", "title")
	UITheme.apply_class(_title_label, "title")
	vbox.add_child(_title_label)

	_hint_label = Label.new()
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint_label.set_meta("ui_class", "hint")
	UITheme.apply_class(_hint_label, "hint")
	vbox.add_child(_hint_label)

	_preview = LayoutPreview.new()
	_preview.custom_minimum_size = Vector2(0, 170)
	_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(_preview)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(scroll)
	_options = VBoxContainer.new()
	_options.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_options.add_theme_constant_override("separation", 6)
	scroll.add_child(_options)

	var bottom := HBoxContainer.new()
	bottom.add_theme_constant_override("separation", 8)
	vbox.add_child(bottom)
	_back_btn = _make_button("BACK")
	_back_btn.pressed.connect(_show_screens)
	bottom.add_child(_back_btn)
	var cancel := _make_button("CANCEL (ESCAPE)")
	cancel.pressed.connect(close_picker)
	bottom.add_child(cancel)

func _make_button(text: String) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.custom_minimum_size.y = 38
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.clip_text = true
	btn.set_meta("ui_class", "action-button")
	UITheme.apply_class(btn, "action-button")
	return btn

## Ouvre le sélecteur pour `window` ({id, app_id, title}) ; `screens` :
## secondary_screens.gd get_picker_screens() (non vide).
func open_picker(window: Dictionary, screens: Array) -> void:
	_window = window
	_screens = screens
	_prev_mouse_mode = Input.mouse_mode
	visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if _screens.size() == 1:
		_show_slots(0)
	else:
		_show_screens()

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

static func _slots_label(count: int) -> String:
	if count == 0:
		return "wallpaper only"
	return "1 window" if count == 1 else "%d windows" % count

func _clear_options() -> void:
	for c in _options.get_children():
		_options.remove_child(c)
		c.queue_free()

# Étape 1 : un bouton par écran ; la miniature suit l'écran survolé.
func _show_screens() -> void:
	_clear_options()
	_title_label.text = "SEND TO A SECONDARY SCREEN"
	_hint_label.text = "Which screen should show « %s » ?" % _window_label()
	_back_btn.visible = false
	for i in _screens.size():
		var scr: Dictionary = _screens[i]
		var btn := _make_button("%s   (%s)" % [scr["name"], _slots_label(scr["slots"].size())])
		btn.pressed.connect(_show_slots.bind(i))
		btn.focus_entered.connect(_preview_screen.bind(i, -1))
		btn.mouse_entered.connect(_preview_screen.bind(i, -1))
		_options.add_child(btn)
	_preview_screen(0, -1)
	_focus_first.call_deferred()

# Étape 2 : une case par bouton (avec la fenêtre qu'elle affiche).
func _show_slots(index: int) -> void:
	_clear_options()
	var scr: Dictionary = _screens[index]
	var screen: String = scr["name"]
	_title_label.text = "SEND TO %s" % screen
	_back_btn.visible = _screens.size() > 1
	var slots: Array = scr["slots"]
	if slots.is_empty():
		# Fond d'écran seul : la fenêtre y sera seule, plein écran.
		_hint_label.text = "%s shows only the wallpaper: « %s » will be shown alone on it." % [screen, _window_label()]
		var btn := _make_button("SHOW IT ALONE ON %s" % screen)
		btn.pressed.connect(func(): _choose(screen, 0))
		_options.add_child(btn)
		var single := {"layout": "custom", "windows": [{}], "rects": [Rect2(0, 0, 1, 1)], "gap": scr["setting"]["gap"]}
		_set_preview(single, scr["size"], [_short(_window)], 0)
	else:
		_hint_label.text = "Which place on %s should « %s » take ?" % [screen, _window_label()]
		for i in slots.size():
			var w: Dictionary = slots[i]
			var cur := "(empty)"
			if not w.is_empty():
				cur = "this window" if int(w.get("id", -1)) == int(_window.get("id", -2)) else _short(w)
			var btn := _make_button("%d.  %s" % [i + 1, cur])
			btn.pressed.connect(_choose.bind(screen, i))
			btn.focus_entered.connect(_preview_screen.bind(index, i))
			btn.mouse_entered.connect(_preview_screen.bind(index, i))
			_options.add_child(btn)
		_preview_screen(index, 0)
	_focus_first.call_deferred()

func _preview_screen(index: int, highlight: int) -> void:
	if index >= _screens.size():
		return
	var scr: Dictionary = _screens[index]
	var labels := []
	for w in scr["slots"]:
		labels.append(_short(w) if not w.is_empty() else "")
	_set_preview(scr["setting"], scr["size"], labels, highlight)

func _set_preview(setting: Dictionary, screen_size: Vector2i, labels: Array, highlight: int) -> void:
	_preview.setting = setting
	_preview.screen_size = Vector2(maxi(screen_size.x, 1), maxi(screen_size.y, 1))
	_preview.labels = labels
	_preview.highlight = highlight
	_preview.queue_redraw()

func _choose(screen: String, slot: int) -> void:
	slot_chosen.emit(screen, slot)
	close_picker()

func _focus_first() -> void:
	for c in _options.get_children():
		if c is BaseButton and not c.is_queued_for_deletion():
			c.grab_focus()
			return

func _input(event: InputEvent) -> void:
	super(event) # GameMenu : consomme les JoypadMotion
	if not visible:
		return
	var back := false
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		back = true
	# Manette : B revient à la liste des écrans (ou ferme), Start ferme.
	if event is InputEventJoypadButton and event.pressed:
		if event.button_index == JOY_BUTTON_START:
			close_picker()
			get_viewport().set_input_as_handled()
			return
		back = event.button_index == JOY_BUTTON_B
	if back:
		if _back_btn.visible:
			_show_screens()
		else:
			close_picker()
		get_viewport().set_input_as_handled()

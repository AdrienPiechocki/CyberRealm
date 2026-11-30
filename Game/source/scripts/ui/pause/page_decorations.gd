extends Node
## Page Graphics → Window Decorations : taille du décor, titre, boutons et
## effets des fenêtres, sans écrire de fichier dans user://.
##
## Les valeurs vont dans settings.json (clé "window_decorations") et passent
## par WindowDecorations.set_overrides : elles s'appliquent par-dessus
## res://ui/decorations/decorations.json et user://decorations.json, et le
## décor se recharge à chaud. Seules les clés touchées sont enregistrées :
## Reset les efface et rend la main aux fichiers.
##
## Module de PauseMenu (nœud enfant « PageDecorations »).

const PauseMenu := preload("res://scripts/ui/pause_menu.gd")
const Decorations := preload("res://scripts/ui/window_decorations.gd")
var menu: PauseMenu = null

const SETTINGS_KEY := "window_decorations"

## Curseurs : clé de métrique, libellé, min, max, pas, format de la valeur.
const SLIDERS := [
	{"key": "scale", "label": "Decoration size", "min": 0.5, "max": 3.0, "step": 0.05, "fmt": "%d%%", "mult": 100.0},
	{"key": "label_size", "label": "Title text size", "min": 4.0, "max": 24.0, "step": 1.0, "fmt": "%d px"},
	{"key": "button_size", "label": "Button size", "min": 6.0, "max": 24.0, "step": 1.0, "fmt": "%d px"},
	{"key": "button_gap", "label": "Space between buttons", "min": 0.0, "max": 16.0, "step": 1.0, "fmt": "%d px"},
	{"key": "button_margin", "label": "Button margin", "min": 0.0, "max": 32.0, "step": 1.0, "fmt": "%d px"},
]

## Effets : shaders d'exemple livrés (res://ui/decorations/examples/).
const EFFECTS := [
	{"kind": "open", "label": "Opening animation", "duration": "transition_open_duration"},
	{"kind": "close", "label": "Closing animation", "duration": "transition_close_duration"},
	{"kind": "border", "label": "Glowing border", "duration": ""},
]

func get_saved() -> Dictionary:
	var v: Variant = menu._settings.get(SETTINGS_KEY, {})
	return v if v is Dictionary else {}

## Appelé au démarrage par la façade : applique les réglages enregistrés.
func apply_saved() -> void:
	Decorations.set_overrides(get_saved())

func _set_value(key: String, value: Variant) -> void:
	var d := get_saved().duplicate()
	d[key] = value
	menu._settings[SETTINGS_KEY] = d
	menu._save_settings()
	Decorations.set_overrides(d)

func _reset() -> void:
	menu._settings.erase(SETTINGS_KEY)
	menu._save_settings()
	Decorations.set_overrides({})

func _show_decorations() -> void:
	menu._clear()
	menu._waiting_action = ""
	menu._current_view = "decorations"

	menu.container.add_child(menu._make_title("WINDOW DECORATIONS"))

	var hint := Label.new()
	hint.text = "Frame, title bar and buttons of the 3D windows. Changes apply immediately."
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", Color(0.6, 0.65, 0.75))
	menu.container.add_child(hint)

	# Valeurs EFFECTIVES (fichiers + réglages) : le curseur part de ce qui est
	# affiché, même si la valeur vient d'un decorations.json.
	var m: Dictionary = Decorations.metrics()

	menu.container.add_child(menu._make_section("Size"))
	for spec: Dictionary in SLIDERS:
		_add_slider(spec, float(m.get(spec["key"], spec["min"])))

	menu.container.add_child(menu._make_section("Title bar"))
	var color_row := HBoxContainer.new()
	color_row.add_theme_constant_override("separation", 8)
	menu.container.add_child(color_row)
	color_row.add_child(menu.page_general._make_row_label("Title color"))
	var color_btn := ColorPickerButton.new()
	color_btn.focus_mode = Control.FOCUS_ALL
	color_btn.edit_alpha = false
	color_btn.color = m.get("label_color", Color.WHITE) as Color
	color_btn.custom_minimum_size = Vector2(64, 30)
	color_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	color_row.add_child(color_btn)
	color_btn.color_changed.connect(func(c: Color):
		_set_value("label_color", "#" + c.to_html(false)))

	var align_row := HBoxContainer.new()
	align_row.add_theme_constant_override("separation", 8)
	menu.container.add_child(align_row)
	align_row.add_child(menu.page_general._make_row_label("Buttons"))
	var align_opt := OptionButton.new()
	align_opt.add_item("Right")
	align_opt.add_item("Left")
	align_opt.selected = 1 if String(m.get("button_alignment", "right")) == "left" else 0
	align_opt.custom_minimum_size = Vector2(0, 32)
	align_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	align_row.add_child(align_opt)
	align_opt.item_selected.connect(func(i: int):
		_set_value("button_alignment", "left" if i == 1 else "right"))

	menu.container.add_child(menu._make_section("Effects"))
	for fx: Dictionary in EFFECTS:
		_add_effect(fx, m)

	var reset := menu._make_btn("Reset to defaults", "action-button")
	reset.custom_minimum_size = Vector2(0, 36)
	reset.pressed.connect(func():
		_reset()
		# Reconstruit la page sur les valeurs des fichiers. Le rechargement du
		# décor attend le prochain tick : on recharge tout de suite pour que
		# les curseurs affichent les bonnes valeurs.
		Decorations.load_config()
		_show_decorations())
	menu.container.add_child(reset)

	menu.container.add_child(menu._make_spacer())
	menu.container.add_child(menu._make_back_btn())

func _add_slider(spec: Dictionary, value: float) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	menu.container.add_child(row)
	row.add_child(menu.page_general._make_row_label(String(spec["label"])))

	var slider := HSlider.new()
	slider.min_value = float(spec["min"])
	slider.max_value = float(spec["max"])
	slider.step = float(spec["step"])
	slider.value = clampf(value, slider.min_value, slider.max_value)
	slider.custom_minimum_size = Vector2(0, 30)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(slider)

	var val := Label.new()
	val.custom_minimum_size = Vector2(56, 0)
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 13)
	val.add_theme_color_override("font_color", Color(0.6, 0.65, 0.75))
	row.add_child(val)

	# `mult` : valeur affichée = valeur stockée × mult (100 → %, 1000 → ms).
	var mult := float(spec.get("mult", 1.0))
	var fmt := String(spec["fmt"])
	var display := func(v: float) -> void:
		val.text = fmt % int(round(v * mult))
	display.call(slider.value)
	slider.value_changed.connect(func(v: float):
		display.call(v)
		_set_value(String(spec["key"]), v))

func _add_effect(fx: Dictionary, m: Dictionary) -> void:
	var kind := String(fx["kind"])
	var check := CheckButton.new()
	check.text = String(fx["label"])
	check.button_pressed = Decorations.effect_enabled(kind)
	check.custom_minimum_size = Vector2(0, 36)
	check.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	check.add_theme_font_size_override("font_size", 14)
	menu.container.add_child(check)
	check.toggled.connect(func(on: bool): _set_value("effect_" + kind, on))

	var duration_key := String(fx["duration"])
	if duration_key == "":
		return
	_add_slider({"key": duration_key, "label": "  Duration", "min": 0.05, "max": 1.5,
		"step": 0.05, "fmt": "%d ms", "mult": 1000.0}, float(m.get(duration_key, 0.3)))

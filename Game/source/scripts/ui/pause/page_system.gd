extends Node
## Page Display (écran, résolution, fréquence de la session KMS).
##
## Module de PauseMenu (nœud enfant « PageSystem »), créé par la façade : l'état partagé vit dans la façade
## (`menu`), l'état propre au module vit ici. Logique pure : scripts/system_config.gd.

const PauseMenu := preload("res://scripts/ui/pause_menu.gd")
const SystemConfig := preload("res://scripts/system_config.gd")
var menu: PauseMenu = null

# Sorties DRM lues à l'ouverture de la page (WlrCompositor.list_drm_outputs).
var _outputs: Array = []

func _hint(text: String, color := Color(0.6, 0.65, 0.75)) -> Label:
	var hint := Label.new()
	hint.text = text
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", color)
	return hint

func _option() -> OptionButton:
	var opt := OptionButton.new()
	opt.custom_minimum_size = Vector2(0, 40)
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.add_theme_font_size_override("font_size", 14)
	return opt

# ── Display ──────────────────────────────────────────────────────────

func _show_display() -> void:
	menu._clear()
	menu._waiting_action = ""
	menu._current_view = "display"

	menu.container.add_child(menu._make_title("DISPLAY"))

	var in_kms := DisplayServer.get_name() == "kms"
	if in_kms:
		var sz := DisplayServer.screen_get_size()
		menu.container.add_child(_hint("Current: %dx%d @ %s Hz" % [sz.x, sz.y,
			_hz_text(DisplayServer.screen_get_refresh_rate())], Color(0.85, 0.87, 0.9)))
	menu.container.add_child(_hint("Screen and mode of the CyberRealm (KMS) session, applied at its next start.%s" \
		% ("" if in_kms else "\nOther sessions follow the host desktop settings.")))

	if ClassDB.class_exists("WlrCompositor"):
		_outputs = ClassDB.class_call_static("WlrCompositor", "list_drm_outputs")
	if _outputs.is_empty():
		menu.container.add_child(_hint("No connected screen found (/dev/dri).", Color(0.9, 0.5, 0.45)))
		menu.container.add_child(menu._make_spacer())
		menu.container.add_child(menu._make_back_btn())
		return

	var cur := get_display_setting()
	var out_name: String = cur["output"]
	var mode := SystemConfig.parse_mode(cur["mode"])

	# Écran
	menu.container.add_child(menu._make_row_label("Screen"))
	var out_opt := _option()
	out_opt.add_item("Automatic (built-in screen first)")
	out_opt.set_item_metadata(0, "")
	for o in _outputs:
		out_opt.add_item("%s%s" % [o["name"], "  (built-in)" if o["internal"] else ""])
		out_opt.set_item_metadata(out_opt.item_count - 1, String(o["name"]))
		if o["name"] == out_name:
			out_opt.selected = out_opt.item_count - 1
	menu.container.add_child(out_opt)

	# Résolutions de l'écran choisi (automatique : celui que prendrait le driver).
	var groups := SystemConfig.group_modes(_auto_output(out_name).get("modes", []))
	menu.container.add_child(menu._make_row_label("Resolution"))
	var res_opt := _option()
	res_opt.add_item("Automatic (largest)")
	res_opt.set_item_metadata(0, Vector2i.ZERO)
	var rates: Array = []
	for g in groups:
		res_opt.add_item("%dx%d" % [g["width"], g["height"]])
		res_opt.set_item_metadata(res_opt.item_count - 1, Vector2i(g["width"], g["height"]))
		if not mode.is_empty() and g["width"] == mode["width"] and g["height"] == mode["height"]:
			res_opt.selected = res_opt.item_count - 1
			rates = g["rates"]
	if res_opt.selected == 0 and not groups.is_empty():
		rates = groups[0]["rates"]
	menu.container.add_child(res_opt)

	menu.container.add_child(menu._make_row_label("Refresh rate"))
	var hz_opt := _option()
	hz_opt.add_item("Automatic (highest)")
	hz_opt.set_item_metadata(0, 0.0)
	for hz in rates:
		hz_opt.add_item("%s Hz" % _hz_text(hz))
		hz_opt.set_item_metadata(hz_opt.item_count - 1, float(hz))
		if not mode.is_empty() and mode["refresh"] > 0.0 and absf(float(hz) - mode["refresh"]) < 0.01:
			hz_opt.selected = hz_opt.item_count - 1
	menu.container.add_child(hz_opt)

	out_opt.item_selected.connect(func(_i: int):
		# Autre écran : ses modes diffèrent, on repart en automatique.
		_apply_display(String(out_opt.get_item_metadata(out_opt.selected)), Vector2i.ZERO, 0.0))
	res_opt.item_selected.connect(func(_i: int):
		_apply_display(String(out_opt.get_item_metadata(out_opt.selected)),
			res_opt.get_item_metadata(res_opt.selected), 0.0))
	hz_opt.item_selected.connect(func(_i: int):
		var sz: Vector2i = res_opt.get_item_metadata(res_opt.selected)
		if sz == Vector2i.ZERO and not groups.is_empty():
			# Fréquence choisie sans résolution : celle de la résolution affichée.
			sz = Vector2i(groups[0]["width"], groups[0]["height"])
		_apply_display(String(out_opt.get_item_metadata(out_opt.selected)), sz,
			float(hz_opt.get_item_metadata(hz_opt.selected))))

	menu.container.add_child(menu._make_spacer())
	menu.container.add_child(menu._make_back_btn())

static func _hz_text(hz: float) -> String:
	return str(int(round(hz))) if absf(hz - round(hz)) < 0.05 else "%.2f" % hz

# Écran nommé, sinon celui que le driver KMS choisirait (dalle interne, puis le premier).
func _auto_output(name: String) -> Dictionary:
	for o in _outputs:
		if o["name"] == name:
			return o
	for o in _outputs:
		if o["internal"]:
			return o
	return _outputs[0] if not _outputs.is_empty() else {}

func get_display_setting() -> Dictionary:
	return {
		"output": String(menu._settings.get("display_output", "")),
		"mode": String(menu._settings.get("display_mode", "")),
	}

func _apply_display(output: String, size: Vector2i, refresh: float) -> void:
	var mode := SystemConfig.format_mode(size.x, size.y, refresh)
	menu._settings["display_output"] = output
	menu._settings["display_mode"] = mode
	menu._save_settings()
	var err := SystemConfig.write_kms_env(output, mode)
	if err != OK:
		push_error("page_system: écriture de %s impossible (%s)" % [SystemConfig.kms_env_path(), error_string(err)])
	_show_display()

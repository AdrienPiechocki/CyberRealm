extends Node
## Pages Display (écran, résolution, fréquence de la session KMS ; contenu des
## écrans secondaires) et Environment Variables (environnement des applications du jeu).
##
## Module de PauseMenu (nœud enfant « PageSystem »), créé par la façade : l'état partagé vit dans la façade
## (`menu`), l'état propre au module vit ici. Logique pure : scripts/system_config.gd.

const PauseMenu := preload("res://scripts/ui/pause_menu.gd")
const SystemConfig := preload("res://scripts/system_config.gd")
const ScreenConfig := preload("res://scripts/secondary_screen_config.gd")
const SecondaryScreens := preload("res://scripts/windows/secondary_screens.gd")
const LayoutEditor := preload("res://scripts/ui/pause/layout_editor.gd")
const ArrangementEditor := preload("res://scripts/ui/pause/arrangement_editor.gd")
var menu: PauseMenu = null
## Fenêtres ouvertes pour les écrans secondaires : Callable() -> [{id, app_id, title}]
## (posé par wayland_room, secondary_screens.gd).
var open_windows: Callable

# Sorties DRM lues à l'ouverture de la page (WlrCompositor.list_drm_outputs).
var _outputs: Array = []
# Variable en cours d'édition (nom), "" = ajout.
var _editing_env := ""
var _editing_kms := false # la variable éditée vient de kms.env
var _screens_scroll: ScrollContainer = null # défilement de la page Display (écrans secondaires)
var _keep_scroll := -1
var _editor_selection: Dictionary = {} # écran -> case sélectionnée dans l'éditeur de disposition

func _hint(text: String, color := Color(0.6, 0.65, 0.75)) -> Label:
	var hint := Label.new()
	hint.text = text
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", color)
	return hint

# Ligne « libellé + contrôle », comme celles que le shell regroupe en haut de page
# (_normalize_page_layout ne descend pas dans la zone qui défile).
func _row(text: String, ctrl: Control) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var label: Label = menu._make_row_label(text)
	label.custom_minimum_size.x = 230
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	label.add_theme_font_size_override("font_size", 14)
	row.add_child(label)
	ctrl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ctrl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(ctrl)
	return row

func _option() -> OptionButton:
	var opt := OptionButton.new()
	opt.custom_minimum_size = Vector2(0, 40)
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.add_theme_font_size_override("font_size", 14)
	return opt

# ── Display ──────────────────────────────────────────────────────────

func _show_display() -> void:
	# Page reconstruite après une modification : on garde la position de défilement.
	_keep_scroll = -1
	if menu._current_view == "display" and is_instance_valid(_screens_scroll):
		_keep_scroll = _screens_scroll.scroll_vertical
	menu._clear()
	menu._waiting_action = ""
	menu._current_view = "display"

	menu.container.add_child(menu._make_title("DISPLAY"))
	# Avec des écrans secondaires, toutes les options défilent (écran du jeu,
	# disposition des écrans, réglages de chaque écran) ; titre et retour fixes.
	var page := _begin_secondary_screens()

	var in_kms := DisplayServer.get_name() == "kms"
	if in_kms:
		var sz := DisplayServer.screen_get_size()
		page.add_child(_hint("Current: %s %dx%d @ %s Hz" % [_current_output_name(), sz.x, sz.y,
			_hz_text(DisplayServer.screen_get_refresh_rate())], Color(0.85, 0.87, 0.9)))
		page.add_child(_hint("Screen, resolution and refresh rate apply right away\n(a screen on another graphics card: at the next start of the session)."))
	else:
		page.add_child(_hint("Screen and mode of the CyberRealm (KMS) session, applied at its next start.\nOther sessions follow the host desktop settings."))

	if ClassDB.class_exists("WlrCompositor"):
		_outputs = ClassDB.class_call_static("WlrCompositor", "list_drm_outputs")
	if _outputs.is_empty():
		page.add_child(_hint("No connected screen found (/dev/dri).", Color(0.9, 0.5, 0.45)))
		menu.container.add_child(menu._make_spacer())
		menu.container.add_child(menu._make_back_btn())
		return

	var cur := get_display_setting()
	var out_name: String = cur["output"]
	var mode := SystemConfig.parse_mode(cur["mode"])

	# Écran
	var out_opt := _option()
	out_opt.add_item("Automatic (built-in screen first)")
	out_opt.set_item_metadata(0, "")
	var cur_out := _current_output_name()
	for o in _outputs:
		var note := "  (built-in)" if o["internal"] else ""
		if in_kms and o["name"] != cur_out and not _live_switchable(o["name"]):
			note += "  (next start)"
		out_opt.add_item("%s%s" % [o["name"], note])
		out_opt.set_item_metadata(out_opt.item_count - 1, String(o["name"]))
		if o["name"] == out_name:
			out_opt.selected = out_opt.item_count - 1
	page.add_child(_row("Screen", out_opt))

	# Résolutions de l'écran choisi (automatique : celui que prendrait le driver).
	var groups := SystemConfig.group_modes(_auto_output(out_name).get("modes", []))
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
	page.add_child(_row("Resolution", res_opt))

	var hz_opt := _option()
	hz_opt.add_item("Automatic (highest)")
	hz_opt.set_item_metadata(0, 0.0)
	for hz in rates:
		hz_opt.add_item("%s Hz" % _hz_text(hz))
		hz_opt.set_item_metadata(hz_opt.item_count - 1, float(hz))
		if not mode.is_empty() and mode["refresh"] > 0.0 and absf(float(hz) - mode["refresh"]) < 0.01:
			hz_opt.selected = hz_opt.item_count - 1
	page.add_child(_row("Refresh rate", hz_opt))

	out_opt.item_selected.connect(func(_i: int):
		var new_out := String(out_opt.get_item_metadata(out_opt.selected))
		# Même écran (« Automatique » <-> l'écran qu'il désigne) : la résolution
		# choisie reste. Autre écran : ses modes diffèrent, on repart en automatique.
		if _auto_output(new_out).get("name", "") == _auto_output(out_name).get("name", ""):
			_apply_display(new_out, Vector2i(int(mode.get("width", 0)), int(mode.get("height", 0))),
				float(mode.get("refresh", 0.0)), false)
		else:
			_apply_display(new_out, Vector2i.ZERO, 0.0))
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

	_add_secondary_screens(page)

	# La zone qui défile prend tout l'espace libre (un espaceur le lui partagerait).
	if _screens_scroll == null:
		menu.container.add_child(menu._make_spacer())
	menu.container.add_child(menu._make_back_btn())

# ── Écrans secondaires ───────────────────────────────────────────────
# Fond d'écran + 1 à 4 fenêtres (miroirs non interactifs) sur chaque écran autre
# que celui du jeu ; appliqué tout de suite (secondary_screens.gd).

# Zone qui défile ; renvoie la boîte où placer le contenu de la page
# (menu.container sans écran secondaire : le panneau défile alors lui-même).
func _begin_secondary_screens() -> VBoxContainer:
	_screens_scroll = null
	var names := SecondaryScreens.displayed_names()
	if names.is_empty():
		return menu.container
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	menu.container.add_child(scroll)
	_screens_scroll = scroll
	if _keep_scroll > 0:
		_restore_scroll(scroll, _keep_scroll)
	return box

func _add_secondary_screens(box: VBoxContainer) -> void:
	var names := SecondaryScreens.displayed_names()
	if names.is_empty():
		return
	var all := get_secondary_screens()
	_add_arrangement(box, names, all)
	var open: Array = open_windows.call() if open_windows.is_valid() else []
	for i in names.size():
		var screen: String = names[i]
		# Disposition libre seulement : un réglage prédéfini y est converti.
		var setting := ScreenConfig.as_custom(ScreenConfig.screen_setting(all, screen))
		var sz := ScreenConfig.oriented_size(SecondaryScreens.physical_size(screen), setting["orientation"])
		box.add_child(menu._make_row_label("Secondary screen: %s  (%dx%d)" % [screen, sz.x, sz.y]))

		var orient_opt := _option()
		for o in ScreenConfig.ORIENTATIONS:
			orient_opt.add_item(o["label"])
			orient_opt.set_item_metadata(orient_opt.item_count - 1, int(o["degrees"]))
			if o["degrees"] == setting["orientation"]:
				orient_opt.selected = orient_opt.item_count - 1
		orient_opt.item_selected.connect(func(idx: int):
			# Les cases restent au même endroit de la dalle : elles tournent avec l'écran.
			var to := int(orient_opt.get_item_metadata(idx))
			setting["rects"] = ScreenConfig.reorient_rects(setting["rects"], int(setting["orientation"]), to)
			setting["orientation"] = to
			_store_screen(screen, setting))
		box.add_child(orient_opt)

		var mode_opt := _screen_mode_option(screen, setting)
		if mode_opt:
			box.add_child(mode_opt)

		if not setting["rects"].is_empty():
			box.add_child(_gap_row(screen, setting))

		_add_layout_editor(box, screen, setting, Vector2(sz))

		for slot in setting["windows"].size():
			box.add_child(_window_slot_option(screen, setting, slot, open))

# Disposition des écrans : où sont les écrans secondaires par rapport à celui du
# jeu (la souris passe par les bords qui se touchent, secondary_pointer.gd).
func _add_arrangement(box: VBoxContainer, names: PackedStringArray, all: Dictionary) -> void:
	box.add_child(menu._make_row_label("Screen arrangement"))
	box.add_child(_hint("Drag the secondary screens around the game screen (they always stay stuck to another screen,\n" +
		"aligned with it or on the grid): the mouse goes from one screen to another through the edges they share (whenever the\n" +
		"pointer is free: Tab mode, focus mode, game menus — this one included). In Tab mode, Super+Tab on a secondary screen brings you back to the game."))
	var sizes := {}
	for screen in names:
		var st := ScreenConfig.screen_setting(all, screen)
		sizes[screen] = Vector2(ScreenConfig.oriented_size(
			SecondaryScreens.physical_size(screen), st["orientation"]))
	var rects := ScreenConfig.screen_rects(Vector2(DisplayServer.screen_get_size(0)), sizes, all)
	var editor := ArrangementEditor.new()
	editor.setup(rects)
	editor.screen_moved.connect(func(screen: String, pos: Vector2):
		var setting := ScreenConfig.as_custom(ScreenConfig.screen_setting(get_secondary_screens(), screen))
		setting["position"] = pos
		_store_screen(screen, setting))
	box.add_child(editor)

# Espacement entre les fenêtres (et au bord) d'un écran secondaire, en px de
# l'écran. _store_screen reconstruit la page : pendant un glissement, on
# n'enregistre qu'au relâchement, sinon la reconstruction couperait le geste ;
# au clavier / à la manette (pas de glissement), chaque cran est enregistré.
func _gap_row(screen: String, setting: Dictionary) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.add_child(menu.page_general._make_row_label("Window spacing"))
	var slider := HSlider.new()
	slider.min_value = ScreenConfig.GAP_MIN
	slider.max_value = ScreenConfig.GAP_MAX
	slider.step = 1
	slider.value = int(setting["gap"])
	slider.custom_minimum_size = Vector2(0, 30)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(slider)
	var val := Label.new()
	val.text = "%d px" % int(slider.value)
	val.custom_minimum_size = Vector2(56, 0)
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_font_size_override("font_size", 13)
	val.add_theme_color_override("font_color", Color(0.6, 0.65, 0.75))
	row.add_child(val)
	var dragging := [false]
	var store := func() -> void:
		if int(slider.value) == int(setting["gap"]):
			return
		setting["gap"] = int(slider.value)
		_store_screen(screen, setting)
	slider.drag_started.connect(func(): dragging[0] = true)
	slider.drag_ended.connect(func(_changed: bool):
		dragging[0] = false
		store.call())
	slider.value_changed.connect(func(v: float):
		val.text = "%d px" % int(v)
		if not dragging[0]:
			store.call())
	return row

# Résolution d'un écran secondaire : appliquée à chaud par le driver
# (CYBERREALM_KMS_SCREEN_MODES, publiée par secondary_screens.gd). null si les
# modes de l'écran sont inconnus.
func _screen_mode_option(screen: String, setting: Dictionary) -> OptionButton:
	var modes: Array = []
	for o in _outputs:
		if o["name"] == screen:
			modes = o.get("modes", [])
	var groups := SystemConfig.group_modes(modes)
	if groups.is_empty():
		return null
	var wanted := SystemConfig.parse_mode(String(setting.get("mode", "")))
	var opt := _option()
	opt.add_item("Resolution: automatic (largest)")
	opt.set_item_metadata(0, "")
	for g in groups:
		for hz in g["rates"]:
			opt.add_item("Resolution: %dx%d @ %s Hz" % [g["width"], g["height"], _hz_text(hz)])
			opt.set_item_metadata(opt.item_count - 1, SystemConfig.format_mode(g["width"], g["height"], hz))
			if not wanted.is_empty() and g["width"] == wanted["width"] and g["height"] == wanted["height"] \
					and (wanted["refresh"] <= 0.0 or absf(float(hz) - wanted["refresh"]) < 0.01) and opt.selected == 0:
				opt.selected = opt.item_count - 1
	opt.item_selected.connect(func(idx: int):
		setting["mode"] = String(opt.get_item_metadata(idx))
		_store_screen(screen, setting)
		# Le driver applique au prochain tour d'événements : taille affichée à jour ensuite.
		get_tree().create_timer(0.5).timeout.connect(func():
			if menu.visible and menu._current_view == "display":
				_show_display()))
	return opt

# Remet le défilement une fois le contenu mis en page (sa hauteur n'est connue
# qu'après quelques frames) ; masqué entre-temps pour ne pas voir le saut.
func _restore_scroll(scroll: ScrollContainer, value: int) -> void:
	scroll.modulate.a = 0.0
	for i in 3:
		await get_tree().process_frame
		if not is_instance_valid(scroll):
			return
		scroll.scroll_vertical = value
	scroll.modulate.a = 1.0

func _add_layout_editor(box: VBoxContainer, screen: String, setting: Dictionary, screen_size: Vector2) -> void:
	box.add_child(_hint("Drag a box to move it, one of its corners to resize it, right-click to remove it.\n" +
		"A clicked box comes to the front; click again without dragging to bring the one below.\n" +
		"The thick edge is the bottom of the screen's panel: boxes turn with the screen when you change its orientation."))
	var labels := []
	for w in setting["windows"]:
		var t := ""
		if w is Dictionary:
			t = String(w.get("title", ""))
			if t == "":
				t = String(w.get("app_id", ""))
		labels.append(t)
	var editor := LayoutEditor.new()
	# La page est reconstruite à chaque changement : la sélection est rendue à l'éditeur neuf.
	editor.setup(setting["rects"], labels, screen_size, 560.0, int(_editor_selection.get(screen, -1)))
	editor.orientation = int(setting["orientation"])
	editor.selection_changed.connect(func(i: int): _editor_selection[screen] = i)
	editor.layout_changed.connect(func(rects: Array, order: Array):
		# Les fenêtres suivent leur case (réordonnée ou retirée).
		var wins := []
		for o in order:
			wins.append(setting["windows"][o] if o < setting["windows"].size() else {})
		setting["windows"] = wins
		setting["rects"] = rects
		_store_screen(screen, setting))
	box.add_child(editor)
	if setting["rects"].size() < ScreenConfig.MAX_CUSTOM_WINDOWS:
		var add := menu._make_btn("Add a window")
		add.custom_minimum_size = Vector2(200, 36)
		add.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		add.pressed.connect(func():
			# Première case : tout l'écran ; les suivantes décalées en cascade, pour ne
			# pas recouvrir exactement la précédente.
			var n: int = setting["rects"].size()
			var r := Rect2(0, 0, 1, 1) if n == 0 else \
				ScreenConfig.snap_rect(Rect2(Vector2(0.05, 0.05) * (n % 6) + Vector2(0.1, 0.1), Vector2(0.4, 0.4)))
			setting["rects"] = setting["rects"] + [r]
			_editor_selection[screen] = n
			setting["windows"] = setting["windows"] + [{}]
			_store_screen(screen, setting))
		box.add_child(add)

func _window_slot_option(screen: String, setting: Dictionary, slot: int, open: Array) -> OptionButton:
	var opt := _option()
	var saved: Dictionary = setting["windows"][slot]
	opt.add_item("Window %d: (none)" % (slot + 1))
	opt.set_item_metadata(0, {})
	var found := false
	for w in open:
		var entry := {"app_id": String(w["app_id"]), "title": String(w["title"])}
		if entry["app_id"] == "":
			continue
		opt.add_item("Window %d: %s" % [slot + 1, _window_label(entry)])
		opt.set_item_metadata(opt.item_count - 1, entry)
		if not found and not saved.is_empty() and entry == saved:
			opt.selected = opt.item_count - 1
			found = true
	if not found and not saved.is_empty():
		# Fenêtre choisie mais pas ouverte (ou titre changé) : gardée, elle
		# réapparaîtra à l'ouverture de l'app.
		opt.add_item("Window %d: %s  (not open)" % [slot + 1, _window_label(saved)])
		opt.set_item_metadata(opt.item_count - 1, saved)
		opt.selected = opt.item_count - 1
	opt.item_selected.connect(func(idx: int):
		setting["windows"][slot] = opt.get_item_metadata(idx)
		_store_screen(screen, setting))
	return opt

static func _window_label(w: Dictionary) -> String:
	var title := String(w.get("title", ""))
	if title.length() > 60:
		title = title.substr(0, 57) + "..."
	return "%s — %s" % [title, w["app_id"]] if title != "" else String(w["app_id"])

func get_secondary_screens() -> Dictionary:
	var v = menu._settings.get(ScreenConfig.SETTINGS_KEY, {})
	return v if v is Dictionary else {}

## Remplace tous les réglages des écrans secondaires (bind send_to_screen) :
## enregistrés et appliqués tout de suite.
func set_secondary_screens(all: Dictionary) -> void:
	menu._settings[ScreenConfig.SETTINGS_KEY] = all
	menu._save_settings()
	menu.secondary_screens_changed.emit(all)
	if menu.visible and menu._current_view == "display":
		_show_display()

func _store_screen(screen: String, setting: Dictionary) -> void:
	store_screen_setting(screen, setting)
	_show_display()

## Enregistre et applique le réglage d'un écran secondaire (normalisé, cf.
## ScreenConfig.screen_setting) : page Display et éditeur du sélecteur de Super+M.
func store_screen_setting(screen: String, setting: Dictionary) -> void:
	var all := get_secondary_screens().duplicate(true)
	# Les fenêtres au-delà du nombre de cases sont gardées : revenir à une
	# disposition plus grande les retrouve.
	var previous = all.get(screen, {})
	var wins: Array = setting["windows"].duplicate(true)
	if setting["layout"] != "custom" and previous is Dictionary and previous.get("windows") is Array:
		var old: Array = previous["windows"]
		for i in range(wins.size(), old.size()):
			wins.append(old[i])
	var entry := {"layout": setting["layout"], "windows": wins, "orientation": int(setting.get("orientation", 0)),
		"gap": int(setting.get("gap", ScreenConfig.MARGIN))}
	if String(setting.get("mode", "")) != "":
		entry["mode"] = String(setting["mode"])
	# Place dans la disposition des écrans (secondary_pointer.gd) : gardée telle quelle.
	if setting.get("position") is Vector2:
		entry["position"] = [setting["position"].x, setting["position"].y]
	elif previous is Dictionary and previous.has("position"):
		entry["position"] = previous["position"]
	# La disposition libre est gardée même sous une disposition prédéfinie :
	# y revenir la retrouve. Libre et vide : fond d'écran seul.
	if setting["layout"] == "custom":
		entry["rects"] = ScreenConfig.rects_to_json(setting.get("rects", []))
	elif previous is Dictionary and previous.has("rects"):
		entry["rects"] = previous["rects"]
	all[screen] = entry
	menu._settings[ScreenConfig.SETTINGS_KEY] = all
	menu._save_settings()
	menu.secondary_screens_changed.emit(all)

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

# live = false : rien à changer à l'écran en cours (seul le réglage enregistré change).
func _apply_display(output: String, size: Vector2i, refresh: float, live := true) -> void:
	var mode := SystemConfig.format_mode(size.x, size.y, refresh)
	menu._settings["display_output"] = output
	menu._settings["display_mode"] = mode
	menu._save_settings()
	var err := SystemConfig.write_kms_env(output, mode)
	if err != OK:
		push_error("page_system: écriture de %s impossible (%s)" % [SystemConfig.kms_env_path(), error_string(err)])
	if live:
		_apply_live(output, size, refresh)
	_show_display()

# Écran réellement affiché par la session KMS (publié par le driver).
func _current_output_name() -> String:
	var cur := OS.get_environment("CYBERREALM_KMS_CURRENT_OUTPUT")
	if cur == "":
		cur = String(_auto_output(OS.get_environment(SystemConfig.KMS_OUTPUT_KEY)).get("name", ""))
	return cur

# Session KMS : le driver change de mode à chaud quand CYBERREALM_KMS_MODE change
# (même variable qu'au démarrage), sur l'écran courant seulement. Changer d'écran
# attend le prochain démarrage : à chaud, Mesa refuse de revenir sur un écran déjà
# utilisé (cf. compositors/godot-patches/kms-display-driver.md). « Automatique »
# est résolu ici (plus grande résolution, plus haute fréquence) ; kms.env garde
# l'automatique.
func _apply_live(output: String, size: Vector2i, refresh: float) -> void:
	if DisplayServer.get_name() != "kms":
		return
	var current := _auto_output(_current_output_name())
	var target := _auto_output(output)
	if current.is_empty() or target.is_empty():
		return
	if target["name"] != current["name"]:
		# Autre écran du même GPU : le driver échange l'écran du jeu et cet écran
		# secondaire (CYBERREALM_KMS_OUTPUT, la variable du démarrage) ; il garde le
		# mode que l'écran affiche déjà.
		if _live_switchable(target["name"]):
			OS.set_environment(SystemConfig.KMS_OUTPUT_KEY, String(target["name"]))
			_refresh_display_later()
		return
	var groups := SystemConfig.group_modes(target.get("modes", []))
	if groups.is_empty():
		return
	var g: Dictionary = groups[0]
	if size != Vector2i.ZERO:
		g = {}
		for cand in groups:
			if cand["width"] == size.x and cand["height"] == size.y:
				g = cand
		if g.is_empty():
			return
	var hz := refresh if refresh > 0.0 else float(g["rates"][0])
	OS.set_environment(SystemConfig.KMS_MODE_KEY, SystemConfig.format_mode(g["width"], g["height"], hz))
	_refresh_display_later()

# Le driver applique au prochain tour d'événements : « Current » à jour ensuite.
func _refresh_display_later() -> void:
	get_tree().create_timer(0.5).timeout.connect(func():
		if menu.visible and menu._current_view == "display":
			_show_display())

# Écran que le driver peut prendre à chaud : un écran secondaire branché (même GPU).
func _live_switchable(screen_name: String) -> bool:
	return SecondaryScreens.secondary_names().has(screen_name)

# ── Environment variables ────────────────────────────────────────────

func _show_env_vars() -> void:
	menu._clear()
	menu._waiting_action = ""
	menu._current_view = "env_vars"

	menu.container.add_child(menu._make_title("ENVIRONMENT VARIABLES"))
	menu.container.add_child(_hint("Added to the environment of the apps launched in the game\n($VAR and ${VAR} are expanded). Running apps keep their environment.\nEntries marked kms.env come from ~/.config/cyberrealm/kms.env: changes apply at the next KMS session."))

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 4)
	scroll.add_child(list)
	menu.container.add_child(scroll)

	var vars := get_env_vars()
	var kms := SystemConfig.kms_env_vars(SystemConfig.read_kms_env())
	if vars.is_empty() and kms.is_empty():
		var empty_label := Label.new()
		empty_label.text = "(no variables)"
		empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty_label.add_theme_font_size_override("font_size", 13)
		empty_label.add_theme_color_override("font_color", Color(0.5, 0.52, 0.58))
		list.add_child(empty_label)
	var entries: Array = []
	for name in vars:
		entries.append({"name": name, "text": "%s=%s" % [name, vars[name]], "kms": false})
	for name in kms:
		var tag: String = "kms.env" if kms[name]["exported"] else "kms.env, not exported"
		entries.append({"name": name, "text": "%s=%s   (%s)" % [name, kms[name]["value"], tag], "kms": true})
	for entry in entries:
		var name: String = entry["name"]
		var from_kms: bool = entry["kms"]
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var label := Label.new()
		label.text = entry["text"]
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		label.add_theme_font_size_override("font_size", 14)
		label.add_theme_color_override("font_color", Color(0.85, 0.87, 0.9))
		row.add_child(label)
		var edit_btn := menu._make_btn("Edit", "success-button")
		edit_btn.custom_minimum_size = Vector2(90, 36)
		edit_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		edit_btn.pressed.connect(func():
			_editing_env = name
			_editing_kms = from_kms
			_show_env_vars())
		row.add_child(edit_btn)
		var remove_btn := menu._make_btn("Remove", "remove-button")
		remove_btn.custom_minimum_size = Vector2(100, 36)
		remove_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		remove_btn.pressed.connect((_remove_kms_env if from_kms else _remove_env).bind(name))
		row.add_child(remove_btn)
		list.add_child(row)

	var error_label := _hint("", Color(0.9, 0.5, 0.45))
	var add_row := HBoxContainer.new()
	add_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var name_le := menu._make_line_edit()
	name_le.placeholder_text = "NAME"
	name_le.custom_minimum_size.x = 200
	name_le.size_flags_horizontal = Control.SIZE_FILL
	var value_le := menu._make_line_edit()
	value_le.placeholder_text = "value"
	if _editing_env != "" and _editing_kms and kms.has(_editing_env):
		name_le.text = _editing_env
		value_le.text = kms[_editing_env]["value"]
	elif _editing_env != "" and not _editing_kms and vars.has(_editing_env):
		name_le.text = _editing_env
		value_le.text = vars[_editing_env]
	add_row.add_child(name_le)
	add_row.add_child(value_le)
	var save := func(_t = ""):
		var err := _save_env(name_le.text.strip_edges(), value_le.text)
		if err != "":
			error_label.text = err
	name_le.text_submitted.connect(save)
	value_le.text_submitted.connect(save)
	var add_btn := menu._make_btn("Save" if _editing_env != "" else "Add")
	add_btn.custom_minimum_size = Vector2(90, 36)
	add_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	add_btn.pressed.connect(save)
	add_row.add_child(add_btn)
	menu.container.add_child(add_row)
	menu.container.add_child(error_label)

	menu.container.add_child(menu._make_back_btn())

## Variables réglées, dans l'ordre d'ajout : {NOM: valeur brute (non expansée)}.
func get_env_vars() -> Dictionary:
	var out := {}
	for pair in menu._settings.get("app_env", []):
		if pair is Array and pair.size() == 2:
			out[String(pair[0])] = String(pair[1])
	return out

func _store_env_vars(vars: Dictionary) -> void:
	var arr := []
	for k in vars:
		arr.append([k, vars[k]])
	menu._settings["app_env"] = arr
	menu._save_settings()
	menu.app_env_changed.emit(vars)

# Renvoie un message d'erreur, "" si enregistré.
func _save_env(name: String, value: String) -> String:
	if not SystemConfig.is_valid_env_name(name):
		return "Invalid name: letters, digits and _ only, not starting with a digit."
	if _editing_env != "" and _editing_kms:
		return _save_kms_env(name, value)
	var vars := get_env_vars()
	if _editing_env != "" and _editing_env != name:
		# Renommage : l'ancienne variable disparaît, la nouvelle prend sa place.
		var renamed := {}
		for k in vars:
			if k == _editing_env:
				renamed[name] = value
			elif k != name:
				renamed[k] = vars[k]
		vars = renamed
	else:
		vars[name] = value
	_editing_env = ""
	_store_env_vars(vars)
	_show_env_vars()
	return ""

# Réécrit dans kms.env la variable en cours d'édition (renommage compris).
func _save_kms_env(name: String, value: String) -> String:
	if name == SystemConfig.KMS_OUTPUT_KEY or name == SystemConfig.KMS_MODE_KEY:
		return "This variable is set from the Display page."
	var text := SystemConfig.read_kms_env()
	var kms := SystemConfig.kms_env_vars(text)
	if name != _editing_env and kms.has(name):
		return "%s is already set in kms.env." % name
	var literal: bool = kms.get(_editing_env, {}).get("literal", false)
	var line := SystemConfig.kms_env_line(name, value, literal)
	var err := SystemConfig.save_kms_env_text(SystemConfig.replace_kms_var(text, _editing_env, line))
	if err != OK:
		return "Could not write kms.env (%s)." % error_string(err)
	_editing_env = ""
	_show_env_vars()
	return ""

func _remove_kms_env(name: String) -> void:
	var err := SystemConfig.save_kms_env_text(SystemConfig.replace_kms_var(SystemConfig.read_kms_env(), name, ""))
	if err != OK:
		push_error("page_system: écriture de %s impossible (%s)" % [SystemConfig.kms_env_path(), error_string(err)])
	if _editing_env == name and _editing_kms:
		_editing_env = ""
	_show_env_vars()

func _remove_env(name: String) -> void:
	var vars := get_env_vars()
	vars.erase(name)
	if _editing_env == name and not _editing_kms:
		_editing_env = ""
	_store_env_vars(vars)
	_show_env_vars()

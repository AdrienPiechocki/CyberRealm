extends Node
## Page App Shortcuts : raccourcis globaux demandés par les applications (portail
## xdg GlobalShortcuts) — réassigner, désactiver, revenir au choix de l'application.
##
## Module de PauseMenu (nœud enfant « PageAppShortcuts »), créé par la façade : l'état partagé vit dans la façade
## (`menu`), l'état propre au module vit ici.

const PauseMenu := preload("res://scripts/ui/pause_menu.gd")
const Shortcuts := preload("res://scripts/input/global_shortcuts.gd")
const REFRESH_SEC := 1.0
var menu: PauseMenu = null

var _waiting_key := "" # "<app>/<id>" en cours de capture, "" = aucun
var _waiting_button: Button = null
var _shown: Array = [] # liste affichée, pour ne reconstruire qu'au changement
var _message := ""
var _poll := 0.0

func is_capturing() -> bool:
	return _waiting_key != ""

## Appelé par PauseMenu._clear : la page (et son bouton) disparaît.
func cancel_capture() -> void:
	_waiting_key = ""
	_waiting_button = null

func _show_app_shortcuts() -> void:
	menu._clear()
	menu._waiting_action = ""
	menu._current_view = "app_shortcuts"
	_poll = 0.0
	_shown = Shortcuts.list_shortcuts()

	menu.container.add_child(menu._make_title("APP SHORTCUTS"))
	menu.container.add_child(_hint("Global shortcuts requested by running apps.\n"
		+ "Click one, then press a key combination (Escape = disable)."))
	if _message != "":
		menu.container.add_child(_hint(_message))
		_message = ""

	if _shown.is_empty():
		menu.container.add_child(_hint("(no app has requested a global shortcut)"))
	var section := ""
	for entry: Dictionary in _shown:
		var title: String = _app_name(entry["app"]) + ("" if entry["running"] else " (not running)")
		if title != section:
			section = title
			menu.container.add_child(menu._make_section(title))
		menu.container.add_child(_row(entry))

	menu.container.add_child(menu._make_spacer())
	menu.container.add_child(menu._make_back_btn())

func _app_name(app: String) -> String:
	return "Other apps" if app == "host" else app

func _hint(text: String) -> Label:
	var hint := Label.new()
	hint.text = text
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", Color(0.6, 0.65, 0.75))
	return hint

func _row(entry: Dictionary) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(row)

	var label := Label.new()
	label.text = entry["description"]
	label.tooltip_text = entry["key"]
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.add_theme_font_size_override("font_size", 14)
	row.add_child(label)

	var btn := menu._make_btn(Shortcuts.trigger_label(entry["trigger"]))
	btn.custom_minimum_size = Vector2(190, 36)
	btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	btn.pressed.connect(_start_capture.bind(entry["key"], btn))
	row.add_child(btn)

	# Application ouverte : retour à son choix. Sinon, il ne reste que le réglage à oublier.
	var reset := menu._make_btn("Reset" if entry["running"] else "Forget")
	reset.custom_minimum_size = Vector2(90, 36)
	reset.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	reset.disabled = not entry["overridden"]
	if entry["running"]:
		reset.tooltip_text = "App default: " + Shortcuts.trigger_label(entry["preferred"])
	reset.pressed.connect(_apply.bind(entry["key"], null))
	row.add_child(reset)

	var used := _conflicts(entry)
	if not used.is_empty():
		box.add_child(_hint("Takes priority over: " + ", ".join(used)))
	return box

## Ce qu'un déclencheur masque : le jeu consomme la touche avant ses propres binds.
func _conflicts(entry: Dictionary) -> PackedStringArray:
	var out: PackedStringArray = []
	var wanted := Shortcuts.parse_trigger(entry["trigger"])
	if wanted.is_empty():
		return out
	for other: Dictionary in _shown:
		if other["key"] != entry["key"] and other["running"] and Shortcuts.parse_trigger(other["trigger"]) == wanted:
			out.append("%s (%s)" % [other["description"], _app_name(other["app"])])
	for action: String in menu.page_keybinds.REMAPPABLE_ACTIONS:
		if not InputMap.has_action(action):
			continue
		for ev in InputMap.action_get_events(action):
			var kev := ev as InputEventKey
			if kev == null:
				continue
			var code := _logical_code(kev)
			if code == wanted["code"] and Shortcuts._mods_match(kev, wanted["mods"]):
				out.append(action)
				break
	return out

## Code logique d'un bind du jeu, KEY_NONE s'il ne peut pas être connu : kms (comme
## headless) ne sait pas dire quelle lettre la disposition met sur une touche physique.
func _logical_code(kev: InputEventKey) -> int:
	if kev.keycode != KEY_NONE:
		return kev.keycode
	if kev.physical_keycode & KEY_SPECIAL:   # Tab, F1, flèches... : indépendants de la disposition
		return kev.physical_keycode
	if DisplayServer.get_name() in ["kms", "headless"]:
		return KEY_NONE
	return DisplayServer.keyboard_get_keycode_from_physical(kev.physical_keycode)

func _start_capture(key: String, btn: Button) -> void:
	if _waiting_button != null:
		_waiting_button.text = _label_for(_waiting_key)
	_waiting_key = key
	_waiting_button = btn
	btn.text = "Press keys..."

func _label_for(key: String) -> String:
	for entry: Dictionary in _shown:
		if entry["key"] == key:
			return Shortcuts.trigger_label(entry["trigger"])
	return "None"

## Événement reçu pendant une capture (relayé par PauseMenu._input). Vrai = consommé.
func capture(event: InputEvent) -> bool:
	if event is InputEventJoypadButton and event.pressed \
			and event.button_index in [JOY_BUTTON_B, JOY_BUTTON_START]:
		_waiting_button.text = _label_for(_waiting_key)   # annulation, sans rien changer
		cancel_capture()
		return true
	var kev := event as InputEventKey
	if kev == null:
		return false
	if not kev.pressed or kev.echo:
		return true
	if kev.keycode == KEY_ESCAPE:
		_apply(_waiting_key, "")
		return true
	var trigger := Shortcuts.trigger_from_event(kev)
	if trigger != "":
		_apply(_waiting_key, trigger)
	return true

func _apply(key: String, trigger: Variant) -> void:
	var err := Shortcuts.save_override(key, trigger)
	if err != OK:
		_message = "Could not write %s: %s" % [Shortcuts.overrides_path(), error_string(err)]
	_show_app_shortcuts()

## Une application qui s'ouvre ou se ferme pendant que la page est affichée.
func _process(delta: float) -> void:
	if menu == null or not menu.visible or menu._current_view != "app_shortcuts" or is_capturing():
		return
	_poll += delta
	if _poll < REFRESH_SEC:
		return
	_poll = 0.0
	if Shortcuts.list_shortcuts() != _shown:
		_show_app_shortcuts()

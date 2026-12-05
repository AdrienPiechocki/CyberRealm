extends Control
## Aide contextuelle pour débuter : un encart en bas à droite dit quels raccourcis servent MAINTENANT (fenêtre visée,
## déplacement, mode focus, vol…), avec les binds réellement configurés, clavier/souris ou manette selon le dernier
## périphérique utilisé. Désactivable (menu pause → General, réglage « context_hints »).
##
## Une aide liée à ce que le joueur vise reste affichée ; les autres s'effacent après quelques secondes et ne
## reviennent qu'après REPEAT_DELAY, pour ne pas couvrir l'écran en permanence.
## Nœud enfant du CanvasLayer UI du joueur (donc masqué par toggle_ui), créé par wayland_room.

const SHOW_TIME := 12.0       # s : durée d'une aide non persistante
const REPEAT_DELAY := 180.0   # s : délai avant de la remontrer
const POLL := 0.15            # s : cadence de lecture du contexte (raycast)
const SETTLE := 0.3           # s : le viseur qui balaie une fenêtre n'ouvre pas l'encart
const FADE := 0.25
const MARGIN := 20.0
const ChatBox := preload("res://scripts/ui/chat_box.gd")

## Dispositions où une lettre n'est pas à sa position QWERTY (touche physique -> lettre gravée). Sert seulement
## quand le serveur d'affichage ne sait pas le dire (session kms).
const AZERTY := {KEY_Q: KEY_A, KEY_W: KEY_Z, KEY_A: KEY_Q, KEY_Z: KEY_W, KEY_SEMICOLON: KEY_M, KEY_M: KEY_COMMA}
const QWERTZ := {KEY_Y: KEY_Z, KEY_Z: KEY_Y}

var context_provider := Callable()  # () -> Dictionary, voir hints_for() ; {} = rien à afficher
var enabled_provider := Callable()  # () -> bool
var label_provider := Callable()    # (action: String, pad: bool) -> String ("" = pas de bind)
var layers: Node = null             # layer_surfaces.gd : barres à éviter

var _using_pad := false
var _panel: PanelContainer = null
var _title: Label = null
var _grid: GridContainer = null
var _poll := 0.0
var _candidate := ""
var _candidate_time := 0.0
var _shown_id := ""
var _shown_time := 0.0
var _expired := {}                  # id -> instant (s) où l'aide s'est effacée d'elle-même
var _clock := 0.0
var _hint := {}
var _content := ""

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS # le menu pause gèle l'arbre : l'encart doit pouvoir se cacher
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	z_index = 2200 # au-dessus de la fenêtre du mode focus et de ses popups
	_panel = PanelContainer.new()
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.modulate.a = 0.0
	_panel.visible = false
	add_child(_panel)
	var v := VBoxContainer.new()
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_theme_constant_override("separation", 6)
	_panel.add_child(v)
	_title = Label.new()
	v.add_child(_title)
	_grid = GridContainer.new()
	_grid.columns = 2
	_grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_grid.add_theme_constant_override("h_separation", 14)
	_grid.add_theme_constant_override("v_separation", 3)
	v.add_child(_grid)
	var footer := Label.new()
	footer.name = "Footer"
	footer.text = "Turn these hints off in Pause menu → General"
	footer.add_theme_font_size_override("font_size", 11)
	footer.modulate.a = 0.55
	v.add_child(footer)
	UITheme.stylesheet_reloaded.connect(_apply_theme)
	_apply_theme()

func _input(event: InputEvent) -> void:
	_using_pad = pad_after(_using_pad, event)

## Dernier périphérique utilisé : manette (true) ou clavier/souris (false). La dérive d'un stick est ignorée.
static func pad_after(pad: bool, event: InputEvent) -> bool:
	if event is InputEventJoypadButton:
		return true
	if event is InputEventJoypadMotion:
		return true if absf(event.axis_value) > 0.5 else pad
	if event is InputEventKey or event is InputEventMouseButton:
		return false
	return pad

func _process(delta: float) -> void:
	_clock += delta
	_poll -= delta
	if _poll <= 0.0:
		_poll = POLL
		_refresh()
	advance(delta)
	var shown := is_showing()
	_panel.modulate.a = move_toward(_panel.modulate.a, 1.0 if shown else 0.0, delta / FADE)
	_panel.visible = _panel.modulate.a > 0.0
	if _panel.visible:
		_layout()

func _refresh() -> void:
	var ctx: Dictionary = {}
	if (not enabled_provider.is_valid() or bool(enabled_provider.call())) and context_provider.is_valid():
		ctx = context_provider.call()
	if ctx.is_empty():
		# Menu ouvert, saisie, option décochée… : disparition immédiate, sans consommer la durée d'affichage.
		_hint = {}
		_candidate = ""
		_shown_id = ""
		_panel.modulate.a = 0.0
		return
	ctx["pad"] = _using_pad
	propose(hints_for(ctx, label_provider))

## Aide correspondant au contexte courant : affichée une fois stable pendant SETTLE.
func propose(hint: Dictionary) -> void:
	var id := String(hint.get("id", ""))
	if id != _candidate:
		_candidate = id
		_candidate_time = 0.0
	_hint = hint

func advance(delta: float) -> void:
	if _candidate == "" or _hint.is_empty():
		_shown_id = ""
		return
	_candidate_time += delta
	if _candidate_time < SETTLE:
		return
	if _shown_id != _candidate:
		_shown_id = _candidate
		_shown_time = 0.0
	_render()
	if bool(_hint.get("persistent", false)):
		return
	if _expired.has(_shown_id):
		if _clock - float(_expired[_shown_id]) < REPEAT_DELAY:
			return
		_expired.erase(_shown_id)
		_shown_time = 0.0
	_shown_time += delta
	if _shown_time >= SHOW_TIME:
		_expired[_shown_id] = _clock

func is_showing() -> bool:
	if _shown_id == "" or _shown_id != _candidate or (_hint.get("rows", []) as Array).is_empty():
		return false
	return bool(_hint.get("persistent", false)) or not _expired.has(_shown_id) \
		or _clock - float(_expired[_shown_id]) >= REPEAT_DELAY

## L'aide désactivée puis réactivée repart de zéro.
func reset() -> void:
	_expired.clear()
	_shown_id = ""
	_candidate = ""

# ── Contenu ─────────────────────────────────────────────────────────

## ctx : mode ("explore", "window", "remote_window", "moving", "resizing", "focus", "interact", "pointer",
## "annotate", "freecam", "fly", "zoom"), pad, et selon le mode : session, shared, private, pinned, has_pin,
## has_windows, grouped, orbiting, screens, remote, inhibited, custom (lignes [touche, texte]).
## label : (action, pad) -> String. Une ligne dont aucune action n'a de bind est omise.
## Renvoie {id, title, persistent, rows: [[touches, texte]]}.
static func hints_for(ctx: Dictionary, label: Callable) -> Dictionary:
	var mode := String(ctx.get("mode", "explore"))
	var pad := bool(ctx.get("pad", false))
	var session := bool(ctx.get("session", false))
	var rows: Array = []
	var add := func(actions: Variant, text: String) -> void:
		var names: Array = actions if actions is Array else [actions]
		var keys: PackedStringArray = []
		for a in names:
			var t := String(label.call(String(a), pad))
			if t != "" and not keys.has(t):
				keys.append(t)
		if not keys.is_empty():
			rows.append([" / ".join(keys), text])
	var move := func(text: String) -> void:
		if pad:
			rows.append(["Left Stick", text])
		else:
			add.call(["forward", "left", "back", "right"], text)
	var title := ""
	var persistent := false
	match mode:
		"window":
			title = "Window"
			persistent = true
			add.call("left_click", "Click in the app (drag an edge to resize)")
			add.call("interact_mode", "Type in this window")
			add.call("focus_window", "Show it full screen")
			add.call("grab", "Hold to move it")
			if ctx.get("grouped", false):
				add.call("grab_group", "Hold to move the whole group")
			add.call("pin_window", "Unpin" if ctx.get("pinned", false) else "Pin it as picture-in-picture")
			add.call("hide_window", "Hide / show")
			add.call("orbit_window", "Stop following me" if ctx.get("orbiting", false) else "Make it follow me")
			if session:
				add.call("share_window", "Stop sharing" if ctx.get("shared", false) else "Share with other players")
			add.call("private_window", "Show in screen capture" if ctx.get("private", false) else "Black out in screen capture")
			if ctx.get("screens", false):
				add.call("send_to_screen", "Send to a secondary screen")
			add.call("annotate", "Draw on it")
			add.call("kill_window", "Close it")
			if pad:
				add.call("radial_menu", "All window actions")
		"remote_window":
			title = "Another player's window"
			persistent = true
			if ctx.get("shared", false):
				add.call("focus_window", "Watch it full screen")
				add.call("pin_window", "Unpin" if ctx.get("pinned", false) else "Pin it as picture-in-picture")
				add.call("request_control", "Ask for control")
				add.call("annotate", "Draw on it")
				if pad:
					add.call("radial_menu", "All window actions")
			else:
				title = "Window not shared by its owner"
				rows.append(["—", "Ask them to share it"])
		"moving":
			title = "Moving a window"
			persistent = true
			add.call(["scroll_up", "scroll_down"], "Push away / pull closer (rotate when snapped)")
			add.call("grab", "Release to drop it")
			if pad:
				add.call("radial_menu", "Drop it from the menu")
		"resizing":
			title = "Resizing a window"
			persistent = true
			add.call("left_click", "Release to finish")
		"focus":
			title = "Focus mode"
			if ctx.get("inhibited", false):
				title = "This app captures your shortcuts"
				add.call("release_shortcuts", "Give them back to the game")
			else:
				add.call("focus_window", "Back to the room")
				if ctx.get("remote", false):
					add.call("request_control", "Ask for control")
				else:
					add.call("kill_window", "Close this window")
					if session:
						add.call("share_window", "Share / stop sharing")
					add.call("private_window", "Black out in screen capture")
				add.call("annotate", "Draw on it")
				add.call("screenshot", "Capture an area")
				if ctx.get("has_pin", false):
					add.call("pin_zoom", "Zoom the pinned window")
				if pad:
					add.call("radial_menu", "Focus menu")
		"interact":
			title = "Keyboard goes to the window"
			add.call("interact_mode", "Back to moving around")
		"pointer":
			title = "Pointer on the desktop overlays"
			add.call("layer_interact", "Back to the game")
		"annotate":
			title = "Drawing mode"
			add.call("left_click", "Draw")
			add.call("annotate", "Stop drawing")
		"zoom":
			title = "Picture-in-picture zoom"
			persistent = true
			add.call(["scroll_up", "scroll_down"], "Zoom in / out")
			add.call("pin_zoom", "Leave zoom")
		"freecam":
			title = "Free camera"
			move.call("Move the camera")
			add.call("screenshot", "Take a screenshot")
			add.call("freecam", "Back to your character")
		"fly":
			title = "Fly mode"
			add.call("jump", "Go up")
			add.call("fly_down", "Go down")
			add.call("fly", "Land")
		_:
			title = "Getting around"
			move.call("Move")
			add.call("jump", "Jump")
			if pad:
				add.call("radial_menu", "Quick actions")
			add.call("window_menu", "List your windows")
			add.call("layer_interact", "Use the desktop bars and overlays")
			for row in ctx.get("custom", []):
				if not pad:
					rows.append(row)
			if ctx.get("has_windows", false):
				rows.append(["Aim", "Look at a window to see what you can do with it"])
			if session:
				add.call("chat", "Chat")
			add.call("toggle_tps", "Third-person view")
			add.call("fly", "Fly")
			add.call("screenshot", "Screenshot")
			add.call("pause_menu", "Settings, keybinds and tutorial")
	# L'aide change avec le périphérique, mais l'identifiant reste celui de la situation.
	return {"id": mode, "title": title, "persistent": persistent, "rows": rows}

## Lettre à afficher pour un bind clavier : la disposition de l'utilisateur, pas la position QWERTY.
static func logical_key(physical: int, display_name: String, layout: String, variant: String) -> int:
	if physical & KEY_SPECIAL:
		return physical
	if not display_name in ["kms", "headless"]:
		var code := DisplayServer.keyboard_get_keycode_from_physical(physical)
		return code if code != KEY_NONE else physical
	if layout in ["fr", "be"] and not variant in ["bepo", "bepo_afnor"]:
		return int(AZERTY.get(physical, physical))
	if layout in ["de", "ch"] and variant != "neo":
		return int(QWERTZ.get(physical, physical))
	return physical

# ── Affichage ───────────────────────────────────────────────────────

func _render() -> void:
	var content := str(_hint)
	if content == _content:
		return
	_content = content
	_title.text = String(_hint.get("title", ""))
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()
	for row in _hint.get("rows", []):
		var key := Label.new()
		key.text = String(row[0])
		key.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		_grid.add_child(key)
		var text := Label.new()
		text.text = String(row[1])
		_grid.add_child(text)
	_apply_theme()

## En bas à droite, au-dessus des barres (layer surfaces) ancrées en bas.
func _layout() -> void:
	var vp := get_viewport_rect().size
	var rects: Array = []
	if layers != null and is_instance_valid(layers):
		for id in layers.layer_rects:
			var e: Dictionary = layers.layer_rects[id]
			var r: Control = e.get("rect")
			if r != null and is_instance_valid(r) and r.visible:
				rects.append({"rect": Rect2(r.position, r.size), "layer": int(e.get("layer", 0)), "anchor": int(e.get("anchor", 0))})
	var bottom := ChatBox.reserved_margins(rects, vp, vp.x).y
	_panel.size = _panel.get_combined_minimum_size()
	_panel.position = Vector2(vp.x - MARGIN - _panel.size.x, vp.y - MARGIN - bottom - _panel.size.y)

func _apply_theme() -> void:
	if _panel == null:
		return
	var sb := StyleBoxFlat.new()
	sb.bg_color = UITheme.get_color("hints", "background-color", Color(0.05, 0.06, 0.09, 0.82))
	sb.set_corner_radius_all(8)
	sb.set_content_margin_all(12)
	_panel.add_theme_stylebox_override("panel", sb)
	var fs := int(UITheme.get_number("hints", "font-size", 14.0))
	var col := UITheme.get_color("hints", "color", Color(0.92, 0.94, 1.0))
	var key_col := UITheme.get_color("hints", "key-color", Color(0.96, 0.78, 0.42))
	_title.add_theme_font_size_override("font_size", fs + 2)
	_title.add_theme_color_override("font_color", col)
	var i := 0
	for c in _grid.get_children():
		var lab := c as Label
		lab.add_theme_font_size_override("font_size", fs)
		lab.add_theme_color_override("font_color", key_col if i % 2 == 0 else col)
		i += 1

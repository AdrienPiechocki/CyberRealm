extends Node
## Écrans secondaires de la session KMS : sur chaque écran autre que celui du
## jeu, une fenêtre Godot native plein écran qui affiche le fond d'écran (layer
## wlr « background », ex. DankMaterialShell, swaybg) et par-dessus 1 à 4
## fenêtres choisies dans le menu pause > Graphics > Display, avec leurs menus
## (popups). La souris y passe par les bords de la disposition des écrans et pilote
## ces fenêtres (secondary_pointer.gd) ; les fenêtres Godot elles-mêmes ne
## reçoivent aucune entrée (tout passe par l'écran du jeu).
##
## Le driver `kms` crée une surface sur l'écran visé par Window.current_screen
## (force_native). Les fenêtres restent ouvertes toute la partie, même sans
## contenu : Mesa ne laisse pas revenir sur un écran dont la swapchain a été
## détruite (compositors/godot-patches/kms-display-driver.md).
##
## Branchement à chaud : le driver ajoute un écran branché en cours de partie à
## la fin de CYBERREALM_KMS_SCREENS (les index ne bougent pas) et liste les
## écrans débranchés dans CYBERREALM_KMS_SCREENS_OFF. Relu chaque seconde : un
## écran nouveau reçoit sa fenêtre ; un écran débranché garde la sienne (le
## driver n'y présente plus rien) et la retrouve à son retour.
##
## Session verrouillée (ext-session-lock-v1) : chaque écran secondaire affiche
## l'image du lockscreen par-dessus tout. Les outputs des écrans secondaires
## sont cachés aux clients (filtre de globals, sauf portail) : le lockscreen ne
## crée qu'une surface, celle de l'écran du jeu, reprise ici sur chaque écran.
##
## Écran d'un autre GPU (machine hybride : jeu rendu par l'iGPU, DP-1 branché
## sur le dGPU) : pas de fenêtre native possible. Le même contenu est rendu dans
## un SubViewport seul, relu à la fréquence de l'écran et envoyé au compositeur
## (kms_foreign_present), qui le copie dans un buffer de l'autre GPU. Liste
## publiée par le driver dans CYBERREALM_KMS_FOREIGN_SCREENS.
##
## Créé et configuré par wayland_room.gd (setup), réglages via apply().

const Config := preload("res://scripts/secondary_screen_config.gd")
const XcursorTheme := preload("res://scripts/xcursor_theme.gd")
const KmsCursor := preload("res://scripts/kms_cursor.gd")
const LAYER_BACKGROUND := 0
const Titlebar := preload("res://scripts/windows/focus/titlebar.gd")
const Decorations := preload("res://scripts/ui/window_decorations.gd")
const WindowLayouts := preload("res://scripts/main/window_layouts.gd")
# Décalage entre fenêtres flottantes ouvertes l'une après l'autre au centre (px).
const FLOAT_CASCADE := 32.0

# Contenu des fenêtres : recadré sur la géométrie du client par l'AtlasTexture.
# Les fenêtres jugées opaques (comme en mode focus) perdent l'alpha résiduel de
# leurs UI semi-transparentes ; les translucides (terminal) laissent voir le fond.
const WINDOW_SHADER_CODE = """
shader_type canvas_item;
uniform bool opaque_mode = true;

void fragment() {
	vec4 tex = texture(TEXTURE, UV);
	vec3 rgb = tex.a > 0.01 ? tex.rgb / max(tex.a, 0.001) : tex.rgb;
	COLOR = vec4(rgb, opaque_mode ? 1.0 : tex.a);
}
"""

var compositor
var privacy: Node = null # capture_privacy.gd : fenêtres privées noircies dans la capture
var win3d: Node3D
var focus: Node3D # focus_mode.gd : une fenêtre en mode focus n'est pas redimensionnée

# Les fenêtres affichées prennent la taille exacte de leur case (pixels 1:1).
# id -> {target: Vector2i (case), original: Vector2i, asked_ms: int,
#        requested: Vector2i (taille demandée), min_seen: Vector2i (minimum constaté)}
var _sizes: Dictionary = {}
# Délai avant de redemander la taille à un client qui ne l'a pas prise.
const RESIZE_RETRY_MS := 1000

# Un écran : {name, index, window: Window, viewport: SubViewport (contenu droit),
# view: TextureRect (le contenu tourné selon orientation), wallpaper: TextureRect, slots: Control,
# setting: {layout, windows}, rects: [TextureRect], ids: [window id ou -1]}
var _screens: Array = []
var _settings: Dictionary = {}
# Fonds d'écran (layer background) : id -> {texture, width, height}, dans l'ordre de map.
var _backgrounds: Dictionary = {}
# Fenêtres ouvertes : id -> {id, app_id, title}, dans l'ordre d'ouverture.
var _open: Dictionary = {}
var _window_shader: Shader
var _refresh_queued := false
var _capture_started := false
# Outputs de capture par nom d'écran : gardés quand un écran change de rôle
# (écran du jeu <-> secondaire), repris s'il redevient secondaire.
var _capture_outputs: Dictionary = {}
var _screens_env := "" # CYBERREALM_KMS_SCREENS + _OFF au dernier passage
# Lockscreen : état et dernière image (reprise par un écran branché pendant le verrouillage).
var _locked := false
var _lock_texture: Texture2D = null
var _lock_size := Vector2i.ZERO
## Fenêtres flottantes (pile du mode focus) : glissées hors de la pile, ou ouvertes
## pendant que le pointeur est sur cet écran. Au-dessus des cases, sous leur barre de
## titre ; rien n'est enregistré. id -> {screen, anchor (milieu du haut de la barre,
## px logiques ; null : à centrer), fitted}
var _floats: Dictionary = {}
var _float_order: Array = [] # ids, la dernière dessus
# Débordements : fenêtres de la pile du focus qui sortent de l'écran du jeu
# (focus_mode.overflow_windows), et fenêtres flottantes qui débordent sur lui
# (dessinées dans son UI, en mode focus). _game_place : id -> rectangles en px de cet écran.
var _guests: Array = []
var _guests_active := false
var _game_layer: Control = null
var _game_nodes: Dictionary = {}
var _game_place: Dictionary = {}
const GAME_LAYER_Z := 2090 # au-dessus des fenêtres du focus, sous l'icône de glisser
# Icône du drag-and-drop en cours (null : aucun), dessinée sous le pointeur.
var _drag_texture: Texture2D = null
const SCREEN_POLL_S := 1.0

## Noms des écrans dans l'ordre des index du DisplayServer (publiés par le
## driver kms) ; [] hors session KMS.
static func screen_names() -> PackedStringArray:
	if DisplayServer.get_name() != "kms":
		return PackedStringArray()
	var env := OS.get_environment("CYBERREALM_KMS_SCREENS")
	return env.split(",", false) if env != "" else PackedStringArray()

## Écrans débranchés en cours de partie (ils gardent leur index).
static func disconnected_names() -> PackedStringArray:
	var env := OS.get_environment("CYBERREALM_KMS_SCREENS_OFF")
	return env.split(",", false) if env != "" else PackedStringArray()

## Noms des écrans secondaires branchés (index >= 1).
static func secondary_names() -> PackedStringArray:
	var names := screen_names()
	var off := disconnected_names()
	var out := PackedStringArray()
	for i in range(1, mini(names.size(), DisplayServer.get_screen_count())):
		if not off.has(names[i]):
			out.append(names[i])
	return out

## Écrans d'un autre GPU branchés : {nom: taille physique du mode}. Rempli par
## _sync_screens (le compositeur choisit le mode).
static var _foreign: Dictionary = {}

static func foreign_names() -> PackedStringArray:
	return PackedStringArray(_foreign.keys())

## Écrans secondaires affichables, même GPU puis autre GPU (menu Display).
static func displayed_names() -> PackedStringArray:
	var out := secondary_names()
	for n in foreign_names():
		if not out.has(n):
			out.append(n)
	return out

## Taille physique d'un écran secondaire (mode en cours).
static func physical_size(screen_name: String) -> Vector2i:
	if _foreign.has(screen_name):
		return _foreign[screen_name]
	return DisplayServer.screen_get_size(screen_index(screen_name))

## Index DisplayServer d'un écran, -1 s'il est inconnu.
static func screen_index(screen_name: String) -> int:
	var i := screen_names().find(screen_name)
	return i if i < DisplayServer.get_screen_count() else -1

func setup(compositor_ref, win3d_ref: Node3D, focus_ref: Node3D, settings: Dictionary) -> void:
	compositor = compositor_ref
	win3d = win3d_ref
	focus = focus_ref
	_settings = settings
	_window_shader = Shader.new()
	_window_shader.code = WINDOW_SHADER_CODE
	if DisplayServer.get_name() != "kms":
		return
	# Avant la création des fenêtres : le driver lit le mode à la création de la surface.
	_publish_modes()
	_sync_screens()
	# Écran branché ou débranché en cours de partie.
	var timer := Timer.new()
	timer.wait_time = SCREEN_POLL_S
	timer.process_callback = Timer.TIMER_PROCESS_IDLE
	timer.process_mode = Node.PROCESS_MODE_ALWAYS # aussi menu pause ouvert
	timer.timeout.connect(_sync_screens)
	add_child(timer)
	timer.start()
	compositor.window_mapped.connect(_on_window_mapped)
	compositor.window_unmapped.connect(_on_window_unmapped)
	compositor.window_title_changed.connect(_on_window_title_changed)
	compositor.window_texture_updated.connect(_on_window_texture_updated)
	compositor.layer_surface_mapped.connect(_on_layer_mapped)
	compositor.layer_surface_unmapped.connect(_on_layer_unmapped)
	compositor.layer_surface_texture_updated.connect(_on_layer_texture_updated)
	compositor.popup_mapped.connect(_on_popup_mapped)
	compositor.popup_unmapped.connect(_on_popup_unmapped)
	compositor.popup_texture_updated.connect(_on_popup_texture_updated)
	compositor.drag_icon_updated.connect(_on_drag_icon_updated)
	compositor.drag_icon_removed.connect(_on_drag_icon_removed)
	if compositor.has_signal("session_lock_locked"):
		compositor.session_lock_locked.connect(_on_session_lock_locked)
		compositor.session_lock_unlocked.connect(_on_session_lock_unlocked)
		compositor.session_lock_surface_texture_updated.connect(_on_session_lock_texture_updated)
	_queue_refresh()

## Crée les fenêtres des écrans apparus, suspend celles des écrans débranchés.
func _sync_screens() -> void:
	var env := OS.get_environment("CYBERREALM_KMS_SCREENS") + "|" + OS.get_environment("CYBERREALM_KMS_SCREENS_OFF") \
		+ "|" + OS.get_environment("CYBERREALM_KMS_FOREIGN_SCREENS") + "|" + OS.get_environment("CYBERREALM_KMS_SCREEN_MODES")
	if env == _screens_env:
		return
	_screens_env = env
	var names := screen_names()
	var off := disconnected_names()
	# Changement d'écran du jeu : la fenêtre secondaire garde son index mais s'affiche
	# maintenant sur l'ancien écran du jeu, sous un autre nom.
	for scr in _screens:
		var idx: int = scr["index"]
		if idx >= 0 and idx < names.size() and names[idx] != scr["name"]:
			_rename_screen(scr, names[idx])
	var known := {}
	for scr in _screens:
		known[scr["name"]] = scr
	var added := false
	for i in range(1, mini(names.size(), DisplayServer.get_screen_count())):
		if known.has(names[i]) or off.has(names[i]):
			continue
		var scr := _create_screen(i, names[i])
		if scr.is_empty():
			continue
		added = true
		if _capture_started:
			_add_capture_output(scr)
	# Écrans d'un autre GPU (mode choisi par le compositeur).
	var foreign := {}
	if compositor.has_method("kms_foreign_screens"):
		for f in compositor.kms_foreign_screens():
			foreign[String(f["name"])] = f
	_foreign.clear()
	for n in foreign:
		_foreign[n] = Vector2i(int(foreign[n]["width"]), int(foreign[n]["height"]))
	for n in foreign:
		if known.has(n):
			continue
		var scr := _create_screen(-1, n, foreign[n])
		if scr.is_empty():
			continue
		added = true
		if _capture_started:
			_add_capture_output(scr)
	for scr in _screens:
		if scr.get("foreign", false):
			var f: Dictionary = foreign.get(scr["name"], {})
			if not f.is_empty():
				_set_foreign_mode(scr, f)
			_set_connected(scr, not f.is_empty())
		else:
			_set_connected(scr, not off.has(scr["name"]))
	# Le compositeur ne capture le fond d'écran que si quelqu'un l'affiche.
	if added and compositor and compositor.has_method("set_background_layer_capture"):
		compositor.set_background_layer_capture(true)
	_queue_refresh()

func _rename_screen(scr: Dictionary, screen_name: String) -> void:
	print("secondary_screens: l'écran %d passe de %s à %s" % [scr["index"], scr["name"], screen_name])
	scr["name"] = screen_name
	var w: Window = scr["window"]
	w.title = "CyberRealm %s" % screen_name
	scr["setting"] = {} # réglages de cet écran-là, repris par _refresh
	scr["ids"] = []
	if _capture_started:
		_add_capture_output(scr)

# Écran débranché : son contenu n'est plus rendu ni capturé (le driver ne
# présente plus rien) ; rebranché : la fenêtre reprend, à la taille du nouvel écran.
func _set_connected(scr: Dictionary, connected: bool) -> void:
	if bool(scr.get("connected", true)) == connected:
		return
	scr["connected"] = connected
	if not connected:
		for id in _float_order.duplicate():
			if _floats[id]["screen"] == scr["name"]:
				unfloat(id)
	var vp: SubViewport = scr["viewport"]
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if connected else SubViewport.UPDATE_DISABLED
	print("secondary_screens: écran %s %s" % [scr["name"], "rebranché" if connected else "débranché"])

## Partage d'écran : un output du compositeur par écran secondaire, que le
## sélecteur de capture propose (« screen:SCREEN-DP-1 »). Après start_headless.
func start_capture_outputs() -> void:
	if not compositor or not compositor.has_method("add_screen_output"):
		return
	_capture_started = true
	for scr in _screens:
		_add_capture_output(scr)
	process_mode = Node.PROCESS_MODE_ALWAYS # la capture continue menu pause ouvert

func _add_capture_output(scr: Dictionary) -> void:
	var screen_name: String = scr["name"]
	if not _capture_outputs.has(screen_name):
		var size := _logical_size(scr)
		_capture_outputs[screen_name] = compositor.add_screen_output(screen_name, size.x, size.y)
	scr["output"] = _capture_outputs[screen_name]

## Cibles du sélecteur de capture : [{label, choice}].
func get_capture_targets() -> Array:
	var out := []
	for scr in _screens:
		if int(scr["output"]) >= 0 and scr.get("connected", true):
			out.append({"label": "SCREEN %s" % scr["name"],
				"choice": "screen:" + String(compositor.get_screen_output_name(scr["output"]))})
	return out

## Nouveaux réglages (clé secondary_screens de settings.json).
func apply(settings: Dictionary) -> void:
	_settings = settings
	if DisplayServer.get_name() == "kms":
		_publish_modes()
	_queue_refresh()

# Résolution des écrans secondaires : le driver applique à chaud tout changement
# de CYBERREALM_KMS_SCREEN_MODES (taille de la fenêtre mise à jour par rect_changed).
func _publish_modes() -> void:
	OS.set_environment("CYBERREALM_KMS_SCREEN_MODES", Config.modes_env(_settings))

func _create_screen(index: int, screen_name: String, foreign: Dictionary = {}) -> Dictionary:
	if not foreign.is_empty():
		return _create_foreign_screen(screen_name, foreign)
	var w := Window.new()
	w.name = "Screen_%s" % screen_name.validate_node_name()
	w.title = "CyberRealm %s" % screen_name
	# Une Window neuve est visible : force_native n'est accepté que cachée.
	w.visible = false
	w.force_native = true
	w.borderless = true
	w.unfocusable = true
	w.gui_disable_input = true
	w.current_screen = index
	w.initial_position = Window.WINDOW_INITIAL_POSITION_CENTER_OTHER_SCREEN
	w.size = DisplayServer.screen_get_size(index)

	# Contenu droit (taille logique) dans un SubViewport, affiché tourné selon
	# l'orientation de l'écran : la disposition, la taille des fenêtres et la
	# capture d'écran restent dans le sens de lecture.
	var vp := SubViewport.new()
	vp.size = w.size
	w.add_child(vp)
	var view := TextureRect.new()
	view.texture = vp.get_texture()
	view.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	view.stretch_mode = TextureRect.STRETCH_SCALE
	view.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST # quarts de tour : pixels 1:1
	view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	view.size = Vector2(w.size)
	w.add_child(view)
	var scr := _build_content(screen_name, index, vp)

	add_child(w)
	w.visible = true
	if w.get_window_id() == DisplayServer.INVALID_WINDOW_ID:
		# Jamais intégrée à la fenêtre du jeu : elle la recouvrirait.
		push_warning("secondary_screens: pas de fenêtre native sur l'écran %s" % screen_name)
		w.queue_free()
		return {}
	scr["window"] = w
	scr["view"] = view
	w.size_changed.connect(func(): _apply_orientation(scr))
	_screens.append(scr)
	_update_lock(scr)
	return scr

# Écran d'un autre GPU : le SubViewport seul (pas de fenêtre native), relu et
# envoyé au compositeur par _process.
func _create_foreign_screen(screen_name: String, info: Dictionary) -> Dictionary:
	var vp := SubViewport.new()
	vp.name = "Screen_%s" % screen_name.validate_node_name()
	vp.size = Vector2i(int(info["width"]), int(info["height"]))
	add_child(vp)
	var scr := _build_content(screen_name, -1, vp)
	scr["foreign"] = true
	scr["size"] = vp.size
	scr["foreign_interval_us"] = _frame_interval_us(float(info.get("refresh", 60.0)))
	print("secondary_screens: écran %s sur un autre GPU (%dx%d)" % [screen_name, vp.size.x, vp.size.y])
	_screens.append(scr)
	_update_lock(scr)
	_apply_orientation(scr)
	return scr

static func _frame_interval_us(hz: float) -> int:
	return int(1_000_000.0 / clampf(hz if hz > 0.0 else 60.0, 10.0, 240.0))

# Mode de l'écran étranger changé (menu Display) : nouvelle taille, nouvelle cadence.
func _set_foreign_mode(scr: Dictionary, info: Dictionary) -> void:
	var size := Vector2i(int(info["width"]), int(info["height"]))
	scr["foreign_interval_us"] = _frame_interval_us(float(info.get("refresh", 60.0)))
	if size != scr["size"]:
		scr["size"] = size
		_apply_orientation(scr)

# Contenu d'un écran secondaire, dans son SubViewport (taille logique).
func _build_content(screen_name: String, index: int, vp: SubViewport) -> Dictionary:
	vp.disable_3d = true
	vp.gui_disable_input = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS

	var bg := ColorRect.new()
	bg.color = Color.BLACK
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vp.add_child(bg)

	var wallpaper := TextureRect.new()
	wallpaper.set_anchors_preset(Control.PRESET_FULL_RECT)
	wallpaper.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	wallpaper.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	wallpaper.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vp.add_child(wallpaper)

	var slots := Control.new()
	slots.set_anchors_preset(Control.PRESET_FULL_RECT)
	slots.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vp.add_child(slots)

	var floats := Control.new()
	floats.set_anchors_preset(Control.PRESET_FULL_RECT)
	floats.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vp.add_child(floats)

	# Menus (popups) des fenêtres affichées, puis le pointeur (secondary_pointer.gd).
	var popups := Control.new()
	popups.set_anchors_preset(Control.PRESET_FULL_RECT)
	popups.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vp.add_child(popups)
	var drag_icon := TextureRect.new()
	drag_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	drag_icon.z_index = 99 # sous le curseur
	drag_icon.visible = false
	vp.add_child(drag_icon)
	var cursor := CursorView.new()
	cursor.visible = false
	vp.add_child(cursor)

	# Lockscreen, au-dessus des fenêtres : fond noir (rien ne transparaît d'un
	# lockscreen translucide) puis l'image, recadrée et étirée à l'écran.
	var lock := ColorRect.new()
	lock.color = Color.BLACK
	lock.set_anchors_preset(Control.PRESET_FULL_RECT)
	lock.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lock.visible = false
	var lock_image := TextureRect.new()
	lock_image.set_anchors_preset(Control.PRESET_FULL_RECT)
	lock_image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	lock_image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	lock_image.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lock.add_child(lock_image)
	vp.add_child(lock)

	return {"name": screen_name, "index": index, "window": null, "viewport": vp, "view": null,
		"orientation": 0, "wallpaper": wallpaper, "slots": slots, "setting": {}, "rects": [],
		"ids": [], "output": -1, "connected": true, "lock": lock, "lock_image": lock_image,
		"popups": popups, "popup_rects": {}, "popup_place": {}, "cursor": cursor, "drag_icon": drag_icon,
		"floats": floats, "float_nodes": {}, "float_place": {}}

# Taille du contenu droit : celle de l'écran, largeur et hauteur échangées en portrait.
func _logical_size(scr: Dictionary) -> Vector2i:
	return Config.oriented_size(_physical_size(scr), int(scr["orientation"]))

func _physical_size(scr: Dictionary) -> Vector2i:
	return Vector2i(scr["size"]) if scr.get("foreign", false) else Vector2i(scr["window"].size)

func _apply_orientation(scr: Dictionary) -> void:
	var logical := _logical_size(scr)
	var vp: SubViewport = scr["viewport"]
	vp.size = logical
	if scr.get("foreign", false):
		_layout_screen(scr) # tourné par le compositeur
		return
	var w: Window = scr["window"]
	var view: TextureRect = scr["view"]
	var t := Config.orientation_transform(Vector2(w.size), int(scr["orientation"]))
	view.size = Vector2(logical)
	view.rotation = t["rotation"]
	view.position = t["position"]
	_layout_screen(scr)

func _queue_refresh() -> void:
	if _refresh_queued:
		return
	_refresh_queued = true
	_refresh.call_deferred()

# Recalcule disposition et correspondances, met à jour les textures et la
# priorité de capture (une fenêtre affichée ici doit être recapturée à pleine cadence).
func _refresh() -> void:
	_refresh_queued = false
	var open := _open_windows()
	var priority := PackedInt32Array()
	var targets := {} # id -> taille de sa case
	for scr in _screens:
		var setting := Config.screen_setting(_settings, scr["name"])
		if int(setting["orientation"]) != int(scr["orientation"]):
			scr["orientation"] = setting["orientation"]
			_apply_orientation(scr)
		if setting != scr["setting"]:
			scr["setting"] = setting
			_rebuild_slots(scr)
		scr["match"] = Config.rematch(scr.get("match", {}), setting["windows"], open)
		scr["ids"] = scr["match"]["ids"]
		var cells := Config.setting_cells(setting, Vector2(_logical_size(scr)))
		for i in scr["rects"].size():
			var id: int = scr["ids"][i]
			var rect: TextureRect = scr["rects"][i]
			if id < 0:
				rect.visible = false
				continue
			rect.visible = true
			priority.append(id)
			if i < cells.size():
				targets[id] = Vector2i(cells[i].size)
			var tex: Texture2D = win3d.get_window_texture(id) if win3d else null
			if tex != null:
				_set_window_texture(rect, id, tex)
	_update_wallpapers()
	for id in _float_order:
		priority.append(id)
	_layout_floats()
	_layout_popups()
	if compositor and compositor.has_method("set_screen_capture_priority_windows"):
		compositor.set_screen_capture_priority_windows(priority)
	_apply_sizes(targets)

# ── Taille des fenêtres affichées ────────────────────────────────────

func _apply_sizes(targets: Dictionary) -> void:
	# Plus affichée : elle retrouve la taille qu'elle avait avant.
	for id in _sizes.keys():
		if targets.has(id):
			continue
		if _open.has(id):
			var orig: Vector2i = _sizes[id]["original"]
			if orig.x > 0 and orig.y > 0:
				compositor.set_window_size(id, orig.x, orig.y)
		_sizes.erase(id)
	for id in targets:
		if not _sizes.has(id):
			_sizes[id] = {"target": Vector2i.ZERO, "original": _window_size(id), "asked_ms": 0,
				"requested": Vector2i.ZERO, "min_seen": Vector2i.ZERO}
		var entry: Dictionary = _sizes[id]
		if entry["target"] != targets[id]:
			entry["target"] = targets[id]
			entry["asked_ms"] = 0
			entry["requested"] = Vector2i.ZERO
		_enforce_size(id)

func _window_size(id: int) -> Vector2i:
	var geo: Dictionary = compositor.get_window_geometry(id)
	return Vector2i(int(geo.get("width", 0)), int(geo.get("height", 0)))

# Demande la taille de la case (agrandie au même ratio si le client a une taille
# minimale plus grande : l'image réduite remplit alors toujours la case), au plus
# une fois par RESIZE_RETRY_MS. Un client qui refuse sans déclarer de minimum
# (set_min_size) est pris au mot : sa taille refusée devient son minimum. Pas en
# mode focus : la fenêtre y a la taille de l'écran du jeu.
func _enforce_size(id: int) -> void:
	var entry: Dictionary = _sizes.get(id, {})
	if entry.is_empty() or not _open.has(id):
		return
	if _in_focus(id):
		# Le mode focus change la taille puis rend la sienne à la sortie : rien de
		# ce qu'on y voit ne dit quel est le minimum du client. On repart de zéro
		# à la sortie (sinon la taille plein écran, encore affichée juste après,
		# passait pour un refus et la fenêtre était agrandie).
		entry["asked_ms"] = 0
		entry["requested"] = Vector2i.ZERO
		entry["min_seen"] = Vector2i.ZERO
		return
	var cur := _window_size(id)
	var now := Time.get_ticks_msec()
	var asked := int(entry["asked_ms"])
	var requested: Vector2i = entry["requested"]
	if asked != 0 and now - asked >= RESIZE_RETRY_MS and requested != Vector2i.ZERO:
		# Demande restée sans effet : le client ne descend pas sous sa taille actuelle.
		var seen: Vector2i = entry["min_seen"]
		if cur.x > requested.x + 1:
			seen.x = maxi(seen.x, cur.x)
		if cur.y > requested.y + 1:
			seen.y = maxi(seen.y, cur.y)
		entry["min_seen"] = seen
	var declared := Vector2i.ZERO
	if compositor.has_method("get_window_min_size"):
		declared = compositor.get_window_min_size(id)
	var want := Config.request_size(entry["target"], declared.max(entry["min_seen"]))
	if (cur - want).abs().x <= 1 and (cur - want).abs().y <= 1:
		return
	if asked != 0 and want == requested and now - asked < RESIZE_RETRY_MS:
		return
	entry["asked_ms"] = now
	entry["requested"] = want
	compositor.set_window_size(id, want.x, want.y)

func _in_focus(id: int) -> bool:
	return focus != null and bool(focus.get("focus_mode")) and focus.get("focus_rects") is Dictionary \
		and focus.get("focus_rects").has(id)

# Fenêtres qu'une case peut afficher : pas celles qui flottent.
func _open_windows() -> Array:
	return _open.values().filter(func(w): return not _floats.has(w["id"]))

## Fenêtres ouvertes, pour le menu : [{id, app_id, title}].
func get_open_windows() -> Array:
	return _open.values().duplicate(true)

## Écrans branchés, pour le sélecteur du bind send_to_screen : [{name, size
## (taille logique), setting (normalisé), slots: [{id, app_id, title} ou {}]}].
func get_picker_screens() -> Array:
	var out := []
	for scr in _screens:
		if not scr.get("connected", true):
			continue
		var setting := Config.screen_setting(_settings, scr["name"])
		var ids: Array = Config.rematch(scr.get("match", {}), setting["windows"], _open_windows())["ids"]
		var slots := []
		for id in ids:
			slots.append(_open[id].duplicate() if _open.has(id) else {})
		out.append({"name": scr["name"], "size": _logical_size(scr), "setting": setting, "slots": slots})
	return out

## Cases où une fenêtre est affichée en ce moment : [[écran, case], …].
func get_window_slots(id: int) -> Array:
	var out := []
	for scr in _screens:
		var ids: Array = scr["ids"]
		for i in ids.size():
			if ids[i] == id:
				out.append([scr["name"], i])
	return out

## Une fenêtre ouverte quelconque, -1 si aucune.
func any_window_id() -> int:
	return int(_open.keys()[0]) if not _open.is_empty() else -1

## La fenêtre est-elle affichée sur un écran secondaire en ce moment ?
func is_on_screen(id: int) -> bool:
	if _floats.has(id):
		return true
	for scr in _screens:
		if (scr["ids"] as Array).has(id):
			return true
	return false

## Infos d'une fenêtre ouverte ({id, app_id, title}), {} si inconnue.
func get_window_info(id: int) -> Dictionary:
	return _open[id].duplicate() if _open.has(id) else {}

func _on_window_mapped(id: int, title: String, app_id: String) -> void:
	_open[id] = {"id": id, "app_id": app_id, "title": title}
	_queue_refresh()

func _on_window_unmapped(id: int) -> void:
	_sizes.erase(id)
	unfloat(id)
	if _open.erase(id):
		_queue_refresh()

func _on_window_title_changed(id: int, title: String) -> void:
	if _open.has(id):
		_open[id]["title"] = title
		_queue_refresh()

func _rebuild_slots(scr: Dictionary) -> void:
	for r in scr["rects"]:
		r.queue_free()
	scr["rects"] = []
	for i in scr["setting"]["windows"].size():
		var rect := TextureRect.new()
		rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		rect.visible = false
		var mat := ShaderMaterial.new()
		mat.shader = _window_shader
		rect.material = mat
		var atlas := AtlasTexture.new()
		atlas.filter_clip = true
		rect.texture = atlas
		scr["slots"].add_child(rect)
		scr["rects"].append(rect)
	_layout_screen(scr)

func _layout_screen(scr: Dictionary) -> void:
	var cells := Config.setting_cells(scr["setting"], Vector2(_logical_size(scr)))
	for i in mini(cells.size(), scr["rects"].size()):
		var rect: TextureRect = scr["rects"][i]
		rect.position = cells[i].position
		rect.size = cells[i].size

# Contenu du client seul (sans ombre CSD ni marge d'allocation de la capture).
func _set_window_texture(rect: TextureRect, id: int, tex: Texture2D) -> void:
	var atlas := rect.texture as AtlasTexture
	atlas.atlas = tex
	var region := Rect2(Vector2.ZERO, tex.get_size())
	if compositor:
		var geo: Dictionary = compositor.get_window_geometry(id)
		if int(geo.get("width", 0)) > 0 and int(geo.get("height", 0)) > 0:
			region = Rect2(geo["x"], geo["y"], geo["width"], geo["height"]).intersection(region)
	if region.has_area():
		atlas.region = region
	var mat := rect.material as ShaderMaterial
	if mat and win3d and win3d.has_method("get_window_translucent"):
		mat.set_shader_parameter("opaque_mode", win3d.get_window_translucent(id) != 1)

func _on_window_texture_updated(id: int, texture: Texture2D, _w: int, _h: int) -> void:
	if _sizes.has(id):
		_enforce_size(id)
	var shown := false
	for scr in _screens:
		var ids: Array = scr["ids"]
		for i in ids.size():
			if ids[i] == id and i < scr["rects"].size():
				_set_window_texture(scr["rects"][i], id, texture)
				shown = true
	if _floats.has(id) or _guests.any(func(g): return g["id"] == id):
		_layout_floats()
		shown = true
	if shown and not _popups.is_empty():
		_layout_popups()

# ── Popups des fenêtres affichées ────────────────────────────────────
# Menus déroulants, menus contextuels, info-bulles : dessinés au-dessus de leur
# fenêtre, à l'échelle de son image, pour qu'on puisse s'en servir depuis l'écran
# secondaire. (x, y) d'un popup : coin de sa géométrie relatif à celle de son
# parent immédiat (fenêtre ou popup), en px de surface.

var _popups: Dictionary = {} # id -> {window (racine), parent_popup, pos: Vector2, size: Vector2, texture}

func _on_popup_mapped(id: int, parent_window_id: int, parent_popup_id: int, x: int, y: int, w: int, h: int) -> void:
	var root := parent_window_id
	if parent_popup_id != -1 and _popups.has(parent_popup_id):
		root = int(_popups[parent_popup_id]["window"])
	_popups[id] = {"window": root, "parent_popup": parent_popup_id, "pos": Vector2(x, y),
		"size": Vector2(w, h), "texture": null}
	_layout_popups()

func _on_popup_unmapped(id: int) -> void:
	if not _popups.erase(id):
		return
	for scr in _screens:
		var r = scr["popup_rects"].get(id)
		if r != null and is_instance_valid(r):
			r.queue_free()
		scr["popup_rects"].erase(id)
		scr["popup_place"].erase(id)
	_layout_popups()

func _on_popup_texture_updated(id: int, texture: Texture2D, _w: int, _h: int) -> void:
	if not _popups.has(id):
		return
	_popups[id]["texture"] = texture
	_layout_popups()

## Zone où l'image d'une case est affichée et son échelle (px d'écran par px de surface).
func _window_display(rect: TextureRect) -> Array:
	var atlas := rect.texture as AtlasTexture
	var img := atlas.region.size if atlas != null and atlas.region.has_area() else rect.size
	var disp := Config.displayed_rect(Rect2(rect.position, rect.size), img)
	return [disp, disp.size / Vector2(maxf(img.x, 1.0), maxf(img.y, 1.0))]

# Place les popups des fenêtres affichées sur chaque écran (parents avant enfants : ordre de mappage).
func _layout_popups() -> void:
	for scr in _screens:
		var origins := {} # wid -> [zone affichée, échelle]
		for i in mini(scr["ids"].size(), scr["rects"].size()):
			var wid: int = scr["ids"][i]
			var rect: TextureRect = scr["rects"][i]
			if wid >= 0 and rect.visible:
				origins[wid] = _window_display(rect)
		var floating: Dictionary = scr.get("float_place", {})
		for wid in floating:
			origins[wid] = [floating[wid]["content"], floating[wid]["scale"]]
		var place: Dictionary = {}
		for pid in _popups:
			var info: Dictionary = _popups[pid]
			var r = scr["popup_rects"].get(pid)
			if not origins.has(info["window"]) or info["texture"] == null:
				if r != null and is_instance_valid(r):
					r.visible = false
				continue
			var scale: Vector2 = origins[info["window"]][1]
			var base: Vector2 = (origins[info["window"]][0] as Rect2).position
			var parent: int = info["parent_popup"]
			if parent != -1:
				if not place.has(parent):
					continue
				base = (place[parent]["rect"] as Rect2).position
			var geo: Dictionary = compositor.get_popup_geometry(pid) if compositor.has_method("get_popup_geometry") else {}
			var gsize := Vector2(float(geo.get("width", 0)), float(geo.get("height", 0)))
			if gsize.x <= 0.0 or gsize.y <= 0.0:
				gsize = info["size"]
			var placed := Rect2(base + (info["pos"] as Vector2) * scale, gsize * scale)
			place[pid] = {"rect": placed, "scale": scale, "window": info["window"],
				"offset": Vector2(float(geo.get("x", 0)), float(geo.get("y", 0)))}
			if r == null or not is_instance_valid(r):
				r = TextureRect.new()
				r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				r.stretch_mode = TextureRect.STRETCH_SCALE
				r.mouse_filter = Control.MOUSE_FILTER_IGNORE
				var atlas := AtlasTexture.new()
				atlas.filter_clip = true
				r.texture = atlas
				scr["popups"].add_child(r)
				scr["popup_rects"][pid] = r
			var tex: Texture2D = info["texture"]
			var at := r.texture as AtlasTexture
			at.atlas = tex
			var full := Rect2(Vector2.ZERO, tex.get_size())
			var region := Rect2(place[pid]["offset"], gsize).intersection(full)
			at.region = region if region.has_area() else full
			r.position = placed.position
			r.size = placed.size
			r.visible = true
		scr["popup_place"] = place

## Ce qui est sous le point `p` (px logiques) de l'écran `screen_name` : {popup, window, surf}
## (popup interactif du dessus), {window, surf} (fenêtre de la case du dessus), ou {}.
## surf : coordonnées dans la surface (marges d'ombre comprises), comme forward_pointer_motion.
func pointer_target(screen_name: String, p: Vector2) -> Dictionary:
	var scr := _screen_named(screen_name)
	if scr.is_empty():
		return {}
	var place: Dictionary = scr["popup_place"]
	var pids := place.keys()
	for k in range(pids.size() - 1, -1, -1):
		var pid: int = pids[k]
		var pl: Dictionary = place[pid]
		if (pl["rect"] as Rect2).has_point(p) and compositor.popup_accepts_input(pid):
			return {"popup": pid, "window": pl["window"],
				"surf": (pl["offset"] as Vector2) + (p - (pl["rect"] as Rect2).position) / (pl["scale"] as Vector2)}
	var floating: Dictionary = scr.get("float_place", {})
	var fids := floating.keys()
	for k in range(fids.size() - 1, -1, -1):
		var fid: int = fids[k]
		var fl: Dictionary = floating[fid]
		var kind := "guest" if fl.has("guest") else "float"
		var hit := {}
		if (fl["close"] as Rect2).has_point(p):
			hit = {"bar": true, "close": true, "window": fid, "surf": Vector2.ZERO}
		elif (fl["bar"] as Rect2).has_point(p):
			hit = {"bar": true, "window": fid, "surf": Vector2.ZERO}
		elif (fl["content"] as Rect2).has_point(p):
			var fgeo: Dictionary = compositor.get_window_geometry(fid)
			hit = {"window": fid, "surf": Vector2(float(fgeo.get("x", 0)), float(fgeo.get("y", 0)))
				+ (p - (fl["content"] as Rect2).position) / (fl["scale"] as Vector2)}
		if not hit.is_empty():
			hit[kind] = true
			return hit
	for i in range(mini(scr["ids"].size(), scr["rects"].size()) - 1, -1, -1):
		var wid: int = scr["ids"][i]
		var rect: TextureRect = scr["rects"][i]
		if wid < 0 or not rect.visible:
			continue
		var d := _window_display(rect)
		var disp: Rect2 = d[0]
		if disp.has_point(p):
			var geo: Dictionary = compositor.get_window_geometry(wid)
			return {"window": wid,
				"surf": Vector2(float(geo.get("x", 0)), float(geo.get("y", 0))) + (p - disp.position) / (d[1] as Vector2)}
	return {}

func _screen_named(screen_name: String) -> Dictionary:
	for scr in _screens:
		if scr["name"] == screen_name:
			return scr
	return {}

# ── Fenêtres flottantes ──────────────────────────────────────────────

## Fait flotter la fenêtre sur `screen_name`, au-dessus du reste. `anchor` : milieu
## du haut de sa barre de titre ; null : au centre (une fenêtre qui vient de s'ouvrir).
func float_window(id: int, screen_name: String, anchor = null) -> bool:
	if not _open.has(id) or _screen_named(screen_name).is_empty():
		return false
	var fitted := bool(_floats.get(id, {}).get("fitted", false))
	_floats[id] = {"screen": screen_name, "anchor": anchor, "fitted": fitted}
	raise_float(id)
	_queue_refresh()
	return true

func raise_float(id: int) -> void:
	if not _floats.has(id):
		return
	_float_order.erase(id)
	_float_order.append(id)
	_layout_floats()

func is_floating(id: int) -> bool:
	return _floats.has(id)

## Milieu du haut de la barre de titre d'une fenêtre flottante (une fois placée),
## dans le repère de l'écran `screen_name` (le sien si vide).
func float_anchor(id: int, screen_name: String = "") -> Vector2:
	var entry: Dictionary = _floats.get(id, {})
	var anchor = entry.get("anchor")
	if not anchor is Vector2:
		return Vector2.ZERO
	if screen_name == "" or screen_name == entry["screen"]:
		return anchor
	var layout := screen_layout()
	if not layout.has(screen_name) or not layout.has(entry["screen"]):
		return anchor
	return (layout[entry["screen"]] as Rect2).position + (anchor as Vector2) - (layout[screen_name] as Rect2).position

func move_float(id: int, screen_name: String, anchor: Vector2) -> void:
	if not _floats.has(id) or _screen_named(screen_name).is_empty():
		return
	_floats[id]["screen"] = screen_name
	_floats[id]["anchor"] = anchor
	_layout_floats()
	_layout_popups()

func unfloat(id: int) -> void:
	if not _floats.erase(id):
		return
	_float_order.erase(id)
	_layout_floats()
	_queue_refresh()

func close_float(id: int) -> void:
	WindowLayouts.request_close(compositor, id)

func float_bar_height() -> float:
	return Titlebar.titlebar_h()

# Place les fenêtres flottantes (et les débordements) sur chaque écran qu'elles
# touchent : une fenêtre à cheval sur deux écrans est dessinée sur les deux.
func _layout_floats() -> void:
	if _screens.is_empty():
		return
	var layout := screen_layout()
	var items: Array = [] # rectangles dans l'espace commun, la dernière dessus
	for g: Dictionary in _guests:
		var gsize := Vector2(_window_size(g["id"]))
		if gsize.x <= 0.0 or gsize.y <= 0.0:
			continue
		items.append({"id": g["id"], "guest": true, "bar": g["bar"], "close": Rect2(),
			"content": g["content"], "scale": (g["content"] as Rect2).size / gsize})
	for id in _float_order:
		var item := _float_item(id, layout)
		if not item.is_empty():
			items.append(item)
	for scr in _screens:
		if not scr.has("floats"):
			continue
		var place := {}
		if layout.has(scr["name"]):
			var area: Rect2 = layout[scr["name"]]
			for item: Dictionary in items:
				if _touches_area(item, area):
					place[item["id"]] = _moved(item, -area.position)
		_sync_float_nodes(scr["floats"], scr["float_nodes"], place, Transform2D.IDENTITY)
		scr["float_place"] = place
	_layout_game_overflow(layout, items)

# Rectangles d'une fenêtre flottante dans l'espace commun, {} si pas encore de contenu.
func _float_item(id: int, layout: Dictionary) -> Dictionary:
	var entry: Dictionary = _floats[id]
	var scr := _screen_named(entry["screen"])
	if scr.is_empty() or not layout.has(entry["screen"]):
		return {}
	var bar_h := float_bar_height()
	var screen_size := Vector2(_logical_size(scr))
	var size := Vector2(_window_size(id))
	if size.x <= 0.0 or size.y <= 0.0:
		return {} # placée à la prochaine image
	var fit := Vector2(screen_size.x, screen_size.y - bar_h)
	var k := minf(1.0, minf(fit.x / size.x, fit.y / size.y))
	# Trop grande pour l'écran : une demande de taille, une seule.
	if k < 1.0 and not entry["fitted"]:
		entry["fitted"] = true
		var want := size.min(fit * 0.85)
		compositor.set_window_size(id, int(want.x), int(want.y))
	var shown := (size * k).round()
	if not entry["anchor"] is Vector2:
		var cascade := _float_order.filter(func(o): return o != id and _floats[o]["screen"] == entry["screen"]).size()
		entry["anchor"] = Vector2(screen_size.x / 2.0, maxf((screen_size.y - shown.y - bar_h) / 2.0, 0.0)) \
			+ Vector2.ONE * FLOAT_CASCADE * cascade
	# La fenêtre peut déborder de son écran, tant qu'un bout de sa barre y reste.
	var reach := maxf(shown.x / 2.0 - bar_h, 0.0)
	var anchor: Vector2 = (entry["anchor"] as Vector2).clamp(Vector2(-reach, -bar_h / 2.0),
		Vector2(screen_size.x + reach, screen_size.y - bar_h / 2.0))
	var bar := Rect2(Vector2(roundf(anchor.x - shown.x / 2.0), roundf(anchor.y)), Vector2(shown.x, bar_h))
	var local := {"id": id, "bar": bar, "close": Rect2(Vector2(bar.end.x - bar_h, bar.position.y), Vector2(bar_h, bar_h)),
		"content": Rect2(Vector2(bar.position.x, bar.end.y), shown), "scale": shown / size}
	return _moved(local, (layout[entry["screen"]] as Rect2).position)

static func _moved(item: Dictionary, by: Vector2) -> Dictionary:
	var out := item.duplicate()
	for key in ["bar", "close", "content"]:
		var r: Rect2 = item[key]
		if r.has_area():
			out[key] = Rect2(r.position + by, r.size)
	return out

static func _touches_area(item: Dictionary, area: Rect2) -> bool:
	return area.intersects(item["content"]) or ((item["bar"] as Rect2).has_area() and area.intersects(item["bar"]))

# Fenêtres flottantes qui débordent sur l'écran du jeu : dans son UI, en mode focus
# (un clic les ramène dans la pile, secondary_pointer.gd).
func _layout_game_overflow(layout: Dictionary, items: Array) -> void:
	var place := {}
	if _guests_active:
		for item: Dictionary in items:
			if not item.has("guest") and _touches_area(item, layout[""]):
				place[item["id"]] = item
	_game_place = place
	if _game_layer == null:
		var ui = focus.get("ui") if focus != null else null
		if place.is_empty() or not ui is Node:
			return
		_game_layer = Control.new()
		_game_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_game_layer.z_index = GAME_LAYER_Z
		ui.add_child(_game_layer)
	# Px de l'écran -> unités du viewport (étirement canvas_items).
	var to_viewport := _game_layer.get_viewport().get_final_transform().affine_inverse()
	_sync_float_nodes(_game_layer, _game_nodes, place, to_viewport)

## Fenêtre flottante visible sous `p` (px de l'écran du jeu) : {id, anchor}, {} sinon.
func game_float_at(p: Vector2) -> Dictionary:
	var ids := _game_place.keys()
	for k in range(ids.size() - 1, -1, -1):
		var item: Dictionary = _game_place[ids[k]]
		var bar: Rect2 = item["bar"]
		if bar.has_point(p) or (item["content"] as Rect2).has_point(p):
			return {"id": ids[k], "anchor": Vector2(bar.get_center().x, bar.position.y)}
	return {}

## Contrôles qui montrent la fenêtre `id` sur l'écran du jeu (masque des fenêtres privées).
func game_overflow_controls(id: int) -> Array:
	var node = _game_nodes.get(id)
	return [node.get_node("Bar"), node.get_node("Content")] if node != null and is_instance_valid(node) else []

# Crée, place et ordonne les nœuds des fenêtres de `place` sous `parent`.
func _sync_float_nodes(parent: Control, nodes: Dictionary, place: Dictionary, xf: Transform2D) -> void:
	for id in nodes.keys():
		if not place.has(id):
			nodes[id].queue_free()
			nodes.erase(id)
	var z := 0
	for id in place:
		var item: Dictionary = place[id]
		if not nodes.has(id):
			nodes[id] = _create_float_node(parent)
		var node: Control = nodes[id]
		parent.move_child(node, z)
		z += 1
		var panel: Panel = node.get_node("Bar")
		var bar: Rect2 = xf * (item["bar"] as Rect2)
		panel.visible = (item["bar"] as Rect2).has_area()
		panel.position = bar.position
		panel.size = bar.size
		var title: Label = panel.get_node("Title")
		title.text = String(_open.get(id, {}).get("title", ""))
		title.position = Vector2(bar.size.y, 0)
		title.size = Vector2(maxf(bar.size.x - bar.size.y * 2.0, 0.0), bar.size.y)
		var cross: Label = panel.get_node("Close")
		cross.visible = (item["close"] as Rect2).has_area()
		cross.position = Vector2(bar.size.x - bar.size.y, 0)
		cross.size = Vector2(bar.size.y, bar.size.y)
		var rect: TextureRect = node.get_node("Content")
		var content: Rect2 = xf * (item["content"] as Rect2)
		rect.position = content.position
		rect.size = content.size
		var tex: Texture2D = win3d.get_window_texture(id) if win3d else null
		if tex != null:
			_set_window_texture(rect, id, tex)

func _create_float_node(parent: Control) -> Control:
	var node := Control.new()
	node.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var panel := Panel.new()
	panel.name = "Bar"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_theme_stylebox_override("panel", Titlebar.titlebar_style(Decorations.border_piece("top")))
	for label_name in ["Title", "Close"]:
		var lbl := Label.new()
		lbl.name = label_name
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lbl.clip_text = true
		lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		lbl.add_theme_color_override("font_color", Titlebar.titlebar_fg())
		panel.add_child(lbl)
	(panel.get_node("Close") as Label).text = "✕"
	node.add_child(panel)
	var rect := TextureRect.new()
	rect.name = "Content"
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var mat := ShaderMaterial.new()
	mat.shader = _window_shader
	rect.material = mat
	var atlas := AtlasTexture.new()
	atlas.filter_clip = true
	rect.texture = atlas
	node.add_child(rect)
	parent.add_child(node)
	return node

# ── Pointeur (secondary_pointer.gd) ──────────────────────────────────

## Rectangles des écrans dans leur disposition (Config.screen_rects) : {nom: Rect2},
## "" pour l'écran du jeu ; écrans secondaires branchés seulement.
func screen_layout() -> Dictionary:
	var sizes := {}
	for scr in _screens:
		if scr.get("connected", true):
			sizes[scr["name"]] = Vector2(_logical_size(scr))
	return Config.screen_rects(Vector2(DisplayServer.screen_get_size(0)), sizes, _settings)

## Montre le pointeur sur `screen_name` en `p` (px logiques) ; `cursor` : celui de
## l'app sous le pointeur (WlrCompositor.get_window_cursor), {} pour la flèche.
func show_pointer(screen_name: String, p: Vector2, cursor: Dictionary = {}) -> void:
	for scr in _screens:
		var cv: CursorView = scr["cursor"]
		if scr["name"] != screen_name:
			cv.visible = false
			continue
		cv.set_cursor(cursor)
		cv.position = p
		cv.visible = true
	_update_drag_icons()

func hide_pointer() -> void:
	for scr in _screens:
		(scr["cursor"] as CursorView).visible = false
	_update_drag_icons()

func _on_drag_icon_updated(texture: Texture2D, _width: int, _height: int) -> void:
	_drag_texture = texture
	_update_drag_icons()

func _on_drag_icon_removed() -> void:
	_drag_texture = null
	_update_drag_icons()

# L'icône suit le pointeur, centrée comme sur l'écran du jeu : visible sur le seul écran où il est.
func _update_drag_icons() -> void:
	for scr in _screens:
		var icon: TextureRect = scr["drag_icon"]
		var cv: CursorView = scr["cursor"]
		icon.texture = _drag_texture
		icon.visible = _drag_texture != null and cv.visible
		if icon.visible:
			icon.size = _drag_texture.get_size()
			icon.position = cv.position - icon.size / 2.0

## Curseur dessiné sur un écran secondaire : l'image de l'app (point chaud compris),
## sinon (fond d'écran, app sans curseur) la flèche du thème Xcursor, comme sur
## l'écran du jeu (kms_cursor.gd) ; la position du nœud est le point visé.
class CursorView extends Control:
	var _tex: Texture2D = null
	var _hotspot := Vector2.ZERO
	var _serial := -1
	var _hidden := false

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		z_index = 100

	func set_cursor(info: Dictionary) -> void:
		_hidden = bool(info.get("hidden", false)) and not info.has("image")
		var serial := int(info.get("serial", -1))
		if info.has("image") and info["image"] is Image and serial != _serial:
			_tex = ImageTexture.create_from_image(info["image"])
			_serial = serial
		elif not info.has("image"):
			_tex = null
			_serial = -1
		_hotspot = Vector2(float(info.get("hotspot_x", 0)), float(info.get("hotspot_y", 0)))
		if _tex == null:
			var themed := XcursorTheme.arrow() # en cache ; suit le réglage du menu pause
			if not themed.is_empty():
				_tex = themed["texture"]
				_hotspot = themed["hotspot"]
		queue_redraw()

	func _draw() -> void:
		if _hidden:
			return
		if _tex != null:
			draw_texture(_tex, -_hotspot)
			return
		# Thème introuvable : la flèche de secours de l'écran du jeu.
		var pts := PackedVector2Array(KmsCursor.ARROW_POINTS)
		draw_colored_polygon(pts, KmsCursor.ARROW_FILL)
		draw_polyline(pts + PackedVector2Array([pts[0]]), KmsCursor.ARROW_EDGE, KmsCursor.ARROW_OUTLINE, true)

# ── Fond d'écran ─────────────────────────────────────────────────────

func _on_layer_mapped(id: int, _ns: String, layer: int, _anchor: int, _x: int, _y: int, _w: int, _h: int, _kb: int) -> void:
	if layer == LAYER_BACKGROUND:
		_backgrounds[id] = {"texture": null, "width": 0, "height": 0}

func _on_layer_unmapped(id: int) -> void:
	if _backgrounds.erase(id):
		_update_wallpapers()

func _on_layer_texture_updated(id: int, texture: Texture2D, width: int, height: int) -> void:
	if not _backgrounds.has(id):
		return
	_backgrounds[id] = {"texture": texture, "width": width, "height": height}
	_update_wallpapers()

# Le dernier fond d'écran mappé qui a une image (le compositeur n'a qu'une
# sortie : le même fond sur tous les écrans secondaires).
func _update_wallpapers() -> void:
	var bg: Dictionary = {}
	for id in _backgrounds:
		if _backgrounds[id]["texture"] != null:
			bg = _backgrounds[id]
	for scr in _screens:
		var rect: TextureRect = scr["wallpaper"]
		if bg.is_empty():
			rect.texture = null
			continue
		var atlas := rect.texture as AtlasTexture
		if atlas == null:
			atlas = AtlasTexture.new()
			atlas.filter_clip = true
		atlas.atlas = bg["texture"]
		var full := Rect2(Vector2.ZERO, bg["texture"].get_size())
		var region := Rect2(0, 0, bg["width"], bg["height"]).intersection(full)
		atlas.region = region if region.has_area() else full
		rect.texture = atlas

# ── Lockscreen ───────────────────────────────────────────────────────

func _on_session_lock_locked() -> void:
	_locked = true
	for scr in _screens:
		_update_lock(scr)

func _on_session_lock_unlocked() -> void:
	_locked = false
	_lock_texture = null
	_lock_size = Vector2i.ZERO
	for scr in _screens:
		_update_lock(scr)

func _on_session_lock_texture_updated(_id: int, texture: Texture2D, width: int, height: int) -> void:
	_lock_texture = texture
	_lock_size = Vector2i(width, height)
	for scr in _screens:
		_update_lock(scr)

## Calque de verrouillage d'un écran : visible pendant le verrouillage (noir
## tant que le lockscreen n'a pas encore livré d'image), sinon caché.
func _update_lock(scr: Dictionary) -> void:
	var lock: ColorRect = scr["lock"]
	var image: TextureRect = scr["lock_image"]
	lock.visible = _locked
	if not _locked or _lock_texture == null:
		image.texture = null
		return
	var atlas := image.texture as AtlasTexture
	if atlas == null:
		atlas = AtlasTexture.new()
		atlas.filter_clip = true
	atlas.atlas = _lock_texture
	var full := Rect2(Vector2.ZERO, _lock_texture.get_size())
	var region := Rect2(Vector2.ZERO, Vector2(_lock_size)).intersection(full)
	atlas.region = region if region.has_area() else full
	image.texture = atlas

# ── Partage d'écran ──────────────────────────────────────────────────
# Même principe que present_manager.gd pour l'écran du jeu : relecture
# asynchrone du viewport de la fenêtre, à chaque frame tant qu'un client
# capture l'output, sinon une fois par seconde (image fraîche au démarrage
# d'une capture).

const PRESENT_IDLE_FRAMES := 60
const MAX_READBACKS_IN_FLIGHT := 2
const PresentManager := preload("res://scripts/windows/present_manager.gd")
var _present_interval_us := PresentManager.screenshare_interval_us()

func _process(_delta: float) -> void:
	# Une fenêtre flottante ramenée dans la pile du mode focus (Super+F…) quitte l'écran.
	if focus != null and not _floats.is_empty():
		for id in _float_order.duplicate():
			if _in_focus(id):
				unfloat(id)
	_poll_overflow()
	for scr in _screens:
		if not scr.get("connected", true):
			continue
		# Partage d'écran (output de capture du compositeur).
		var capture := false
		var idx: int = scr["output"]
		if idx >= 0:
			var idle: int = scr.get("idle", 0) + 1
			if compositor.screen_output_has_active_capture(idx):
				# Plafonné comme l'écran du jeu (present_manager.gd) : pas de
				# relecture au-delà de ce que le client de partage consomme.
				idle = 0
				var next: int = PresentManager.pace(int(scr.get("next_present_us", 0)), _present_interval_us)
				if next >= 0:
					scr["next_present_us"] = next
					capture = true
			elif idle >= PRESENT_IDLE_FRAMES:
				idle = 0
				capture = true
			scr["idle"] = idle
		# Écran d'un autre GPU : chaque image passe par la relecture, à sa fréquence.
		var foreign := false
		if scr.get("foreign", false):
			var next_f: int = PresentManager.pace(int(scr.get("next_foreign_us", 0)), int(scr["foreign_interval_us"]))
			if next_f >= 0:
				scr["next_foreign_us"] = next_f
				foreign = true
		if capture or foreign:
			_present_screen(scr, capture, foreign)

# La pile du focus bouge sans signal : relue à chaque image.
func _poll_overflow() -> void:
	if focus == null or not focus.has_method("overflow_windows"):
		return
	var guests: Array = focus.overflow_windows()
	var active: bool = focus.is_active() and not focus.is_remote()
	if guests == _guests and active == _guests_active:
		return
	_guests = guests
	_guests_active = active
	_layout_floats()
	_layout_popups()

func _present_screen(scr: Dictionary, capture: bool, foreign: bool) -> void:
	# Le contenu droit (SubViewport), pas la fenêtre tournée : la capture d'un écran
	# en portrait est en portrait (l'écran étranger est tourné par le compositeur).
	var w: SubViewport = scr["viewport"]
	var now := Time.get_ticks_msec()
	if scr.get("in_flight", 0) >= MAX_READBACKS_IN_FLIGHT:
		# Relecture jamais rendue (callback perdu) : on ne bloque pas la capture pour toujours.
		if now - int(scr.get("asked_ms", 0)) < 1000:
			return
		scr["in_flight"] = 0
	scr["asked_ms"] = now
	var rd := RenderingServer.get_rendering_device()
	var tex := RID()
	if rd != null:
		tex = RenderingServer.texture_get_rd_texture(RenderingServer.viewport_get_texture(w.get_viewport_rid()))
	if tex.is_valid():
		var fmt := rd.texture_get_format(tex)
		if fmt.format == RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM \
				or fmt.format == RenderingDevice.DATA_FORMAT_R8G8B8A8_SRGB:
			var masks := _private_masks(scr, Vector2(fmt.width, fmt.height)) if capture else []
			if rd.texture_get_data_async(tex, 0, _on_screen_readback.bind(scr, fmt.width, fmt.height, masks, capture, foreign)) == OK:
				scr["in_flight"] = scr.get("in_flight", 0) + 1
				return
	# Repli synchrone (format inattendu) : plus coûteux, mais correct.
	var img := w.get_texture().get_image()
	if img == null or img.is_empty():
		return
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var masks := _private_masks(scr, Vector2(img.get_width(), img.get_height())) if capture else []
	_deliver(scr, img.get_data(), img.get_width(), img.get_height(), masks, capture, foreign)

func _on_screen_readback(data: PackedByteArray, scr: Dictionary, w: int, h: int, masks: Array, capture: bool, foreign: bool) -> void:
	scr["in_flight"] = maxi(int(scr.get("in_flight", 0)) - 1, 0)
	if data.size() < w * h * 4:
		return
	_deliver(scr, data, w, h, masks, capture, foreign)

func _deliver(scr: Dictionary, data: PackedByteArray, w: int, h: int, masks: Array, capture: bool, foreign: bool) -> void:
	# L'écran lui-même, sans les masques de confidentialité (réservés à la capture).
	if foreign and scr.get("connected", true):
		compositor.kms_foreign_present(scr["name"], data, w, h, int(scr["orientation"]))
	if capture and int(scr["output"]) >= 0:
		compositor.set_capture_masks(masks)
		compositor.present_screen_frame(scr["output"], data, w, h)

# Fenêtres privées (Super+Ctrl+H) affichées sur cet écran : leur case en noir.
func _private_masks(scr: Dictionary, frame_size: Vector2) -> Array:
	var out := []
	# Verrouillé : le lockscreen recouvre tout l'écran, rien à noircir (un
	# masque percerait des trous noirs dans son image).
	if privacy == null or _locked:
		return out
	var logical := _logical_size(scr)
	var k := frame_size / Vector2(maxi(logical.x, 1), maxi(logical.y, 1))
	for i in mini(scr["ids"].size(), scr["rects"].size()):
		var id: int = scr["ids"][i]
		var rect: TextureRect = scr["rects"][i]
		if id < 0 or not rect.visible or not privacy.is_private(id):
			continue
		var r := Rect2(rect.position * k, rect.size * k)
		out.append(PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]))
	var floating: Dictionary = scr.get("float_place", {})
	for fid in floating:
		if not privacy.is_private(int(fid)):
			continue
		var fr: Rect2 = (floating[fid]["bar"] as Rect2).merge(floating[fid]["content"])
		var r := Rect2(fr.position * k, fr.size * k)
		out.append(PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]))
	# Menus d'une fenêtre privée : noircis aussi.
	var place: Dictionary = scr.get("popup_place", {})
	for pid in place:
		if not privacy.is_private(int(place[pid]["window"])):
			continue
		var pr: Rect2 = place[pid]["rect"]
		var r := Rect2(pr.position * k, pr.size * k)
		out.append(PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]))
	return out


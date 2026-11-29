extends CanvasLayer
## Curseur logiciel pour le DisplayServer "kms" : sans compositeur hôte,
## personne ne dessine le pointeur. Inactif sous Wayland/X11.
##
## Image : la flèche « default » du thème Xcursor, celle que le compositeur
## donne aux applications des fenêtres (cursor-shape, wlr_xcursor_manager
## créé avec le thème par défaut en taille 24). Même thème, même taille, même
## résolution que wlroots : le pointeur est identique dans et hors des fenêtres.

const THEME := "default"
const THEME_SIZE := 24
const CURSOR_NAMES := ["default", "left_ptr"]

var _arrow: Node2D

func _ready() -> void:
	if DisplayServer.get_name() != "kms":
		# queue_free() est différé à la fin de la frame : _process tournerait
		# encore une fois avec _arrow nul (erreur à chaque lancement hors KMS).
		set_process(false)
		queue_free()
		return
	# Sans fenêtre hôte, les popups (menus déroulants, sélecteur de couleur) sont des
	# sous-fenêtres INTÉGRÉES, dessinées par Godot sur une couche de canvas à 1024
	# (Viewport::SUBWINDOW_CANVAS_LAYER) : le curseur doit être au-dessus, sinon il
	# passe dessous.
	layer = 1025
	process_mode = Node.PROCESS_MODE_ALWAYS
	var themed := theme_arrow()
	if themed.is_empty():
		_arrow = _CursorShape.new()
	else:
		var spr := Sprite2D.new()
		spr.texture = themed["texture"]
		spr.centered = false
		spr.offset = -themed["hotspot"]
		_arrow = spr
	add_child(_arrow)

func _process(_delta: float) -> void:
	_arrow.visible = Input.mouse_mode == Input.MOUSE_MODE_VISIBLE
	if _arrow.visible:
		_arrow.position = get_viewport().get_mouse_position()

# ── Thème Xcursor ────────────────────────────────────────────────────

static var _theme_cache: Dictionary = {}
static var _theme_loaded := false

## {texture: ImageTexture, hotspot: Vector2} de la flèche du thème, ou {} si
## introuvable. Aussi utilisée pour le curseur d'une fenêtre distante en focus
## (scripts/windows/focus/remote.gd), pour avoir partout le même pointeur.
static func theme_arrow() -> Dictionary:
	if not _theme_loaded:
		_theme_loaded = true
		for name in CURSOR_NAMES:
			var path := _find_cursor_file(THEME, name, {})
			if path != "":
				_theme_cache = load_xcursor(path, THEME_SIZE)
				if not _theme_cache.is_empty():
					break
	return _theme_cache

# Chemins de recherche de wlroots (xcursor.c) : XCURSOR_PATH sinon
# $XDG_DATA_HOME/icons, ~/.icons, /usr/share/icons, /usr/share/pixmaps.
static func _search_dirs() -> PackedStringArray:
	var env := OS.get_environment("XCURSOR_PATH")
	if env != "":
		return env.split(":", false)
	var home := OS.get_environment("HOME")
	var data_home := OS.get_environment("XDG_DATA_HOME")
	if data_home == "":
		data_home = home.path_join(".local/share")
	return PackedStringArray([data_home.path_join("icons"), home.path_join(".icons"),
		"/usr/share/icons", "/usr/share/pixmaps"])

# Cherche le curseur dans le thème, puis dans ses thèmes hérités (Inherits=
# des index.theme), dans l'ordre de wlroots.
static func _find_cursor_file(theme: String, name: String, seen: Dictionary) -> String:
	if seen.has(theme):
		return ""
	seen[theme] = true
	var dirs := _search_dirs()
	for d in dirs:
		var p := d.path_join(theme).path_join("cursors").path_join(name)
		if FileAccess.file_exists(p):
			return p
	for d in dirs:
		var idx := d.path_join(theme).path_join("index.theme")
		if not FileAccess.file_exists(idx):
			continue
		var f := FileAccess.open(idx, FileAccess.READ)
		if f == null:
			continue
		for line in f.get_as_text().split("\n"):
			var l := line.strip_edges()
			if l.begins_with("Inherits"):
				var eq := l.find("=")
				if eq < 0:
					continue
				for parent in l.substr(eq + 1).split(",", false):
					var found := _find_cursor_file(parent.strip_edges(), name, seen)
					if found != "":
						return found
	return ""

## Lit un fichier Xcursor : première image de la taille nominale la plus proche
## de `size` (même choix que wlroots). Pixels ARGB prémultipliés -> RGBA droit.
static func load_xcursor(path: String, size: int) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	f.big_endian = false
	if f.get_buffer(4).get_string_from_ascii() != "Xcur":
		return {}
	var header_size := f.get_32()
	f.get_32() # version
	var ntoc := f.get_32()
	f.seek(header_size)
	const IMAGE_TYPE := 0xfffd0002
	var best_size := -1
	var best_pos := -1
	for i in ntoc:
		var type := f.get_32()
		var subtype := f.get_32()
		var pos := f.get_32()
		if type != IMAGE_TYPE:
			continue
		if best_size == -1 or absi(subtype - size) < absi(best_size - size):
			best_size = subtype
			best_pos = pos
	if best_pos < 0:
		return {}
	f.seek(best_pos)
	f.get_32() # taille de l'en-tête du chunk
	f.get_32() # type
	f.get_32() # taille nominale
	f.get_32() # version
	var w := f.get_32()
	var h := f.get_32()
	var xhot := f.get_32()
	var yhot := f.get_32()
	f.get_32() # délai d'animation
	if w == 0 or h == 0 or w > 0x7fff or h > 0x7fff:
		return {}
	var src := f.get_buffer(w * h * 4)
	if src.size() != w * h * 4:
		return {}
	var dst := PackedByteArray()
	dst.resize(src.size())
	for i in range(0, src.size(), 4):
		# Mot ARGB little-endian : octets B, G, R, A.
		var a := src[i + 3]
		var b := src[i]
		var g := src[i + 1]
		var r := src[i + 2]
		if a > 0 and a < 255:
			r = mini(r * 255 / a, 255)
			g = mini(g * 255 / a, 255)
			b = mini(b * 255 / a, 255)
		dst[i] = r
		dst[i + 1] = g
		dst[i + 2] = b
		dst[i + 3] = a
	var img := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, dst)
	return {"texture": ImageTexture.create_from_image(img), "hotspot": Vector2(xhot, yhot)}

# ── Flèche de secours (thème introuvable) ────────────────────────────

## Pointe en (0, 0). Aussi le secours du curseur distant (remote.gd).
const ARROW_POINTS: Array[Vector2] = [
	Vector2(0, 0), Vector2(0, 17), Vector2(4, 13), Vector2(7, 20),
	Vector2(10, 19), Vector2(7, 12), Vector2(12, 12)]
const ARROW_OUTLINE := 1.5
# Noir à contour blanc, comme le curseur des applications dans les fenêtres.
const ARROW_FILL := Color.BLACK
const ARROW_EDGE := Color.WHITE

class _CursorShape extends Node2D:
	var points := PackedVector2Array(ARROW_POINTS)

	func _draw() -> void:
		draw_colored_polygon(points, ARROW_FILL)
		draw_polyline(points + PackedVector2Array([points[0]]), ARROW_EDGE, ARROW_OUTLINE, true)

extends RefCounted
## Thèmes de curseur Xcursor, résolus comme wlroots (wlr_xcursor_manager du
## compositeur) : le curseur logiciel KMS et la flèche des fenêtres distantes
## affichent ainsi exactement l'image que reçoivent les applications.
##
## Réglage du menu pause (settings.json) : "cursor_theme" ("" = thème
## « default » du système) et "cursor_size" (taille nominale, 24 par défaut).

const SETTINGS_PATH := "user://settings.json"
const DEFAULT_THEME := "default"
const DEFAULT_SIZE := 24
const SIZES: Array[int] = [16, 24, 32, 36, 48, 64, 72, 96]
const ARROW_NAMES := ["default", "left_ptr"]

# Réglage courant (posé par set_current, lu dans settings.json au premier accès).
static var _theme := ""
static var _size := DEFAULT_SIZE
static var _loaded_setting := false
# "theme|size" -> {texture, hotspot} ou {}.
static var _arrow_cache: Dictionary = {}

static func current_theme() -> String:
	_ensure_setting()
	return _theme

static func current_size() -> int:
	_ensure_setting()
	return _size

static func set_current(theme: String, size: int) -> void:
	_loaded_setting = true
	_theme = theme
	_size = size if size > 0 else DEFAULT_SIZE

# L'autoload KMS démarre avant le menu pause : il relit le fichier de réglages.
static func _ensure_setting() -> void:
	if _loaded_setting:
		return
	_loaded_setting = true
	if not FileAccess.file_exists(SETTINGS_PATH):
		return
	var f := FileAccess.open(SETTINGS_PATH, FileAccess.READ)
	if f == null:
		return
	var parsed = JSON.parse_string(f.get_as_text())
	if parsed is Dictionary:
		_theme = String(parsed.get("cursor_theme", ""))
		_size = int(parsed.get("cursor_size", DEFAULT_SIZE))
		if _size <= 0:
			_size = DEFAULT_SIZE

## {texture: ImageTexture, hotspot: Vector2} de la flèche du thème courant
## (ou de `theme`/`size` donnés), {} si introuvable.
static func arrow(theme: String = "", size: int = 0) -> Dictionary:
	if theme == "" and size == 0:
		theme = current_theme()
		size = current_size()
	if theme == "":
		theme = DEFAULT_THEME
	if size <= 0:
		size = DEFAULT_SIZE
	var key := "%s|%d" % [theme, size]
	if not _arrow_cache.has(key):
		var found := {}
		for n in ARROW_NAMES:
			var path := find_cursor_file(theme, n)
			if path != "":
				found = load_xcursor(path, size)
				if not found.is_empty():
					break
		_arrow_cache[key] = found
	return _arrow_cache[key]

# Chemins de recherche de wlroots (xcursor.c) : XCURSOR_PATH sinon
# $XDG_DATA_HOME/icons, ~/.icons, /usr/share/icons, /usr/share/pixmaps.
static func search_dirs() -> PackedStringArray:
	var env := OS.get_environment("XCURSOR_PATH")
	if env != "":
		return env.split(":", false)
	var home := OS.get_environment("HOME")
	var data_home := OS.get_environment("XDG_DATA_HOME")
	if data_home == "":
		data_home = home.path_join(".local/share")
	return PackedStringArray([data_home.path_join("icons"), home.path_join(".icons"),
		"/usr/share/icons", "/usr/share/pixmaps"])

## Thèmes installés qui contiennent des curseurs (dossier cursors/), triés.
static func list_themes() -> PackedStringArray:
	var seen := {}
	for d in search_dirs():
		var dir := DirAccess.open(d)
		if dir == null:
			continue
		for sub in dir.get_directories():
			if sub == DEFAULT_THEME or seen.has(sub):
				continue
			if DirAccess.dir_exists_absolute(d.path_join(sub).path_join("cursors")):
				seen[sub] = true
	var out := PackedStringArray(seen.keys())
	out.sort()
	return out

## Fichier du curseur `name` dans le thème, puis dans ses thèmes hérités
## (Inherits= des index.theme), dans l'ordre de wlroots. "" si absent.
static func find_cursor_file(theme: String, name: String, seen: Dictionary = {}) -> String:
	if seen.has(theme):
		return ""
	seen[theme] = true
	var dirs := search_dirs()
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
			if not l.begins_with("Inherits"):
				continue
			var eq := l.find("=")
			if eq < 0:
				continue
			for parent in l.substr(eq + 1).split(",", false):
				var found := find_cursor_file(parent.strip_edges(), name, seen)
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

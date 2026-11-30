extends Node
## Tests : lecture des fichiers Xcursor (scripts/xcursor_theme.gd), même choix
## de taille que wlroots.

const Runner := preload("res://tests/runner.gd")
const XcursorTheme := preload("res://scripts/xcursor_theme.gd")
# Sous user://tests/, supprimé par runner.gd en fin de suite.
const PATH := "user://tests/xcursor.bin"

# Fichier Xcursor à deux images : 2x2 en taille 24 (hotspot 1,0) et 4x4 en 48.
func _write_file() -> void:
	DirAccess.make_dir_recursive_absolute(PATH.get_base_dir())
	var f := FileAccess.open(PATH, FileAccess.WRITE)
	f.big_endian = false
	f.store_buffer("Xcur".to_ascii_buffer())
	f.store_32(16)
	f.store_32(0x10000)
	f.store_32(2)
	var first := 16 + 2 * 12
	var second := first + 36 + 2 * 2 * 4
	for e in [[24, first], [48, second]]:
		f.store_32(0xfffd0002)
		f.store_32(e[0])
		f.store_32(e[1])
	for img in [[24, 2, 1, 0], [48, 4, 0, 0]]:
		var n: int = img[1]
		for v in [36, 0xfffd0002, img[0], 1, n, n, img[2], img[3], 0]:
			f.store_32(v)
		for i in n * n:
			# Blanc à moitié transparent, prémultiplié : ARGB = 80 80 80 80.
			f.store_32(0x80808080)
	f.close()

func test_taille_la_plus_proche_et_pixels() -> Variant:
	_write_file()
	var a := XcursorTheme.load_xcursor(ProjectSettings.globalize_path(PATH), 30)
	var r = Runner.assert_eq(a["texture"].get_size(), Vector2(2, 2), "30 -> taille 24 (la plus proche)")
	if r is String: return r
	r = Runner.assert_eq(a["hotspot"], Vector2(1, 0), "hotspot lu")
	if r is String: return r
	var px: Color = a["texture"].get_image().get_pixel(0, 0)
	r = Runner.assert_true(px.r > 0.99 and absf(px.a - 0.5) < 0.01, "alpha dé-prémultipliée : %s" % px)
	if r is String: return r
	var b := XcursorTheme.load_xcursor(ProjectSettings.globalize_path(PATH), 40)
	return Runner.assert_eq(b["texture"].get_size(), Vector2(4, 4), "40 -> taille 48")

func test_fichier_invalide() -> Variant:
	DirAccess.make_dir_recursive_absolute(PATH.get_base_dir())
	var f := FileAccess.open(PATH, FileAccess.WRITE)
	f.store_string("pas un curseur")
	f.close()
	return Runner.assert_true(XcursorTheme.load_xcursor(ProjectSettings.globalize_path(PATH), 24).is_empty(), "fichier invalide -> {}")

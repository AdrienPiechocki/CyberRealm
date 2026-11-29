extends Node
## Tests : écrans secondaires KMS (scripts/secondary_screen_config.gd).

const Runner := preload("res://tests/runner.gd")
const Config := preload("res://scripts/secondary_screen_config.gd")

func test_screen_setting_normalise() -> Variant:
	var s := Config.screen_setting({}, "DP-1")
	var r = Runner.assert_eq(s, {"layout": "wallpaper", "windows": [], "rects": []}, "défaut : fond d'écran seul")
	if r is String: return r
	s = Config.screen_setting({"DP-1": {"layout": "columns_2", "windows": [{"app_id": "mpv", "title": "a"}]}}, "DP-1")
	r = Runner.assert_eq(s["windows"], [{"app_id": "mpv", "title": "a"}, {}], "case manquante complétée")
	if r is String: return r
	s = Config.screen_setting({"DP-1": {"layout": "single", "windows": [{"app_id": "a"}, {"app_id": "b"}]}}, "DP-1")
	r = Runner.assert_eq(s["windows"], [{"app_id": "a", "title": ""}], "cases en trop ignorées")
	if r is String: return r
	s = Config.screen_setting({"DP-1": {"layout": "n'existe pas"}}, "DP-1")
	return Runner.assert_eq(s["layout"], "wallpaper", "disposition inconnue -> défaut")

func test_layout_cells() -> Variant:
	var size := Vector2(1920, 1080)
	for l in Config.LAYOUTS:
		if l["count"] < 0:
			continue # disposition libre : testée à part
		var cells := Config.layout_cells(l["id"], size, 10.0)
		var r = Runner.assert_eq(cells.size(), l["count"], "%s : nombre de cases" % l["id"])
		if r is String: return r
		var screen := Rect2(Vector2.ZERO, size)
		for i in cells.size():
			r = Runner.assert_true(screen.encloses(cells[i]), "%s : case %d dans l'écran" % [l["id"], i])
			if r is String: return r
			if l["id"] == "pip_2":
				continue # vignette volontairement par-dessus
			for j in range(i + 1, cells.size()):
				r = Runner.assert_true(not cells[i].intersects(cells[j]), "%s : cases %d/%d disjointes" % [l["id"], i, j])
				if r is String: return r
	var grid := Config.layout_cells("grid_4", size, 10.0)
	var r = Runner.assert_eq(grid[0], Rect2(10, 10, 945, 525), "grille : première case")
	if r is String: return r
	var main := Config.layout_cells("main_left_3", size, 10.0)
	return Runner.assert_true(main[0].size.x > main[1].size.x * 1.9, "1 + 2 : grande case à gauche")

func test_match_windows() -> Variant:
	var open := [
		{"id": 1, "app_id": "kitty", "title": "htop"},
		{"id": 2, "app_id": "kitty", "title": "vim"},
		{"id": 3, "app_id": "mpv", "title": "film.mkv"},
	]
	var slots := [{"app_id": "kitty", "title": "vim"}, {"app_id": "kitty", "title": "autre"}, {}, {"app_id": "firefox", "title": ""}]
	var r = Runner.assert_eq(Config.match_windows(slots, open), [2, 1, -1, -1], "titre exact d'abord, puis app_id, sans doublon")
	if r is String: return r
	slots = [{"app_id": "kitty", "title": "x"}, {"app_id": "kitty", "title": "y"}, {"app_id": "kitty", "title": "z"}]
	return Runner.assert_eq(Config.match_windows(slots, open), [1, 2, -1], "plus de cases que de fenêtres")

func test_request_size() -> Variant:
	var r = Runner.assert_eq(Config.request_size(Vector2i(636, 534), Vector2i.ZERO), Vector2i(636, 534), "sans minimum : la case")
	if r is String: return r
	r = Runner.assert_eq(Config.request_size(Vector2i(636, 534), Vector2i(400, 300)), Vector2i(636, 534), "minimum plus petit : la case")
	if r is String: return r
	var s := Config.request_size(Vector2i(636, 534), Vector2i(940, 500))
	r = Runner.assert_true(s.x >= 940 and s.y >= 500, "minimum respecté")
	if r is String: return r
	return Runner.assert_approx(float(s.x) / s.y, 636.0 / 534.0, 0.005, "même ratio que la case")

func test_presets_et_libre() -> Variant:
	var size := Vector2(1920, 1080)
	for l in Config.LAYOUTS:
		if l["count"] < 0:
			continue
		var r = Runner.assert_eq(Config.layout_cells(l["id"], size).size(), l["count"], "%s : nombre de cases" % l["id"])
		if r is String: return r
	var s := Config.screen_setting({"DP-1": {"layout": "custom", "rects": [[0.0, 0.0, 0.5, 1.0], [0.5, 0.5, 0.5, 0.5]], "windows": [{"app_id": "a"}]}}, "DP-1")
	var r = Runner.assert_eq(s["windows"].size(), 2, "libre : une case par rectangle")
	if r is String: return r
	r = Runner.assert_eq(Config.setting_cells(s, size, 0.0), [Rect2(0, 0, 960, 1080), Rect2(960, 540, 960, 540)], "libre : cases en pixels")
	if r is String: return r
	s = Config.screen_setting({"DP-1": {"layout": "custom"}}, "DP-1")
	r = Runner.assert_eq(s["rects"], [Rect2(0, 0, 1, 1)], "libre sans rectangles : plein écran")
	if r is String: return r
	r = Runner.assert_eq(Config.snap_rect(Rect2(0.93, -0.1, 0.33, 0.01)), Rect2(0.65, 0.0, 0.35, 0.05), "aimanté et ramené dans l'écran")
	if r is String: return r
	r = Runner.assert_eq(Config.preset_rects("columns_2"), [Rect2(0, 0, 0.5, 1), Rect2(0.5, 0, 0.5, 1)], "départ depuis un préréglage")
	if r is String: return r
	var json := Config.rects_to_json([Rect2(0.1, 0.2, 0.3, 0.4)])
	return Runner.assert_eq(Config.screen_setting({"s": {"layout": "custom", "rects": json}}, "s")["rects"], [Rect2(0.1, 0.2, 0.3, 0.4)], "aller-retour JSON")

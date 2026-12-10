extends Node
## Tests : écrans secondaires KMS (scripts/secondary_screen_config.gd).

const Runner := preload("res://tests/runner.gd")
const Config := preload("res://scripts/secondary_screen_config.gd")

func test_screen_setting_normalise() -> Variant:
	var s := Config.screen_setting({}, "DP-1")
	var r = Runner.assert_eq(s, {"layout": "wallpaper", "windows": [], "rects": [], "orientation": 0, "mode": "", "gap": 4, "position": null}, "défaut : fond d'écran seul")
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

func test_changer_d_onglet_garde_la_fenetre() -> Variant:
	var slots := [{"app_id": "firefox", "title": "B"}]
	var open := [{"id": 1, "app_id": "firefox", "title": "A"}, {"id": 2, "app_id": "firefox", "title": "B"}]
	var state := Config.rematch({}, slots, open)
	var r = Runner.assert_eq(state["ids"], [2], "la fenêtre choisie")
	if r is String: return r
	open[1]["title"] = "C"
	state = Config.rematch(state, slots, open)
	r = Runner.assert_eq(state["ids"], [2], "son titre change : elle reste")
	if r is String: return r
	open[0]["title"] = "B"
	state = Config.rematch(state, slots, open)
	r = Runner.assert_eq(state["ids"], [2], "l'autre prend l'ancien titre : elle reste")
	if r is String: return r
	state = Config.rematch(state, [{"app_id": "firefox", "title": "B"}, {}], open)
	r = Runner.assert_eq(state["ids"], [2, -1], "une case ajoutée ne déplace pas les autres")
	if r is String: return r
	state = Config.rematch(state, [{"app_id": "firefox", "title": "autre"}], open)
	r = Runner.assert_eq(state["ids"], [1], "réglage de la case changé : nouvelle recherche")
	if r is String: return r
	state = Config.rematch(state, slots, [open[1]])
	return Runner.assert_eq(state["ids"], [2], "fenêtre fermée : une autre de la même app")

func test_la_bonne_fenetre_remplace_la_remplacante() -> Variant:
	## Relance de l'app : ses fenêtres apparaissent une à une.
	var slots := [{"app_id": "firefox", "title": "B"}]
	var open := [{"id": 1, "app_id": "firefox", "title": "A"}]
	var state := Config.rematch({}, slots, open)
	var r = Runner.assert_eq(state["ids"], [1], "faute de mieux")
	if r is String: return r
	open.append({"id": 2, "app_id": "firefox", "title": "B"})
	state = Config.rematch(state, slots, open)
	return Runner.assert_eq(state["ids"], [2], "le titre exact l'emporte")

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
	s = Config.screen_setting({"DP-1": {"layout": "custom", "rects": []}}, "DP-1")
	r = Runner.assert_eq([s["rects"], s["windows"]], [[], []], "libre, liste vide : aucune fenêtre")
	if r is String: return r
	s = Config.as_custom(Config.screen_setting({"DP-1": {"layout": "columns_2", "windows": [{"app_id": "a"}]}}, "DP-1"))
	r = Runner.assert_eq([s["layout"], s["rects"], s["windows"]], ["custom", [Rect2(0, 0, 0.5, 1), Rect2(0.5, 0, 0.5, 1)], [{"app_id": "a", "title": ""}, {}]], "préréglage converti")
	if r is String: return r
	r = Runner.assert_eq(Config.as_custom(Config.screen_setting({}, "DP-1"))["rects"], [], "fond seul converti : aucune case")
	if r is String: return r
	r = Runner.assert_eq(Config.snap_rect(Rect2(0.93, -0.1, 0.33, 0.01)), Rect2(0.65, 0.0, 0.35, 0.05), "aimanté et ramené dans l'écran")
	if r is String: return r
	r = Runner.assert_eq(Config.preset_rects("columns_2"), [Rect2(0, 0, 0.5, 1), Rect2(0.5, 0, 0.5, 1)], "départ depuis un préréglage")
	if r is String: return r
	var json := Config.rects_to_json([Rect2(0.1, 0.2, 0.3, 0.4)])
	return Runner.assert_eq(Config.screen_setting({"s": {"layout": "custom", "rects": json}}, "s")["rects"], [Rect2(0.1, 0.2, 0.3, 0.4)], "aller-retour JSON")

func test_screen_modes() -> Variant:
	var r = Runner.assert_eq(Config.screen_setting({"s": {"mode": "1280x720@59.94"}}, "s")["mode"], "1280x720@59.94", "mode gardé")
	if r is String: return r
	r = Runner.assert_eq(Config.screen_setting({"s": {"mode": "grand"}}, "s")["mode"], "", "mode invalide -> automatique")
	if r is String: return r
	r = Runner.assert_true(Config.is_mode("1920x1080") and not Config.is_mode("0x1080") and not Config.is_mode("1920x1080@"), "is_mode")
	if r is String: return r
	var all := {"HDMI-A-1": {"mode": "2560x1440"}, "DP-1": {"mode": "1920x1080@60.00"}, "DP-2": {"layout": "single"}}
	return Runner.assert_eq(Config.modes_env(all), "DP-1=1920x1080@60.00,HDMI-A-1=2560x1440", "variable des modes")

func test_orientation() -> Variant:
	var r = Runner.assert_eq(Config.oriented_size(Vector2i(1920, 1080), 90), Vector2i(1080, 1920), "portrait : taille inversée")
	if r is String: return r
	r = Runner.assert_eq(Config.oriented_size(Vector2i(1920, 1080), 180), Vector2i(1920, 1080), "180° : même taille")
	if r is String: return r
	r = Runner.assert_eq(Config.screen_setting({"s": {"orientation": 45}}, "s")["orientation"], 0, "orientation invalide -> 0")
	if r is String: return r
	# Le contenu (taille logique) tourné et placé doit recouvrir exactement l'écran physique.
	var phys := Vector2(1920, 1080)
	for o in Config.ORIENTATIONS:
		var logical := Vector2(Config.oriented_size(Vector2i(phys), o["degrees"]))
		var t := Config.orientation_transform(phys, o["degrees"])
		var xf := Transform2D(t["rotation"], t["position"])
		var box := Rect2(xf * Vector2.ZERO, Vector2.ZERO)
		for c in [Vector2(logical.x, 0), logical, Vector2(0, logical.y)]:
			box = box.expand(xf * c)
		r = Runner.assert_true(box.position.distance_to(Vector2.ZERO) < 0.01 and box.size.distance_to(phys) < 0.01,
			"%d° : contenu sur tout l'écran (%s)" % [o["degrees"], box])
		if r is String: return r
	# Écran tourné à droite : le haut du contenu sur le bord gauche physique.
	var t90 := Config.orientation_transform(phys, 90)
	var top_left := Transform2D(t90["rotation"], t90["position"]) * Vector2.ZERO
	return Runner.assert_true(top_left.distance_to(Vector2(0, 1080)) < 0.01, "90° : coin haut-gauche du contenu en bas à gauche")


func test_espacement_reglable() -> Variant:
	var size := Vector2(1920, 1080)
	var r = Runner.assert_eq(Config.screen_setting({}, "DP-1")["gap"], int(Config.MARGIN), "défaut : MARGIN")
	if r is String: return r
	r = Runner.assert_eq(Config.screen_setting({"DP-1": {"gap": 500}}, "DP-1")["gap"], Config.GAP_MAX, "borné au maximum")
	if r is String: return r
	r = Runner.assert_eq(Config.screen_setting({"DP-1": {"gap": "large"}}, "DP-1")["gap"], int(Config.MARGIN), "illisible : défaut")
	if r is String: return r
	var s := Config.screen_setting({"DP-1": {"layout": "columns_2", "gap": 20}}, "DP-1")
	var cells: Array = Config.setting_cells(s, size)
	r = Runner.assert_eq(cells[0].position, Vector2(20, 20), "bord de 20 px")
	if r is String: return r
	r = Runner.assert_eq(cells[1].position.x - cells[0].end.x, 20.0, "20 px entre les fenêtres")
	if r is String: return r
	s = Config.screen_setting({"DP-1": {"layout": "columns_2", "gap": 0}}, "DP-1")
	cells = Config.setting_cells(s, size)
	return Runner.assert_eq(cells, [Rect2(0, 0, 960, 1080), Rect2(960, 0, 960, 1080)], "espacement nul : bord à bord")

func test_assign_window() -> Variant:
	var mpv := {"app_id": "mpv", "title": "film"}
	# Écran en « Wallpaper only » : passe à une fenêtre.
	var all := Config.assign_window({}, "DP-1", 0, mpv)
	var r = Runner.assert_eq(all["DP-1"], {"layout": "custom", "rects": [[0.0, 0.0, 1.0, 1.0]], "windows": [mpv]}, "fond seul -> une case plein écran")
	if r is String: return r
	all = Config.assign_window({"DP-1": {"layout": "custom", "rects": []}}, "DP-1", 0, mpv)
	r = Runner.assert_eq(all["DP-1"]["rects"], [[0.0, 0.0, 1.0, 1.0]], "libre vide -> une case plein écran")
	if r is String: return r
	# Case choisie remplacée, le reste du réglage gardé (cases au-delà comprises).
	var base := {"DP-1": {"layout": "columns_2", "gap": 8, "windows": [{"app_id": "a", "title": ""}, {"app_id": "b", "title": ""}, {"app_id": "c", "title": ""}]}}
	all = Config.assign_window(base, "DP-1", 1, mpv)
	r = Runner.assert_eq(all["DP-1"]["windows"], [{"app_id": "a", "title": ""}, mpv, {"app_id": "c", "title": ""}], "case 2 remplacée")
	if r is String: return r
	r = Runner.assert_eq(all["DP-1"]["gap"], 8, "espacement gardé")
	if r is String: return r
	r = Runner.assert_eq(base["DP-1"]["windows"][1], {"app_id": "b", "title": ""}, "réglage d'origine intact")
	if r is String: return r
	# Déplacée : quitte sa case exacte et celles où elle est affichée (correspondance par app_id).
	base = {"DP-1": {"layout": "columns_2", "windows": [mpv, {}]},
		"HDMI-A-1": {"layout": "single", "windows": [{"app_id": "mpv", "title": "ancien titre"}]}}
	all = Config.assign_window(base, "DP-1", 1, mpv, [["HDMI-A-1", 0]])
	r = Runner.assert_eq(all["DP-1"]["windows"], [{}, mpv], "déplacée sur le même écran")
	if r is String: return r
	r = Runner.assert_eq(all["HDMI-A-1"]["windows"], [{}], "retirée de l'autre écran")
	if r is String: return r
	# Case hors de la disposition : ramenée à la dernière.
	all = Config.assign_window({"DP-1": {"layout": "single"}}, "DP-1", 5, mpv)
	return Runner.assert_eq(all["DP-1"]["windows"], [mpv], "case bornée")

func test_resize_corner() -> Variant:
	var r0 := Rect2(0.2, 0.2, 0.4, 0.4) # bords 0.2 .. 0.6
	var cases := [
		[Config.Corner.TOP_LEFT, Vector2(0.1, 0.04), Rect2(0.1, 0.05, 0.5, 0.55), "haut-gauche : bas-droit fixe"],
		[Config.Corner.TOP_RIGHT, Vector2(0.9, 0.3), Rect2(0.2, 0.3, 0.7, 0.3), "haut-droit : bas-gauche fixe"],
		[Config.Corner.BOTTOM_LEFT, Vector2(-0.5, 1.5), Rect2(0.0, 0.2, 0.6, 0.8), "bas-gauche : borné à l'écran"],
		[Config.Corner.BOTTOM_RIGHT, Vector2(0.0, 0.0), Rect2(0.2, 0.2, 0.05, 0.05), "coin passé de l'autre côté : une case de grille"],
	]
	for c in cases:
		var got := Config.resize_corner(r0, c[0], c[1])
		var r = Runner.assert_true(got.position.is_equal_approx(c[2].position) and got.size.is_equal_approx(c[2].size), "%s (%s)" % [c[3], got])
		if r is String: return r
	return true

func test_rotation_des_cases() -> Variant:
	var left := Rect2(0, 0, 0.5, 1) # moitié gauche
	var cases := [
		[90, Rect2(0, 0, 1, 0.5), "tourné à droite : la gauche passe en haut"],
		[180, Rect2(0.5, 0, 0.5, 1), "à l'envers : la gauche passe à droite"],
		[270, Rect2(0, 0.5, 1, 0.5), "tourné à gauche : la gauche passe en bas"],
		[360, left, "un tour complet : inchangé"],
	]
	for c in cases:
		var got := Config.rotate_rect(left, c[0])
		var r = Runner.assert_true(got.position.is_equal_approx(c[1].position) and got.size.is_equal_approx(c[1].size), "%s (%s)" % [c[2], got])
		if r is String: return r
	var corner := Rect2(0.1, 0.2, 0.3, 0.4)
	var back: Rect2 = Config.reorient_rects(Config.reorient_rects([corner], 0, 90), 90, 0)[0]
	var r = Runner.assert_true(back.position.is_equal_approx(corner.position) and back.size.is_equal_approx(corner.size), "aller-retour : %s" % back)
	if r is String: return r
	r = Runner.assert_eq([Config.native_bottom_side(0), Config.native_bottom_side(90), Config.native_bottom_side(180), Config.native_bottom_side(270)],
		[SIDE_BOTTOM, SIDE_LEFT, SIDE_TOP, SIDE_RIGHT], "bas d'origine de la dalle")
	return r

func test_disposition_des_ecrans() -> Variant:
	var game := Vector2(1920, 1080)
	var sizes := {"DP-1": Vector2(1920, 1080), "HDMI-A-1": Vector2(1080, 1920)}
	# Sans position : à droite, les uns après les autres, en haut.
	var rects := Config.screen_rects(game, sizes, {})
	var r = Runner.assert_eq([rects[""], rects["DP-1"], rects["HDMI-A-1"]],
		[Rect2(0, 0, 1920, 1080), Rect2(1920, 0, 1920, 1080), Rect2(3840, 0, 1080, 1920)], "placement par défaut")
	if r is String: return r
	rects = Config.screen_rects(game, sizes, {"DP-1": {"position": [-1920, 0]}})
	r = Runner.assert_eq([rects["DP-1"], rects["HDMI-A-1"]], [Rect2(-1920, 0, 1920, 1080), Rect2(1920, 0, 1080, 1920)], "position enregistrée")
	if r is String: return r
	r = Runner.assert_eq([Config.screen_at(rects, Vector2(-1, 500)), Config.screen_at(rects, Vector2(10, 10)), Config.screen_at(rects, Vector2(-1, -1))],
		["DP-1", "", null], "écran sous un point")
	if r is String: return r
	var game_r := Rect2(0, 0, 1920, 1080)
	# Glissé près du bord droit de l'écran du jeu : collé, et aligné en haut.
	r = Runner.assert_eq(Config.attach_screen(Rect2(1950, 30, 1920, 1080), [game_r]), Vector2(1920, 0), "collé à droite, aligné")
	if r is String: return r
	r = Runner.assert_eq(Config.attach_screen(Rect2(2500, 400, 1920, 1080), [game_r]), Vector2(1920, 360), "loin : collé, sur la grille")
	if r is String: return r
	# En diagonale : collé par le bord le plus proche, avec au moins MIN_SHARED_EDGE en commun.
	r = Runner.assert_eq(Config.attach_screen(Rect2(2000, 1200, 1920, 1080), [game_r]), Vector2(1800, 1080), "coin : bord partagé minimal")
	if r is String: return r
	# Place prise par un autre écran : collé ailleurs, sans chevauchement.
	var b := Rect2(1920, 0, 1920, 1080)
	var c := Rect2(Config.attach_screen(Rect2(1950, 30, 1920, 1080), [game_r, b]), Vector2(1920, 1080))
	r = Runner.assert_true(c.intersection(game_r).get_area() == 0.0 and c.intersection(b).get_area() == 0.0
		and (Config.touching(c, game_r) or Config.touching(c, b)), "place prise : %s" % c)
	if r is String: return r
	# Écran de taille hors grille (1366 de large) : collé au bord de son voisin.
	r = Runner.assert_eq(Config.attach_screen(Rect2(1366 + 20, 0, 1920, 1080), [Rect2(0, 0, 1366, 768)]), Vector2(1366, 0), "taille hors grille")
	if r is String: return r
	# Position enregistrée détachée (réglage ancien) : recollée au chargement.
	var re := Config.screen_rects(Vector2(1920, 1080), {"DP-1": Vector2(1920, 1080)}, {"DP-1": {"position": [5000, 3000]}})
	r = Runner.assert_true(Config.touching(re["DP-1"], re[""]), "recollé : %s" % re["DP-1"])
	if r is String: return r
	# Reliés au jeu : C, collé seulement à B, ne l'est plus si B est retiré (déplacé).
	var rel := {"": game_r, "B": b, "C": Rect2(3840, 0, 1920, 1080)}
	r = Runner.assert_eq([Config.connected_screens(rel).size(), Config.connected_screens(rel, "B")], [3, [""]], "écrans reliés")
	if r is String: return r
	r = Runner.assert_eq(Config.position_of({"position": [12.4, "x"]}), null, "position illisible")
	if r is String: return r
	# Image d'une fenêtre dans sa case : réduite au ratio, centrée.
	var d := Config.displayed_rect(Rect2(0, 0, 1000, 1000), Vector2(1920, 1080))
	return Runner.assert_true(d.position.distance_to(Vector2(0, 218.75)) < 0.01 and d.size.distance_to(Vector2(1000, 562.5)) < 0.01, "zone affichée : %s" % d)

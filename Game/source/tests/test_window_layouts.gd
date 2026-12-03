extends Node
## Tests de scripts/main/window_layouts.gd : disposition des fenêtres retrouvée d'une session à l'autre.

const Runner = preload("res://tests/runner.gd")
const Layouts = preload("res://scripts/main/window_layouts.gd")
const SAVE := "user://test_window_layouts.json"

# ── Doublures ─────────────────────────────────────────────────────────────

class FakeCompositor extends Node:
	var parents: Dictionary = {}
	var sizes: Dictionary = {}
	func get_window_parent_id(id: int) -> int: return int(parents.get(id, -1))
	func set_window_size(id: int, w: int, h: int) -> void: sizes[id] = Vector2i(w, h)
	var pids: Dictionary = {}          # window_id -> pid
	var procs: Dictionary = {}         # pid -> process info
	var launched: Array = []
	func get_window_pid(id: int) -> int: return int(pids.get(id, -1))
	func get_process_info(pid: int) -> Dictionary: return procs.get(pid, {})
	func launch_app(cmd: String) -> void: launched.append(cmd)
	var closed: Array = []
	func close_window(id: int) -> void: closed.append(id)
	var jobs: Dictionary = {}          # pid du terminal -> [jobs]
	func get_terminal_jobs(pid: int) -> Array: return jobs.get(pid, [])

class FakeWin3D extends Node:
	var window_app_ids: Dictionary = {}
	var window_titles: Dictionary = {}
	var layouts: Dictionary = {}       # id -> layout renvoyé par get_window_layout
	var applied: Dictionary = {}       # id -> [xform, size, user_sized]
	var hidden: Dictionary = {}
	var is_moving := false
	var is_resizing := false
	func get_window_layout(id: int) -> Dictionary: return layouts.get(id, {})
	func apply_saved_layout(id: int, xform: Transform3D, size: Vector2, user_sized: bool) -> void:
		applied[id] = [xform, size, user_sized]
	func toggle_hide(id: int) -> void: hidden[id] = not hidden.get(id, false)

class FakeFocus extends Node:
	var focus_stack: Array = []
	func is_active() -> bool: return not focus_stack.is_empty()

class FakePins extends Node:
	var pinned: Dictionary = {}
	func is_pinned(id: int) -> bool: return pinned.has(id)
	func pin(id: int, _t: Texture2D) -> void: pinned[id] = true

var _nodes: Array = []

func _session(key := "lvl") -> Node:
	var c := FakeCompositor.new()
	var w := FakeWin3D.new()
	var f := FakeFocus.new()
	var p := FakePins.new()
	var l: Node = Layouts.new()
	_nodes.append_array([c, w, f, p, l])
	l.save_path = SAVE
	l.level_key = func() -> String: return key
	l.setup(c, w, f, p)
	return l

func _map(l: Node, id: int, app: String, title: String) -> void:
	l.win3d.window_app_ids[id] = app
	l.win3d.window_titles[id] = title
	l.on_window_created(id, null)

## Fenêtre d'une app relançable (processus `pid`, argv).
func _map_app(l: Node, id: int, app: String, title: String, pid: int, argv: Array, cwd := "") -> void:
	l.compositor.pids[id] = pid
	l.compositor.procs[pid] = {"argv": PackedStringArray(argv), "cwd": cwd, "exe": "/usr/bin/" + String(argv[0]), "comm": String(argv[0])}
	_map(l, id, app, title)

## Session suivante : nouvelles doublures, même fichier, apps de la session précédente relancées.
func _next_session(startup: Array = []) -> Node:
	_cleanup_nodes_only()
	var l := _session()
	l.reopen = func() -> bool: return true
	l.restore_session(startup)
	return l

func _layout(origin: Vector3, hidden := false) -> Dictionary:
	return {"transform": Transform3D(Basis.IDENTITY, origin), "size": Vector2(3, 2), "user_sized": true,
		"surface_size": Vector2(1280, 720), "hidden": hidden}

func _cleanup() -> void:
	for n in _nodes:
		if is_instance_valid(n):
			n.free()
	_nodes.clear()
	if FileAccess.file_exists(SAVE):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))

# ── Logique pure ───────────────────────────────────────────────────────────

func test_match_prefers_exact_title_then_inclusion_then_recent():
	var e := [
		{"uid": "a", "app_id": "kitty", "title": "zsh", "last_seen": 5},
		{"uid": "b", "app_id": "kitty", "title": "vim main.c", "last_seen": 1},
		{"uid": "c", "app_id": "kitty", "title": "htop", "last_seen": 9},
		{"uid": "d", "app_id": "firefox", "title": "zsh", "last_seen": 99},
	]
	var r: Variant = Runner.assert_eq(Layouts.match_entry(e, "kitty", "zsh", {}), 0, "titre identique")
	if r is String: return r
	r = Runner.assert_eq(Layouts.match_entry(e, "kitty", "main.c", {}), 1, "titre inclus")
	if r is String: return r
	r = Runner.assert_eq(Layouts.match_entry(e, "kitty", "bash", {}), 2, "sinon la plus récente")
	if r is String: return r
	r = Runner.assert_eq(Layouts.match_entry(e, "kitty", "zsh", {"a": true}), 2, "entrée déjà attribuée sautée")
	if r is String: return r
	return Runner.assert_eq(Layouts.match_entry(e, "gimp", "zsh", {}), -1, "autre app_id : aucune")

func test_trim_keeps_most_recent():
	var e: Array = []
	for i in 10:
		e.append({"uid": str(i), "last_seen": i})
	var kept := Layouts.trim_entries(e, 3)
	return Runner.assert_eq(kept.map(func(x): return x["uid"]), ["9", "8", "7"], "3 plus récentes")

func test_transform_round_trip_and_invalid():
	var t := Transform3D(Basis(Vector3.UP, 0.7), Vector3(1, 2, 3))
	var back: Variant = Layouts.array_to_transform(Layouts.transform_to_array(t))
	var r: Variant = Runner.assert_true(back is Transform3D and (back as Transform3D).is_equal_approx(t), "aller-retour")
	if r is String: return r
	r = Runner.assert_true(Layouts.array_to_transform([1, 2]) == null, "taille invalide")
	if r is String: return r
	var zero := [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3]
	return Runner.assert_true(Layouts.array_to_transform(zero) == null, "base dégénérée")

# ── Cycle complet : session 1 -> fichier -> session 2 ──────────────────────

func test_window_found_again_next_session():
	var l := _session()
	_map_app(l, 1, "mpv", "film.mkv", 100, ["mpv", "film.mkv"])
	l.win3d.layouts[1] = _layout(Vector3(4, 1, -2), true)
	l.pins.pinned[1] = true
	l.freeze_session()               # le jeu quitte

	var l2 := _next_session()
	_map(l2, 7, "mpv", "film.mkv")
	var applied: Array = l2.win3d.applied.get(7, [])
	var r: Variant = Runner.assert_true(not applied.is_empty() and (applied[0] as Transform3D).origin.is_equal_approx(Vector3(4, 1, -2)),
		"position restaurée")
	if r is String: _cleanup(); return r
	r = Runner.assert_eq(l2.compositor.sizes.get(7), Vector2i(1280, 720), "taille en pixels redemandée")
	if r is String: _cleanup(); return r
	r = Runner.assert_true(l2.win3d.hidden.get(7, false), "cachée comme avant")
	if r is String: _cleanup(); return r
	r = Runner.assert_true(not l2.pins.pinned.has(7), "épinglage attendu à la première image")
	if r is String: _cleanup(); return r
	l2.on_window_texture_updated(7, ImageTexture.new(), 10, 10)
	r = Runner.assert_true(l2.pins.pinned.has(7), "épinglée à la première image")
	_cleanup()
	return r

func test_two_windows_same_app_get_distinct_entries():
	var l := _session()
	_map_app(l, 1, "mpv", "a", 100, ["mpv", "a"])
	_map_app(l, 2, "mpv", "b", 101, ["mpv", "b"])
	l.win3d.layouts[1] = _layout(Vector3(1, 0, 0))
	l.win3d.layouts[2] = _layout(Vector3(2, 0, 0))
	l.freeze_session()

	var l2 := _next_session()
	_map(l2, 5, "mpv", "a")
	_map(l2, 6, "mpv", "b")
	var a: Vector3 = (l2.win3d.applied[5][0] as Transform3D).origin
	var b: Vector3 = (l2.win3d.applied[6][0] as Transform3D).origin
	var r: Variant = Runner.assert_true(a.is_equal_approx(Vector3(1, 0, 0)) and b.is_equal_approx(Vector3(2, 0, 0)),
		"chaque fenêtre retrouve SA place (départage par titre)")
	_cleanup()
	return r

func test_ignored_windows_and_inactive_cases():
	# Boîte de dialogue, app_id vide : rien n'est suivi. Niveau sans clé, option désactivée : pas de disposition
	# (la fenêtre reste suivie pour la reprise de session, cf. test_session_tracked_even_when_layout_disabled).
	var l := _session()
	l.compositor.parents[2] = 1
	_map(l, 2, "firefox", "Open file")
	_map(l, 3, "", "no app id")
	var r: Variant = Runner.assert_true(l._live.is_empty(), "dialogue et app_id vide ignorés")
	if r is String: _cleanup(); return r
	var l_lan := _session("")
	_map(l_lan, 4, "kitty", "zsh")
	r = Runner.assert_true(l_lan._data.is_empty(), "niveau reçu d'un hôte LAN : aucune disposition enregistrée")
	if r is String: _cleanup(); return r
	var l_off := _session()
	l_off.enabled = func() -> bool: return false
	_map(l_off, 5, "kitty", "zsh")
	r = Runner.assert_true(l_off._data.is_empty(), "option désactivée : aucune disposition enregistrée")
	_cleanup()
	return r

func test_no_snapshot_while_in_focus_or_moving():
	var l := _session()
	_map(l, 1, "kitty", "zsh")
	l.win3d.layouts[1] = _layout(Vector3(1, 0, 0))
	l._snapshot(1)
	l.win3d.layouts[1] = _layout(Vector3(9, 9, 9))
	l.focus.focus_stack = [1]
	l._snapshot(1)
	l.focus.focus_stack = []
	l.win3d.is_moving = true
	l._snapshot(1)
	var entry: Dictionary = l._find("lvl", l._live[1]["uid"])
	var r: Variant = Runner.assert_eq(entry["transform"].slice(9, 12), [1.0, 0.0, 0.0], "dernier état stable conservé")
	_cleanup()
	return r

func _cleanup_nodes_only() -> void:
	for n in _nodes:
		if is_instance_valid(n):
			n.free()
	_nodes.clear()

# ── windows_3d réel : relevé et restauration de la disposition ──────────────

const Windows3DScript := preload("res://scripts/windows/windows_3d.gd")

func test_windows_3d_layout_round_trip():
	var w3d := Node3D.new()
	w3d.set_script(Windows3DScript)
	var player := Node3D.new()
	player.name = "Player"
	var cam := Camera3D.new()
	cam.name = "Camera3D"
	player.add_child(cam)
	get_tree().root.add_child(player)
	get_tree().root.add_child(w3d)
	w3d.setup(null, player)
	w3d.on_window_mapped(3, "Test", "app")
	var xform := Transform3D(Basis(Vector3.UP, 1.2), Vector3(5, 2, -3))
	w3d.apply_saved_layout(3, xform, Vector2(2.5, 1.5), true)
	var lay: Dictionary = w3d.get_window_layout(3)
	var r: Variant = Runner.assert_true((lay["transform"] as Transform3D).is_equal_approx(xform), "transform restauré")
	if r is String: player.free(); w3d.free(); return r
	r = Runner.assert_eq(lay["size"], Vector2(2.5, 1.5), "taille monde restaurée")
	if r is String: player.free(); w3d.free(); return r
	r = Runner.assert_true(lay["user_sized"], "user_sized posé")
	if r is String: player.free(); w3d.free(); return r
	w3d.toggle_hide(3)
	r = Runner.assert_true(w3d.get_window_layout(3)["hidden"], "état caché relevé")
	player.free()
	w3d.free()
	return r

# ── Reprise de session ──────────────────────────────────────────────────────

func test_build_command_quotes_and_cwd():
	var cmd := Layouts.build_command({"argv": PackedStringArray(["kitty", "--title", "it's me"]), "cwd": "/home/a b"})
	var r: Variant = Runner.assert_eq(cmd, "cd '/home/a b' 2>/dev/null; exec 'kitty' '--title' 'it'\\''s me'", "guillemets et dossier")
	if r is String: return r
	var out := []
	OS.execute("sh", ["-c", "printf '%s|' " + cmd.split("exec ")[1]], out)
	r = Runner.assert_eq(out[0], "kitty|--title|it's me|", "le shell retrouve l'argv exact")
	if r is String: return r
	r = Runner.assert_eq(Layouts.build_command({"argv": PackedStringArray(["/app/bin/x"]), "flatpak_id": "org.x.Y", "cwd": ""}),
		"exec flatpak run 'org.x.Y'", "Flatpak relancé par son identifiant")
	return r

func test_launchable_excludes_satellite_and_game():
	var r: Variant = Runner.assert_true(Layouts.launchable({"argv": PackedStringArray(["kitty"]), "comm": "kitty", "exe": "/usr/bin/kitty"}, "/game"), "app normale")
	if r is String: return r
	r = Runner.assert_true(not Layouts.launchable({"argv": PackedStringArray(["xwayland-satellite", ":1"]), "comm": "xwayland-satell"}, "/game"), "satellite exclu")
	if r is String: return r
	r = Runner.assert_true(not Layouts.launchable({"argv": PackedStringArray(["/game"]), "exe": "/game"}, "/game"), "le jeu lui-même exclu")
	if r is String: return r
	return Runner.assert_true(not Layouts.launchable({}, "/game"), "processus disparu")

func test_session_commands_one_per_process_and_skip_startup():
	var session := [
		{"pid": 10, "cmd": "exec 'firefox'", "bin": "firefox"},
		{"pid": 10, "cmd": "exec 'firefox'", "bin": "firefox"},     # 2e fenêtre du même processus
		{"pid": 11, "cmd": "exec 'kitty'", "bin": "kitty"},
		{"pid": 12, "cmd": "exec 'kitty'", "bin": "kitty"},         # 2e processus kitty
		{"pid": 13, "cmd": "exec 'waybar'", "bin": "waybar"},
		{"pid": 14, "cmd": "exec flatpak run 'org.x.Y'", "bin": "org.x.Y"},
	]
	var cmds := Layouts.session_commands(session, ["waybar -c /x", "flatpak run org.x.Y"])
	return Runner.assert_eq(cmds, ["exec 'firefox'", "exec 'kitty'", "exec 'kitty'"],
		"un lancement par processus, startup apps non doublées")

func test_session_survives_quit_and_is_restored():
	var l := _session()
	l.reopen = func() -> bool: return true
	l.compositor.pids[1] = 100
	l.compositor.procs[100] = {"argv": PackedStringArray(["mpv"]), "cwd": "/tmp", "exe": "/usr/bin/mpv", "comm": "mpv"}
	_map(l, 1, "mpv", "film")
	l.compositor.pids[2] = 200
	l.compositor.procs[200] = {"argv": PackedStringArray(["firefox"]), "cwd": "", "exe": "/usr/lib/firefox/firefox", "comm": "firefox"}
	_map(l, 2, "firefox", "Mozilla Firefox")
	l.win3d.layouts[1] = _layout(Vector3(1, 0, 0))
	l.win3d.layouts[2] = _layout(Vector3(2, 0, 0))
	# Fermée PENDANT la partie : ne doit pas revenir.
	l.on_window_unmapped(2)
	# Le jeu quitte : session figée, puis shutdown_apps ferme kitty (unmap) sans la retirer.
	l.freeze_session()
	l.on_window_unmapped(1)
	l.save_now()
	_cleanup_nodes_only()

	var l2 := _session()
	l2.reopen = func() -> bool: return true
	var cmds: Array = l2.restore_session([])
	var r: Variant = Runner.assert_eq(cmds, ["cd '/tmp' 2>/dev/null; exec 'mpv'"], "seul mpv (ouvert à la fermeture) revient")
	if r is String: _cleanup(); return r
	r = Runner.assert_eq(l2.compositor.launched, cmds, "lancée par le compositeur")
	if r is String: _cleanup(); return r
	var l3 := _session()
	l3.reopen = func() -> bool: return false
	r = Runner.assert_eq(l3.restore_session([]), [], "option coupée : rien n'est relancé")
	_cleanup()
	return r

func test_session_tracked_even_when_layout_disabled():
	var l := _session("")                 # niveau d'hôte LAN : pas de disposition
	l.compositor.pids[1] = 100
	l.compositor.procs[100] = {"argv": PackedStringArray(["kitty"]), "cwd": "", "exe": "/usr/bin/kitty", "comm": "kitty"}
	_map(l, 1, "kitty", "zsh")
	l.freeze_session()
	return Runner.assert_eq(l._session.size(), 1, "app suivie pour la reprise de session")

func test_relaunched_app_gets_its_own_entries_whatever_its_title():
	# Session 1 : Firefox épinglée sur un onglet précis ; une autre fenêtre Firefox, plus récente et non
	# épinglée, a existé entre-temps (entrée concurrente).
	var l := _session()
	l.reopen = func() -> bool: return true
	l.compositor.pids[1] = 100
	l.compositor.procs[100] = {"argv": PackedStringArray(["firefox"]), "cwd": "", "exe": "/usr/lib/firefox/firefox", "comm": "firefox"}
	_map(l, 1, "firefox", "Galino - Twitch — Mozilla Firefox")
	l.win3d.layouts[1] = _layout(Vector3(7, 0, 0))
	l.pins.pinned[1] = true
	l._snapshot(1)
	l.compositor.pids[2] = 101
	l.compositor.procs[101] = {"argv": PackedStringArray(["firefox", "--new-window"]), "cwd": "", "exe": "/usr/lib/firefox/firefox", "comm": "firefox"}
	_map(l, 2, "firefox", "Galino - Twitch — Mozilla Firefox")
	l.win3d.layouts[2] = _layout(Vector3(1, 0, 0))
	l.on_window_unmapped(2)         # fermée pendant la partie, mais son entrée est la plus récente
	var e2: Dictionary = l._data["lvl"][1]
	e2["last_seen"] = int(e2.get("last_seen", 0)) + 1000
	l.freeze_session()
	_cleanup_nodes_only()

	var l2 := _session()
	l2.reopen = func() -> bool: return true
	l2.restore_session([])
	_map(l2, 9, "firefox", "Mozilla Firefox")    # titre de démarrage, avant restauration des onglets
	var applied: Array = l2.win3d.applied.get(9, [])
	var r: Variant = Runner.assert_true(not applied.is_empty() and (applied[0] as Transform3D).origin.is_equal_approx(Vector3(7, 0, 0)),
		"la fenêtre relancée reprend SA place, pas celle de l'entrée la plus récente")
	if r is String: _cleanup(); return r
	l2.on_window_texture_updated(9, ImageTexture.new(), 10, 10)
	r = Runner.assert_true(l2.pins.pinned.has(9), "et son épinglage")
	_cleanup()
	return r

# ── Terminaux et nouvelles fenêtres ─────────────────────────────────────────

func test_terminal_command_keeps_foreground_program():
	var job := {"cwd": "/home/a", "fg_argv": PackedStringArray(["cava"]), "fg_cwd": "/home/a/music"}
	var cmd := Layouts.terminal_command("/usr/bin/konsole", "konsole", job)
	var r: Variant = Runner.assert_eq(cmd,
		"cd '/home/a/music' 2>/dev/null; exec '/usr/bin/konsole' --workdir '/home/a/music' -e sh -c ''\\''cava'\\''; exec \"${SHELL:-sh}\"'",
		"konsole -e cava dans son dossier, puis le shell")
	if r is String: return r
	r = Runner.assert_eq(Layouts.terminal_command("kitty", "kitty", {"cwd": "/tmp", "fg_argv": PackedStringArray()}),
		"cd '/tmp' 2>/dev/null; exec 'kitty' --directory '/tmp'", "sans programme : juste le dossier")
	return r

func test_terminal_windows_relaunched_one_by_one_with_their_program():
	var l := _session()
	_map_app(l, 1, "org.kde.konsole", "cava", 300, ["konsole"])
	_map_app(l, 2, "org.kde.konsole", "~", 300, ["konsole"])     # 2e fenêtre du même processus Konsole
	l.compositor.jobs[300] = [{"cwd": "/a", "fg_argv": PackedStringArray(["cava"]), "fg_cwd": "/a"},
		{"cwd": "/b", "fg_argv": PackedStringArray(), "fg_cwd": ""}]
	l.win3d.layouts[1] = _layout(Vector3(1, 0, 0))
	l.win3d.layouts[2] = _layout(Vector3(2, 0, 0))
	l.freeze_session()
	var l2 := _next_session()
	var cmds: Array = l2.compositor.launched
	var r: Variant = Runner.assert_eq(cmds.size(), 2, "une relance par fenêtre de terminal")
	if r is String: _cleanup(); return r
	r = Runner.assert_true(String(cmds[0]).contains("cava") and String(cmds[0]).contains("'/a'"), "1re fenêtre : cava dans /a")
	if r is String: _cleanup(); return r
	r = Runner.assert_true(not String(cmds[1]).contains("cava") and String(cmds[1]).contains("'/b'"), "2e fenêtre : shell dans /b")
	_cleanup()
	return r

func test_new_window_is_not_placed_and_old_places_are_forgotten():
	var l := _session()
	_map_app(l, 1, "org.kde.konsole", "~", 300, ["konsole"])
	l.win3d.layouts[1] = _layout(Vector3(9, 9, 9))
	l._snapshot(1)
	l.on_window_unmapped(1)          # fermée pendant la partie : sa place est oubliée
	l.save_now()
	var l2 := _next_session()
	_map(l2, 4, "org.kde.konsole", "~")   # ouverte à la main par le joueur
	var r: Variant = Runner.assert_true(not l2.win3d.applied.has(4), "nouvelle fenêtre : placée normalement")
	if r is String: _cleanup(); return r
	var levels: Variant = JSON.parse_string(FileAccess.get_file_as_string(SAVE)).get("levels", {})
	var old := 0
	for k in levels:
		for e in levels[k]:
			if e.get("transform", []).slice(9, 12) == [9.0, 9.0, 9.0]:
				old += 1
	r = Runner.assert_eq(old, 0, "la place d'une fenêtre fermée en cours de partie n'est plus dans le fichier")
	_cleanup()
	return r

func test_expected_windows_expire():
	var l := _session()
	_map_app(l, 1, "mpv", "a", 100, ["mpv", "a"])
	l.win3d.layouts[1] = _layout(Vector3(1, 0, 0))
	l.freeze_session()
	var l2 := _next_session()
	l2._process(Layouts.EXPECT_WINDOW_SEC + 1.0)
	_map(l2, 5, "mpv", "a")          # revenue trop tard : traitée comme une nouvelle fenêtre
	var r: Variant = Runner.assert_true(not l2.win3d.applied.has(5), "attente expirée")
	_cleanup()
	return r

func test_startup_app_windows_get_their_place_without_relaunch():
	var l := _session()
	_map_app(l, 1, "waybar", "waybar", 100, ["waybar"])
	l.win3d.layouts[1] = _layout(Vector3(3, 0, 0))
	l.freeze_session()
	var l2 := _next_session(["waybar -c /x"])
	var r: Variant = Runner.assert_eq(l2.compositor.launched, [], "startup app pas relancée deux fois")
	if r is String: _cleanup(); return r
	_map(l2, 8, "waybar", "waybar")
	r = Runner.assert_true(l2.win3d.applied.has(8), "mais sa fenêtre retrouve sa place")
	_cleanup()
	return r

func test_firefox_resume_once_pref():
	var before := 'user_pref("a", 1);\nuser_pref("browser.sessionstore.resume_session_once", false);\nuser_pref("b", 2);\n\n'
	var after := Layouts.prefs_with_resume_once(before)
	var r: Variant = Runner.assert_eq(after, 'user_pref("a", 1);\nuser_pref("b", 2);\nuser_pref("browser.sessionstore.resume_session_once", true);\n',
		"ligne existante remplacée par true, à la fin")
	if r is String: return r
	return Runner.assert_eq(Layouts.prefs_with_resume_once(""), 'user_pref("browser.sessionstore.resume_session_once", true);\n', "prefs.js vide")

## Fermeture demandée par le joueur : la session est écrite dès la disparition de la fenêtre ; une disparition
## non demandée (app tuée à l'extinction) attend le délai habituel.
func test_user_close_is_saved_at_once():
	var l := _session()
	var c: FakeCompositor = l.compositor
	c.pids = {1: 100, 2: 200}
	c.procs = {100: {"argv": ["a"], "exe": "/usr/bin/a"}, 200: {"argv": ["b"], "exe": "/usr/bin/b"}}
	_map(l, 1, "a", "A")
	_map(l, 2, "b", "B")
	l.save_now()
	var count := func() -> int: return JSON.parse_string(FileAccess.get_file_as_string(SAVE))["session"].size()
	var before: int = count.call()
	l.on_window_unmapped(1)
	var unrequested: int = count.call()
	Layouts.request_close(c, 2)
	l.on_window_unmapped(2)
	var requested: int = count.call()
	var closed := c.closed.duplicate()
	_cleanup()
	var r: Variant = Runner.assert_eq([before, unrequested], [2, 2], "disparition non demandée : différée")
	if r is String: return r
	r = Runner.assert_eq(closed, [2], "fermeture transmise au compositeur")
	if r is String: return r
	return Runner.assert_eq(requested, 0, "fermeture demandée : enregistrée aussitôt")

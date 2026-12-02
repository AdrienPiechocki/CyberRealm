extends Node
## Tests de scripts/windows/focus/game_detect.gd : détection automatique d'une fenêtre « jeu ».

const Runner = preload("res://tests/runner.gd")
const GameDetect = preload("res://scripts/windows/focus/game_detect.gd")

func test_app_id_games():
	var r: Variant = Runner.assert_true(GameDetect.app_id_is_game("steam_app_1245620"), "jeu Steam")
	if r is String: return r
	r = Runner.assert_true(GameDetect.app_id_is_game("gamescope"), "gamescope")
	if r is String: return r
	r = Runner.assert_true(GameDetect.app_id_is_game("Cyberpunk2077.exe"), "exécutable Wine/Proton")
	if r is String: return r
	r = Runner.assert_true(not GameDetect.app_id_is_game("explorer.exe"), "utilitaire Wine")
	if r is String: return r
	r = Runner.assert_true(not GameDetect.app_id_is_game("firefox"), "navigateur")
	if r is String: return r
	return Runner.assert_true(not GameDetect.app_id_is_game(""), "app_id vide")

func test_caps_gamepad():
	# Manette : BTN_SOUTH (0x130 = bit 48 du mot de poids 4) et BTN_JOYSTICK absents du clavier.
	var pad := "1000000000000 0 0 0 0"
	var r: Variant = Runner.assert_true(GameDetect.caps_have_gamepad(pad), "BTN_GAMEPAD déclaré")
	if r is String: return r
	var joy := "100000000 0 0 0 0"  # bit 32 du mot 4 : 0x120 = 288 = 4*64 + 32
	r = Runner.assert_true(GameDetect.caps_have_gamepad(joy), "BTN_JOYSTICK déclaré")
	if r is String: return r
	var keyboard := "402000000 3803078f800d001 feffffdfffefffff fffffffffffffffe"
	r = Runner.assert_true(not GameDetect.caps_have_gamepad(keyboard), "clavier")
	if r is String: return r
	r = Runner.assert_true(not GameDetect.caps_have_gamepad(""), "vide")
	if r is String: return r
	return Runner.assert_true(not GameDetect.caps_have_gamepad("ffffffff"), "trop court : pas de bit 288")

func test_target_is_gamepad():
	var r: Variant = Runner.assert_true(GameDetect.target_is_gamepad("/dev/input/js0"), "js0")
	if r is String: return r
	r = Runner.assert_true(not GameDetect.target_is_gamepad("/dev/input/mice"), "mice")
	if r is String: return r
	r = Runner.assert_true(not GameDetect.target_is_gamepad("/dev/null"), "hors /dev/input")
	if r is String: return r
	return Runner.assert_true(not GameDetect.target_is_gamepad("/dev/input/event999999"), "event inexistant")

func test_probe_without_process():
	var p := GameDetect.probe(-1, "")
	var r: Variant = Runner.assert_true(not p["game"] and not p["pad"], "pas de processus : pas un jeu")
	if r is String: return r
	p = GameDetect.probe(-1, "steam_app_7")
	return Runner.assert_true(p["game"] and not p["pad"], "app_id seul : jeu sans manette")

func test_process_tree_self():
	var pid := OS.get_process_id()
	var t := GameDetect.process_tree(pid)
	return Runner.assert_true(t[0] == pid and t.size() <= GameDetect.MAX_PROCS, "racine en premier, borné")

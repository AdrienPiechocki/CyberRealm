extends Node
## Tests : réglages système du menu pause (scripts/system_config.gd).

const Runner := preload("res://tests/runner.gd")
const SystemConfig := preload("res://scripts/system_config.gd")

func test_format_et_parse_mode() -> Variant:
	var r = Runner.assert_eq(SystemConfig.format_mode(2560, 1440, 165.003186), "2560x1440@165.00", "WxH@Hz")
	if r is String: return r
	r = Runner.assert_eq(SystemConfig.format_mode(1920, 1080), "1920x1080", "sans fréquence")
	if r is String: return r
	r = Runner.assert_eq(SystemConfig.format_mode(0, 0, 60.0), "", "automatique")
	if r is String: return r
	var m := SystemConfig.parse_mode("1920x1080@59.94")
	r = Runner.assert_eq([m["width"], m["height"]], [1920, 1080], "taille lue")
	if r is String: return r
	r = Runner.assert_approx(m["refresh"], 59.94, 0.001, "fréquence lue")
	if r is String: return r
	return Runner.assert_true(SystemConfig.parse_mode("n'importe quoi").is_empty(), "invalide -> {}")

func test_group_modes() -> Variant:
	var g := SystemConfig.group_modes([
		{"width": 1920, "height": 1080, "refresh": 60.0},
		{"width": 2560, "height": 1440, "refresh": 60.0001},
		{"width": 2560, "height": 1440, "refresh": 165.0032},
		{"width": 2560, "height": 1440, "refresh": 60.0},
	])
	var r = Runner.assert_eq(g.size(), 2, "deux résolutions")
	if r is String: return r
	r = Runner.assert_eq([g[0]["width"], g[0]["height"]], [2560, 1440], "la plus grande d'abord")
	if r is String: return r
	return Runner.assert_eq(g[0]["rates"], [165.0, 60.0], "fréquences décroissantes, doublons fusionnés")

func test_update_kms_env_garde_les_autres_lignes() -> Variant:
	var src := "# commentaire\nCYBERREALM_KMS_LOGOUT_DELAY=5\nexport CYBERREALM_KMS_MODE=800x600\nCYBERREALM_KMS_OUTPUT=HDMI-A-1\n"
	var out := SystemConfig.update_kms_env(src, "DP-1", "2560x1440@165.00")
	var r = Runner.assert_eq(out, "# commentaire\nCYBERREALM_KMS_LOGOUT_DELAY=5\nCYBERREALM_KMS_OUTPUT='DP-1'\nCYBERREALM_KMS_MODE='2560x1440@165.00'\n", "clés remplacées")
	if r is String: return r
	return Runner.assert_eq(SystemConfig.update_kms_env(out, "", ""), "# commentaire\nCYBERREALM_KMS_LOGOUT_DELAY=5\n", "automatique : clés retirées")

func test_noms_et_expansion() -> Variant:
	var r = Runner.assert_true(SystemConfig.is_valid_env_name("QT_SCALE_FACTOR") and not SystemConfig.is_valid_env_name("1A") \
		and not SystemConfig.is_valid_env_name("A-B") and not SystemConfig.is_valid_env_name(""), "validation des noms")
	if r is String: return r
	var env := func(n: String) -> String: return {"HOME": "/home/u", "PATH": "/usr/bin"}.get(n, "")
	r = Runner.assert_eq(SystemConfig.expand_env("$HOME/bin:${PATH}:$NOPE:x", env), "/home/u/bin:/usr/bin::x", "expansion")
	if r is String: return r
	return Runner.assert_eq(SystemConfig.launch_env_text({"A": "it's"}).split("\n")[1], "export A='it'\\''s'", "échappement shell")

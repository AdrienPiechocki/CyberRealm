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

func test_kms_env_vars_lit_les_ajouts_manuels() -> Variant:
	var src := "# c\nCYBERREALM_KMS_MODE='1920x1080'\nexport CYBERREALM_VOICE_DEBUG=1\nA='x y' # note\nexport B=\"$HOME/b c\"\nC=2\nexport C\nD=1 E=2\n"
	var v := SystemConfig.kms_env_vars(src)
	var r: Variant = Runner.assert_eq(v.keys(), ["CYBERREALM_VOICE_DEBUG", "A", "B", "C"], "clés d'écran et lignes complexes ignorées")
	if r is String: return r
	r = Runner.assert_eq([v["A"]["value"], v["A"]["literal"], v["A"]["exported"]], ["x y", true, false], "apostrophes")
	if r is String: return r
	r = Runner.assert_eq([v["B"]["value"], v["B"]["literal"], v["B"]["exported"]], ["$HOME/b c", false, true], "guillemets")
	if r is String: return r
	return Runner.assert_true(v["C"]["exported"], "export séparé")

func test_replace_kms_var_garde_le_reste() -> Variant:
	var src := "# c\nA=1\nB=2\nexport A=3\n"
	var line := SystemConfig.kms_env_line("A", "$HOME/\"q\"", false)
	var r: Variant = Runner.assert_eq(line, "export A=\"$HOME/\\\"q\\\"\"", "expansion conservée, guillemets échappés")
	if r is String: return r
	r = Runner.assert_eq(SystemConfig.replace_kms_var(src, "A", line), "# c\nB=2\n" + line + "\n", "remplacée à la dernière place")
	if r is String: return r
	r = Runner.assert_eq(SystemConfig.replace_kms_var(src, "A", ""), "# c\nB=2\n", "supprimée")
	if r is String: return r
	var quoted := SystemConfig.kms_env_line("Q", "l'été", true)
	return Runner.assert_eq(SystemConfig.parse_kms_line(quoted).get("value"), "l'été", "aller-retour entre apostrophes")

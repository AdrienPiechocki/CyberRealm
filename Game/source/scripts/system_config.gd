extends RefCounted
## Réglages système du menu pause : écran/mode de la session KMS et variables
## d'environnement des applications. Fonctions pures (testées dans
## tests/test_system_config.gd) ; l'interface est dans ui/pause/page_system.gd.

# ── Écran (session KMS) ──────────────────────────────────────────────
# La session « CyberRealm (KMS) » (cyberrealm-kms-session, généré par
# install.sh) source ce fichier avant de lancer le jeu ; le driver Godot `kms`
# lit CYBERREALM_KMS_OUTPUT (« DP-1 ») et CYBERREALM_KMS_MODE (« WxH[@Hz] »)
# une seule fois, au démarrage.

const KMS_OUTPUT_KEY := "CYBERREALM_KMS_OUTPUT"
const KMS_MODE_KEY := "CYBERREALM_KMS_MODE"

static func kms_env_path() -> String:
	var cfg := OS.get_environment("XDG_CONFIG_HOME")
	if cfg == "":
		cfg = OS.get_environment("HOME").path_join(".config")
	return cfg.path_join("cyberrealm/kms.env")

## « WxH » ou « WxH@Hz » (fréquence à 2 décimales, le driver prend la plus
## proche) ; "" si width <= 0 (mode automatique).
static func format_mode(width: int, height: int, refresh: float = 0.0) -> String:
	if width <= 0 or height <= 0:
		return ""
	if refresh <= 0.0:
		return "%dx%d" % [width, height]
	return "%dx%d@%.2f" % [width, height, refresh]

## {width, height, refresh} d'une valeur de CYBERREALM_KMS_MODE ({} si invalide).
static func parse_mode(mode: String) -> Dictionary:
	var parts := mode.strip_edges().split("@")
	var wh := parts[0].split("x")
	if wh.size() != 2 or not wh[0].is_valid_int() or not wh[1].is_valid_int():
		return {}
	var refresh := 0.0
	if parts.size() > 1 and parts[1].is_valid_float():
		refresh = parts[1].to_float()
	return {"width": wh[0].to_int(), "height": wh[1].to_int(), "refresh": refresh}

## Résolutions distinctes d'une sortie, de la plus grande à la plus petite :
## [{width, height, rates: [Hz décroissants, sans doublon à 0,01 Hz près]}].
static func group_modes(modes: Array) -> Array:
	var by_size := {}
	for m in modes:
		var key := Vector2i(int(m["width"]), int(m["height"]))
		if not by_size.has(key):
			by_size[key] = []
		var hz := snappedf(float(m["refresh"]), 0.01)
		if not by_size[key].has(hz):
			by_size[key].append(hz)
	var sizes: Array = by_size.keys()
	sizes.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return a.x * a.y > b.x * b.y if a.x * a.y != b.x * b.y else a.x > b.x)
	var out := []
	for s in sizes:
		var rates: Array = by_size[s]
		rates.sort()
		rates.reverse()
		out.append({"width": s.x, "height": s.y, "rates": rates})
	return out

## Texte de kms.env avec nos deux clés remplacées (absentes si vides), les
## autres lignes de l'utilisateur conservées.
static func update_kms_env(text: String, output: String, mode: String) -> String:
	var lines := []
	for line in text.split("\n"):
		var t := line.strip_edges()
		if t.begins_with("export "):
			t = t.substr(7).strip_edges()
		if t.begins_with(KMS_OUTPUT_KEY + "=") or t.begins_with(KMS_MODE_KEY + "="):
			continue
		lines.append(line)
	while not lines.is_empty() and String(lines[-1]).strip_edges() == "":
		lines.pop_back()
	if output != "":
		lines.append("%s=%s" % [KMS_OUTPUT_KEY, shell_quote(output)])
	if mode != "":
		lines.append("%s=%s" % [KMS_MODE_KEY, shell_quote(mode)])
	return "\n".join(lines) + "\n" if not lines.is_empty() else ""

static func write_kms_env(output: String, mode: String) -> Error:
	return save_kms_env_text(update_kms_env(read_kms_env(), output, mode))

static func read_kms_env() -> String:
	var path := kms_env_path()
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""

# Lignes « [export ] NOM=valeur » : valeur nue, "…" ou '…', commentaire final
# permis. Les lignes plus complexes (plusieurs affectations, $(…) nu…) ne sont
# pas reconnues : ni affichées, ni touchées.
const _KMS_LINE := "^\\s*(export\\s+)?([A-Za-z_][A-Za-z0-9_]*)=(?:'((?:[^']|'\\\\'')*)'|\"((?:[^\"\\\\]|\\\\.)*)\"|([^\\s'\"#;&|<>()]*))\\s*(?:\\s#.*)?$"

## {name, value, literal (entre apostrophes : pas d'expansion), exported} d'une
## ligne de kms.env ; {} si ce n'est pas une affectation simple. Entre
## guillemets ou nue, la valeur est rendue telle qu'écrite (échappements compris).
static func parse_kms_line(line: String) -> Dictionary:
	var m := RegEx.create_from_string(_KMS_LINE).search(line.strip_edges(false, true))
	if m == null:
		return {}
	var literal := m.get_start(3) >= 0
	var value := m.get_string(3).replace("'\\''", "'") if literal else m.get_string(4) + m.get_string(5)
	return {"name": m.get_string(2), "value": value, "literal": literal, "exported": m.get_string(1) != ""}

## Variables écrites à la main dans kms.env (hors clés d'écran, réglées par la
## page Display) : {NOM: {value, literal, exported}}. La dernière affectation
## l'emporte ; « export NOM » seul ailleurs dans le fichier compte aussi.
static func kms_env_vars(text: String) -> Dictionary:
	var out := {}
	var exported := {}
	var bare_export := RegEx.create_from_string("^export((?:\\s+[A-Za-z_][A-Za-z0-9_]*)+)\\s*(?:#.*)?$")
	for line in text.split("\n"):
		var e := bare_export.search(line.strip_edges())
		if e != null:
			for n in e.get_string(1).replace("\t", " ").split(" ", false):
				exported[n] = true
			continue
		var v := parse_kms_line(line)
		if v.is_empty() or v["name"] == KMS_OUTPUT_KEY or v["name"] == KMS_MODE_KEY:
			continue
		if v["exported"]:
			exported[v["name"]] = true
		out[v["name"]] = {"value": v["value"], "literal": v["literal"]}
	for n in out:
		out[n]["exported"] = exported.has(n)
	return out

## Ligne « export NOM=… » : apostrophes si la valeur est littérale ou sans « $ »,
## sinon guillemets (expansion conservée).
static func kms_env_line(name: String, value: String, literal: bool) -> String:
	if literal or not value.contains("$"):
		return "export %s=%s" % [name, shell_quote(value)]
	var escaped := ""
	var i := 0
	while i < value.length():
		if value[i] == "\\":
			escaped += value.substr(i, 2) if i + 1 < value.length() else "\\\\"
			i += 2
			continue
		escaped += "\\\"" if value[i] == "\"" else value[i]
		i += 1
	return "export %s=\"%s\"" % [name, escaped]

## Texte de kms.env où les affectations de `old_name` sont remplacées par
## `new_line`, à la place de la dernière ("" = supprimées). Le reste est conservé.
static func replace_kms_var(text: String, old_name: String, new_line: String) -> String:
	var lines := Array(text.split("\n"))
	var found: Array[int] = []
	for i in lines.size():
		if parse_kms_line(lines[i]).get("name", "") == old_name:
			found.append(i)
	if found.is_empty():
		return text
	found.reverse()
	for n in found.size():
		if n == 0 and new_line != "":
			lines[found[n]] = new_line
		else:
			lines.remove_at(found[n])
	return "\n".join(lines)

static func save_kms_env_text(text: String) -> Error:
	var path := kms_env_path()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var w := FileAccess.open(path, FileAccess.WRITE)
	if w == null:
		return FileAccess.get_open_error()
	w.store_string(text)
	return OK

## Valeur entre apostrophes pour un shell (kms.env, cyberrealm-app-env).
static func shell_quote(v: String) -> String:
	return "'" + v.replace("'", "'\\''") + "'"

# ── Variables d'environnement des applications ───────────────────────

static func is_valid_env_name(name: String) -> bool:
	var re := RegEx.create_from_string("^[A-Za-z_][A-Za-z0-9_]*$")
	return re.search(name) != null

## Remplace $VAR et ${VAR} par l'environnement du jeu (PATH=$HOME/bin:$PATH).
## `env` : Callable(nom) -> valeur, OS.get_environment par défaut.
static func expand_env(value: String, env: Callable = Callable()) -> String:
	if not env.is_valid():
		env = func(n: String) -> String: return OS.get_environment(n)
	var re := RegEx.create_from_string("\\$(?:\\{([A-Za-z_][A-Za-z0-9_]*)\\}|([A-Za-z_][A-Za-z0-9_]*))")
	var out := ""
	var last := 0
	for m in re.search_all(value):
		out += value.substr(last, m.get_start() - last)
		var name := m.get_string(1) if m.get_string(1) != "" else m.get_string(2)
		out += String(env.call(name))
		last = m.get_end()
	return out + value.substr(last)

## Fichier lu par cyberrealm-launch (apps lancées depuis le bureau dans le
## jeu) : mêmes variables que les apps lancées par le jeu.
static func launch_env_path() -> String:
	return OS.get_environment("XDG_RUNTIME_DIR").path_join("cyberrealm-app-env")

static func launch_env_text(vars: Dictionary) -> String:
	var text := "# Généré par CyberRealm (menu pause > General > Environment Variables).\n"
	for k in vars:
		text += "export %s=%s\n" % [k, shell_quote(String(vars[k]))]
	return text

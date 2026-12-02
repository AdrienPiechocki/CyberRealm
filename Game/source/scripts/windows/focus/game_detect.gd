extends RefCounted
## Détection automatique d'une fenêtre « jeu » (radial fermé, binds manette rendus à l'application).
##
## Trois signaux, du plus sûr au plus indirect :
##  1. le pointeur est verrouillé par l'application (FPS) : géré par focus_mode, pas ici ;
##  2. le processus de la fenêtre (ou l'un de ses descendants) tient une manette ouverte
##     (/dev/input/jsN ou eventN dont les capacités contiennent BTN_GAMEPAD / BTN_JOYSTICK) ;
##  3. l'app_id est celui d'un lanceur de jeux (Steam, gamescope, exécutable Windows sous Wine/Proton).
## Le résultat est recalculé périodiquement par focus_mode : une fenêtre qui lâche sa manette redevient
## une fenêtre ordinaire, sans action de l'utilisateur.

const BTN_JOYSTICK := 0x120
const BTN_GAMEPAD := 0x130
## Descendants examinés au plus (un jeu Wine/Proton tient parfois sa manette dans un processus fils).
const MAX_PROCS := 48

## Vrai si l'app_id est celui d'un jeu lancé via Steam / gamescope / Wine-Proton.
static func app_id_is_game(app_id: String) -> bool:
	var a := app_id.to_lower()
	if a.begins_with("steam_app_") or a.begins_with("gamescope"):
		return true
	# Wine / Proton : la classe est le nom de l'exécutable. Les utilitaires Wine ne sont pas des jeux.
	if a.ends_with(".exe"):
		return not (a in ["explorer.exe", "winecfg.exe", "regedit.exe", "notepad.exe", "control.exe", "taskmgr.exe",
			"winefile.exe", "wineboot.exe", "uninstaller.exe", "iexplore.exe"])
	return false

## `caps` : contenu de /sys/class/input/eventN/device/capabilities/key (mots hexadécimaux de 64 bits,
## poids fort en premier). Vrai si le périphérique déclare des boutons de manette.
static func caps_have_gamepad(caps: String) -> bool:
	var words := caps.strip_edges().split(" ", false)
	return _caps_bit(words, BTN_GAMEPAD) or _caps_bit(words, BTN_JOYSTICK)

static func _caps_bit(words: PackedStringArray, bit: int) -> bool:
	var idx := words.size() - 1 - bit / 64
	if idx < 0:
		return false
	return (words[idx].hex_to_int() >> (bit % 64)) & 1 == 1

## Vrai si `target` (cible d'un lien de /proc/<pid>/fd) est un périphérique de manette.
static func target_is_gamepad(target: String) -> bool:
	var node := target.get_file()
	if not target.begins_with("/dev/input/"):
		return false
	if node.begins_with("js") and node.substr(2).is_valid_int():
		return true
	if node.begins_with("event") and node.substr(5).is_valid_int():
		var path := "/sys/class/input/%s/device/capabilities/key" % node
		return FileAccess.file_exists(path) and caps_have_gamepad(FileAccess.get_file_as_string(path))
	return false

## Le processus tient-il une manette ouverte ?
static func pid_has_gamepad(pid: int) -> bool:
	var d := DirAccess.open("/proc/%d/fd" % pid)
	if d == null:
		return false
	for f in d.get_files():
		var target := d.read_link(f)
		if target.begins_with("/dev/input/") and target_is_gamepad(target):
			return true
	return false

## `pid` et ses descendants (au plus MAX_PROCS), `pid` en premier.
static func process_tree(pid: int) -> Array[int]:
	var out: Array[int] = [pid]
	var i := 0
	while i < out.size() and out.size() < MAX_PROCS:
		var p := out[i]
		i += 1
		var tasks := DirAccess.open("/proc/%d/task" % p)
		if tasks == null:
			continue
		for t in tasks.get_directories():
			var kids := FileAccess.get_file_as_string("/proc/%d/task/%s/children" % [p, t]).strip_edges()
			for k in kids.split(" ", false):
				if k.is_valid_int() and out.size() < MAX_PROCS and not out.has(int(k)):
					out.append(int(k))
	return out

## Manette ouverte par la fenêtre (processus + descendants).
static func window_has_gamepad(pid: int) -> bool:
	if pid <= 0:
		return false
	for p in process_tree(pid):
		if pid_has_gamepad(p):
			return true
	return false

## Sonde complète d'une fenêtre : {"game": bool, "pad": bool}. `pad` : manette tenue par l'application,
## les binds manette du mode focus doivent alors lui être rendus même sans verrouillage du pointeur.
static func probe(pid: int, app_id: String) -> Dictionary:
	var pad := window_has_gamepad(pid)
	return {"game": pad or app_id_is_game(app_id), "pad": pad}

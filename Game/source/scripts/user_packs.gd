extends Node
## Monte au démarrage les packs utilisateur de ~/.config/cyberrealm/user/
## (XDG_CONFIG_HOME respecté) : chaque *.pck / *.zip qui s'y trouve ajoute ses
## fichiers à res://, donc des niveaux, avatars, assets et scripts sous
## res://user/… sont vus exactement comme ceux d'un projet cloné (catalogue des
## niveaux, avatar custom, baking LAN). Les packs se fabriquent avec
## export_user_pack.sh (éditeur Godot, sans compiler le jeu).
##
## Autoload : doit passer avant tout scan de res://user/. replace_files=false :
## un pack ne peut pas écraser un fichier du jeu, seulement en ajouter.

const PACK_EXTS := ["pck", "zip"]

static func user_dir() -> String:
	var cfg := OS.get_environment("XDG_CONFIG_HOME")
	if cfg == "":
		cfg = OS.get_environment("HOME").path_join(".config")
	return cfg.path_join("cyberrealm/user")

static func find_packs(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	var d := DirAccess.open(dir)
	if d == null:
		return out
	for f in d.get_files():
		if f.get_extension().to_lower() in PACK_EXTS:
			out.append(dir.path_join(f))
	out.sort()
	return out

func _init() -> void:
	var dir := user_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	for p in find_packs(dir):
		if ProjectSettings.load_resource_pack(p, false):
			print("[user_packs] mounted ", p)
		else:
			push_warning("[user_packs] cannot mount %s" % p)

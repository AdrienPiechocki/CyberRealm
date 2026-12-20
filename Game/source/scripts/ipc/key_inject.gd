class_name KeyInject
extends RefCounted
## Planification de séquences de touches pour `cyberrealm-exec key|type`.
##
## Pur calcul (aucun accès au compositor) : renvoie la liste des événements
## [keycode_physique, pressed] à passer à forward_keyboard_key(), en tenant
## compte du layout clavier actif (VirtualKeyboard.LAYOUTS : position physique
## -> caractère normal / avec shift). Les caractères qui exigent AltGr (ex. "@"
## en AZERTY) ne sont pas tapables : la requête échoue AVANT d'envoyer quoi que ce soit.

const SPECIAL := {
	"tab": KEY_TAB, "enter": KEY_ENTER, "return": KEY_ENTER, "esc": KEY_ESCAPE,
	"escape": KEY_ESCAPE, "space": KEY_SPACE, "backspace": KEY_BACKSPACE,
	"delete": KEY_DELETE, "insert": KEY_INSERT, "up": KEY_UP, "down": KEY_DOWN,
	"left": KEY_LEFT, "right": KEY_RIGHT, "pageup": KEY_PAGEUP,
	"pagedown": KEY_PAGEDOWN, "home": KEY_HOME, "end": KEY_END,
}
const MODS := {"ctrl": KEY_CTRL, "control": KEY_CTRL, "shift": KEY_SHIFT, "alt": KEY_ALT}


## {"kc": int, "shift": bool} pour un caractère, {} s'il n'est pas tapable.
static func find_char(layout: Dictionary, ch: String) -> Dictionary:
	if ch == " ":
		return {"kc": KEY_SPACE, "shift": false}
	if ch == "\n":
		return {"kc": KEY_ENTER, "shift": false}
	for kc in layout:
		if typeof(kc) != TYPE_INT:
			continue  # entrée "label"
		var d: Dictionary = layout[kc]
		if d.get("n", "") == ch:
			return {"kc": kc, "shift": false}
		if d.get("s", "") == ch:
			return {"kc": kc, "shift": true}
	return {}


static func _tap(events: Array, kc: int, shift: bool) -> void:
	if shift:
		events.append([KEY_SHIFT, true])
	events.append([kc, true])
	events.append([kc, false])
	if shift:
		events.append([KEY_SHIFT, false])


## Texte -> événements. {"ok": bool, "events": Array, "error": String}
static func plan_type(text: String, layout: Dictionary) -> Dictionary:
	var events := []
	for ch in text:
		var info := find_char(layout, ch)
		if info.is_empty():
			return {"ok": false, "events": [], "error": "caractère non tapable avec ce layout : '%s'" % ch}
		_tap(events, info.kc, info.shift)
	return {"ok": true, "events": events, "error": ""}


## Combinaison ("ctrl+shift+Tab", "F5", "ctrl+k", "alt+3") -> événements.
static func plan_key(combo: String, layout: Dictionary) -> Dictionary:
	var parts := combo.strip_edges().split("+", false)
	if parts.is_empty():
		return {"ok": false, "events": [], "error": "combinaison vide"}
	var mods: Array = []
	for p in parts.slice(0, parts.size() - 1):
		var m := String(p).to_lower()
		if not MODS.has(m):
			return {"ok": false, "events": [], "error": "modificateur inconnu : %s" % p}
		if not mods.has(MODS[m]):
			mods.append(MODS[m])
	var name := String(parts[parts.size() - 1]).to_lower()
	var kc := -1
	var shift := false
	if SPECIAL.has(name):
		kc = SPECIAL[name]
	elif name.length() >= 2 and name[0] == "f" and name.substr(1).is_valid_int() \
			and int(name.substr(1)) >= 1 and int(name.substr(1)) <= 12:
		kc = KEY_F1 + int(name.substr(1)) - 1
	elif name.length() == 1 and name.is_valid_int():
		# Chiffre dans une combinaison = touche physique de la rangée des chiffres, sans shift
		# (alt+3 = Alt + touche « 3 », y compris en AZERTY où elle donne « " » sans shift).
		kc = KEY_0 + int(name)
	elif name.length() == 1:
		var info := find_char(layout, name)
		if not info.is_empty():
			kc = info.kc
			shift = info.shift
	if kc < 0:
		return {"ok": false, "events": [], "error": "touche inconnue : %s" % parts[parts.size() - 1]}
	if shift and not mods.has(KEY_SHIFT):
		mods.append(KEY_SHIFT)
	var events := []
	for m in mods:
		events.append([m, true])
	events.append([kc, true])
	events.append([kc, false])
	mods.reverse()
	for m in mods:
		events.append([m, false])
	return {"ok": true, "events": events, "error": ""}

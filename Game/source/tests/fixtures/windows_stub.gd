extends Node3D
## Stub de `windows_3d.gd` pour les tests du mode focus.
## `focus_mode.gd` lit `windows.quads`, `windows.get_quad_info`, `windows.get_window_image`.

var window_titles: Dictionary = {}
var window_server_side: Dictionary = {}
var quads: Dictionary = {}
# _activate_window écrit focused_window_id AVANT de retirer la barre de titre :
# si cette propriété manque, l'écriture échoue et interrompt la fonction.
var focused_window_id: int = -1
## Popups xdg (popup_id -> info) : lu par focus_mode (_refresh_popups, overlays).
var popup_parent_info: Dictionary = {}

func ensure_quad(id: int, title: String, app_id: String, size: Vector2) -> void:
	window_titles[id] = title
	window_server_side[id] = app_id
	# Créer un noeud factice pour représenter le quad
	var q := Node3D.new()
	add_child(q)
	quads[id] = q

func get_quad_info(id: int) -> Dictionary:
	return {
		"surface_size": Vector2(800, 600),
		"content_size": Vector2(800, 600),
		"frame_size": Vector2(800, 600),
		"visible_half_extent": Vector2(400, 300),
		"visual_center": Vector3(0, 0, 0),
		"is_popup": false,
	}

func get_window_image(_id: int) -> Image:
	return Image.new()

func set_fullscreen_quad(_id: int, _fs: bool) -> void:
	pass

# ── Membres de windows_3d.gd lus SANS has_method par focus_mode.gd et
# focus/*.gd : s'il en manque un, l'appel lève une erreur qui interrompt la
# fonction appelante (enter_focus, _activate_window…) et les tests échouent
# loin de la vraie cause.

## Popups xdg rendus en 3D (popup_id -> MeshInstance3D) : focus/popups.gd.
var popup_quads: Dictionary = {}
## Quads gelés pendant le focus (wid -> true) : focus_mode.gd les remplit.
var focus_frozen: Dictionary = {}
## Appels de release_focus_frozen, pour les tests qui voudraient les vérifier.
var released_frozen: Array = []

func release_focus_frozen(id: int, refit: bool) -> void:
	focus_frozen.erase(id)
	released_frozen.append({"id": id, "refit": refit})

func bar_title(wid: int) -> String:
	return String(window_titles.get(wid, ""))

func set_quad_visible(id: int, visible: bool) -> void:
	if quads.has(id) and is_instance_valid(quads[id]):
		(quads[id] as Node3D).visible = visible

func toggle_hide(id: int) -> void:
	if quads.has(id):
		(quads[id] as Node3D).visible = not (quads[id] as Node3D).visible

func copy_window_basis(_from_id: int, _to_id: int) -> void:
	pass

## -1 = inconnu, comme windows_3d.gd tant qu'aucune sonde n'a conclu.
func get_window_translucent(_wid: int) -> int:
	return -1

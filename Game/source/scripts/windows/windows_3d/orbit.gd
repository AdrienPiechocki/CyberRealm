extends Node
## Fenêtres en orbite du joueur (bind orbit_window, Super+O ; orbit_group, Super+Maj+O, pour tout un groupe de
## fenêtres collées, qui garde sa forme : chaque fenêtre a le même déplacement) : elles suivent la
## position globale du joueur (décalage monde constant, saut compris) mais pas
## sa rotation — leur orientation ne change pas, on peut en faire le tour.
##
## Module de Windows3D (nœud enfant « Orbit »), créé par la façade : l'état partagé vit dans la façade
## (`w3d`), l'état propre au module vit ici.
##
## Mise à jour au tick physique, APRÈS celui du joueur (process_physics_priority) :
## avec physics_interpolation, joueur et fenêtres sont alors interpolés entre les
## mêmes ticks et la fenêtre ne tremble pas par rapport à lui. Une fenêtre
## déplacée par autre chose depuis le tick précédent (saisie, redimensionnement,
## sortie du mode focus, cyberrealm-exec…) n'est pas replacée : son décalage est
## repris de là où on l'a mise.

const Windows3D := preload("res://scripts/windows/windows_3d.gd")
var w3d: Windows3D = null

var _offsets: Dictionary = {} # wid -> Vector3 (position fenêtre − position joueur, monde)
var _placed: Dictionary = {} # wid -> Vector3, dernière position posée ici
var _last_player_pos := Vector3.INF
var _moving := false

func _ready() -> void:
	process_physics_priority = 100 # après le joueur (priorité 0)

func is_orbiting(wid: int) -> bool:
	return _offsets.has(wid)

## Bascule l'orbite d'une fenêtre ; renvoie le nouvel état.
func toggle(wid: int) -> bool:
	if _offsets.has(wid):
		forget(wid)
		return false
	var quad: Node3D = w3d.quads.get(wid, null)
	if quad == null or not is_instance_valid(quad) or w3d.player == null:
		return false
	_offsets[wid] = quad.global_position - w3d.player.global_position
	_placed[wid] = quad.global_position
	return true

## Bascule l'orbite de tout un groupe d'après l'état de `wid` : en orbite → le groupe entier en sort, sinon le
## groupe entier y entre. Renvoie le nouvel état.
func toggle_group(wid: int, members: Array) -> bool:
	var on := not _offsets.has(wid)
	for m in members:
		if _offsets.has(m) != on:
			toggle(int(m))
	return on and _offsets.has(wid)

func forget(wid: int) -> void:
	_offsets.erase(wid)
	_placed.erase(wid)

## Vrai pendant que des fenêtres en orbite se déplacent avec le joueur (le LAN
## envoie alors leur état à la cadence d'un déplacement).
func is_moving() -> bool:
	return _moving

func _physics_process(_delta: float) -> void:
	if _offsets.is_empty() or w3d.player == null:
		_moving = false
		_last_player_pos = Vector3.INF
		return
	var p: Vector3 = w3d.player.global_position
	_moving = _last_player_pos != Vector3.INF and not p.is_equal_approx(_last_player_pos)
	_last_player_pos = p
	for wid in _offsets.keys():
		var quad: Node3D = w3d.quads.get(wid, null)
		if quad == null or not is_instance_valid(quad):
			forget(wid)
			continue
		if not quad.global_position.is_equal_approx(_placed.get(wid, quad.global_position)):
			_offsets[wid] = quad.global_position - p # déplacée ailleurs : nouvelle place
		else:
			quad.global_position = p + _offsets[wid]
		_placed[wid] = quad.global_position

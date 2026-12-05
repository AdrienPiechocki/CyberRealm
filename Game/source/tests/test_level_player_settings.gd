extends Node
## La profondeur limite réglée par un niveau sur son Player (Morrowind : 1, la mer) doit survivre au bake LAN
## puis être reportée sur le Player local du joueur qui rejoint.

const Runner := preload("res://tests/runner.gd")
const Baker := preload("res://scripts/baking/level_baker.gd")
const Room := preload("res://scripts/main/wayland_room.gd")
const PlayerScript := preload("res://scripts/player/player.gd")

func test_level_depth_reaches_joining_player() -> Variant:
	var level := Node3D.new()
	level.name = "Level"
	var host := CharacterBody3D.new()
	host.name = "Player"
	host.set_script(PlayerScript)
	level.add_child(host)
	host.owner = level
	host.set_meta("level_max_depth", 1)     # posée par player.gd à l'apparition
	host.set("MaxDepth", 30)                # abaissée un moment (hôte passé par une porte sous l'eau)
	var blob: Dictionary = Baker.bake(level)
	level.free()
	var r: Variant = Runner.assert_true(not blob.is_empty(), "bake")
	if r is String: return r
	var f := FileAccess.open("user://level_depth_test.scn", FileAccess.WRITE)
	f.store_buffer(blob["bytes"])
	f.close()
	var scene := ResourceLoader.load("user://level_depth_test.scn", "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	var received := scene.instantiate()
	var local := CharacterBody3D.new()
	local.set_script(PlayerScript)
	Room._apply_level_player_settings(received.get_node("Player"), local)
	r = Runner.assert_eq(local.get("MaxDepth"), 1, "profondeur du niveau de l'hôte")
	received.free()
	local.free()
	DirAccess.remove_absolute("user://level_depth_test.scn")
	return r

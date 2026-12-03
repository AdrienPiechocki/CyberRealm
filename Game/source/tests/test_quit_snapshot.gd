extends Node
## Fermeture du jeu : aucune transition (donc aucun instantané GPU) pour les fenêtres démappées par shutdown_apps().

const Runner = preload("res://tests/runner.gd")
const Windows3D = preload("res://scripts/windows/windows_3d.gd")

func test_no_close_transition_while_quitting():
	var win: Node3D = Windows3D.new()
	win.quitting = true
	var wanted: bool = win._wants_close_transition()
	win.free()
	return Runner.assert_true(not wanted, "pas de transition de fermeture pendant la fermeture du jeu")

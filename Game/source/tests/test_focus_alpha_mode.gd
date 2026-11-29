extends Node
## Tests du mode alpha des overlays focus (focus_mode.gd) : une fenêtre
## probe-classée OPAQUE (occludeur actif) doit être affichée en opaque_mode
## (alpha normalisé façon 3D), sinon l'UI semi-transparente composée dans le
## buffer (inventaires de jeux, menus...) porte un alpha réel < 1 qui révélerait
## l'environnement 3D derrière l'overlay au lieu du contenu de l'app. Une
## fenêtre réellement translucide (occludeur suspendu, ex. Konsole) garde son
## alpha brut.

const FocusScript := preload("res://scripts/windows/focus_mode.gd")

var focus: Node3D

func _setup() -> Variant:
	focus = Node3D.new()
	focus.set_script(FocusScript)
	get_tree().root.add_child(focus)
	return true

func _teardown() -> void:
	if focus != null and is_instance_valid(focus):
		# Les overlays posés dans focus_rects ne sont pas dans l'arbre.
		for rect: Variant in focus.focus_rects.values():
			if rect is Node and is_instance_valid(rect) and not (rect as Node).is_inside_tree():
				(rect as Node).free()
		focus.free()

func _make_overlay() -> TextureRect:
	var rect := TextureRect.new()
	var shader := Shader.new()
	shader.code = FocusScript.POPUP_CROP_SHADER_CODE
	var mat := ShaderMaterial.new()
	mat.shader = shader
	rect.material = mat
	focus.focus_rects[1] = rect
	focus.focus_fullscreen_id = 1
	return rect

func test_opaque_mode_reflects_occluder_suspended() -> Variant:
	if _setup() != true:
		return "setup"
	var rect := _make_overlay()
	focus.occlusion._occluder_suspended = false
	focus.occlusion._apply_focus_alpha_mode()
	if rect.material.get_shader_parameter("opaque_mode") != true:
		return "fenêtre probe-opaque → opaque_mode devrait être vrai"
	focus.occlusion._occluder_suspended = true
	focus.occlusion._apply_focus_alpha_mode()
	if rect.material.get_shader_parameter("opaque_mode") != false:
		return "fenêtre translucide (occludeur suspendu) → opaque_mode devrait être faux"
	_teardown()
	return true

func test_focus_window_alpha_mode() -> Variant:
	if _setup() != true:
		return "setup"
	focus.occlusion._occluder_suspended = false
	if focus.occlusion._focus_window_alpha_mode() != true:
		return "alpha mode devrait être opaque tant que l'occludeur n'est pas suspendu"
	focus.occlusion._occluder_suspended = true
	if focus.occlusion._focus_window_alpha_mode() != false:
		return "alpha mode devrait être brut quand l'occludeur est suspendu"
	_teardown()
	return true

func test_shader_has_opaque_mode_branch() -> Variant:
	var code: String = FocusScript.POPUP_CROP_SHADER_CODE
	if not code.contains("opaque_mode"):
		return "POPUP_CROP_SHADER_CODE devrait gérer opaque_mode sinon le fix disparaît silencieusement"
	_teardown()
	return true

# ── Fuite du consommateur de copie CPU ───────────────────────────────
# La salve d'alpha enregistre un consommateur CPU (focus_mode.gd
# _start_alpha_probe -> cpu_capture_notify("focus", true)). Ce
# consommateur force cap_surface.cpp:953 (DMA_BUF_SYNC + memcpy) sur CHAQUE
# capture du focus : 14-30 ms observes en 1920x1080 sur le thread principal.
# Il doit donc être relâche, quoi qu'il arrive.
#
# Le piege : _update_occluder_for_alpha decrementait son compte a rebours
# APRES les gardes (remote_focus / focus_fullscreen_id / quads). Or
# focus_fullscreen_id n'est pose que si le CLIENT demande le plein ecran xdg
# (is_window_fullscreen_requested) : une fenetre simplement maximisee le
# laisse a -1. La garde tripait donc a chaque frame, le compte a rebours
# n'avancait pas, et la salve ne se terminait JAMAIS — la copie CPU
# restait demandee jusqu'a la sortie du focus.

const WindowsStub := preload("res://tests/fixtures/windows_stub.gd")

var _cpu_calls: Array = []

func _recorder(key: String, active: bool) -> void:
	_cpu_calls.append([key, active])

## Reproduit un focus sur une fenetre MAXIMISEE (pas de demande plein ecran
## xdg) et fait tourner _process comme en jeu. Doit rendre le consommateur.
func _run_maximized_focus(frames: int) -> bool:
	focus = Node3D.new()
	focus.set_script(FocusScript)
	get_tree().root.add_child(focus)
	var windows := WindowsStub.new()
	get_tree().root.add_child(windows)
	focus.windows = windows
	focus.cpu_capture_notify = Callable(self, "_recorder")
	windows.ensure_quad(7, "Konsole", "org.konsole", Vector2(1920, 1080))
	# Maximise, PAS fullscreen xdg : focus_fullscreen_id reste -1.
	focus.focus_mode = true
	focus.focus_fullscreen_id = -1
	focus.focus_rects[7] = TextureRect.new()
	_cpu_calls.clear()
	focus.occlusion._start_alpha_probe()
	for _i in frames:
		focus.occlusion._update_occluder_for_alpha(0.016)
	var released := false
	for c in _cpu_calls:
		if c[0] == "focus" and c[1] == false:
			released = true
	windows.queue_free()
	return released

func test_maximized_focus_releases_cpu_capture_consumer() -> Variant:
	# 6 frames a 60 Hz : au-dela du delai de 2 s du test suivant, et
	# suffisant pour prouver que la salve ne leak pas.
	if not _run_maximized_focus(6):
		_teardown()
		return "focus maximise : la salve d'alpha doit relâcher le consommateur CPU (il force une copie synchrone de 14-30 ms par capture)"
	_teardown()
	return true

func test_cpu_consumer_is_released_within_probe_timeout() -> Variant:
	# Meme a 4 Hz (le pire cas), la salve doit avoir rendu la main bien
	# avant ALPHA_PROBE_TIMEOUT (2 s) : c'est la borne qui garantit qu'aucun
	# focus ne peut immobiliser la copie CPU.
	if not _run_maximized_focus(8):
		_teardown()
		return "la copie CPU ne doit jamais rester demandee au-dela du delai de salve"
	_teardown()
	return true
# ── Occludeur plein écran : pas de recalage à chaque frame ────────────
# Chaque nouveau transform d'occludeur fait reconstruire au module raycast la
# scène Embree du niveau entier (nproc-2 threads). La caméra suit la tête
# animée de l'avatar, donc bouge de quelques mm à chaque frame : recaler
# l'occludeur à chaque frame coûtait ~6 cœurs en continu (Firefox en focus).
func _setup_occluder() -> Camera3D:
	var player := Node3D.new()
	var cam := Camera3D.new()
	cam.name = "Camera3D"
	player.add_child(cam)
	focus.add_child(player)
	focus.player = player
	focus.occlusion._ensure_world_occluder()
	focus._world_occluder.visible = true
	focus.occlusion._update_world_occluder()
	return cam

func test_occluder_ignores_head_jitter() -> Variant:
	if _setup() != true:
		return "setup"
	var cam := _setup_occluder()
	var before: Transform3D = focus._world_occluder.global_transform
	cam.position += Vector3(0.004, -0.003, 0.002)
	cam.rotation.x += deg_to_rad(0.5)
	focus.occlusion._update_world_occluder()
	if not focus._world_occluder.global_transform.is_equal_approx(before):
		_teardown()
		return "un tremblement de tête de quelques mm ne doit pas déplacer l'occludeur"
	_teardown()
	return true

func test_occluder_follows_real_camera_move() -> Variant:
	if _setup() != true:
		return "setup"
	var cam := _setup_occluder()
	var before: Transform3D = focus._world_occluder.global_transform
	cam.position += Vector3(0.0, 0.0, -0.1)
	focus.occlusion._update_world_occluder()
	if focus._world_occluder.global_transform.is_equal_approx(before):
		_teardown()
		return "un vrai déplacement de caméra doit recaler l'occludeur"
	before = focus._world_occluder.global_transform
	cam.rotation.y += deg_to_rad(15.0)
	focus.occlusion._update_world_occluder()
	if focus._world_occluder.global_transform.is_equal_approx(before):
		_teardown()
		return "une vraie rotation de caméra doit recaler l'occludeur"
	_teardown()
	return true

# Vue 3e personne conservée en focus : l'occludeur se place devant la caméra qui produit l'image (caméra reculée),
# pas devant la caméra « tête » du joueur.
class FakeTpsPlayer extends Node3D:
	var view: Camera3D = null
	func get_view_camera() -> Camera3D:
		return view

func test_occluder_follows_tps_view_camera() -> Variant:
	if _setup() != true:
		return "setup"
	var player := FakeTpsPlayer.new()
	var head := Camera3D.new()
	head.name = "Camera3D"
	head.position = Vector3(0, 1, 0)
	player.add_child(head)
	var tps := Camera3D.new()
	tps.position = Vector3(0, 1.2, 3.0)      # 3 m derrière la tête
	player.add_child(tps)
	player.view = tps
	focus.add_child(player)
	focus.player = player
	focus.occlusion._ensure_world_occluder()
	focus._world_occluder.visible = true
	focus.occlusion._update_world_occluder()
	var occ: Vector3 = focus._world_occluder.global_position
	var expected: Vector3 = tps.global_position - tps.global_basis.z * focus.occlusion.OCCLUDER_DIST
	_teardown()
	if not occ.is_equal_approx(expected):
		return "occludeur en %s, attendu devant la caméra TPS (%s)" % [occ, expected]
	return true

extends Node3D
## Effets visuels sur les fenêtres 3D : flash blanc pour repérer une fenêtre
## (flash_window, ex. activée depuis une barre de tâches ; plus à l'ouverture)
## et highlight X-RAY (touche "find" du menu fenêtres) qui matérialise une
## fenêtre derrière les murs (no_depth_test).
## Créé et configuré par wayland_room.gd (setup), piloté par ses signaux.

const FLASH_DURATION := 0.2

var windows: Node3D
var xray_windows: Dictionary = {} # window_id (int) -> bool
var xray_time: float = 0.0
var xray_overlay: StandardMaterial3D # material pour l'effet X-RAY (no_depth_test)
var flash_windows: Dictionary = {} # window_id (int) -> {mat, elapsed, xray: bool} — flash blanc (flash_window) ou rouge (find)
var _original_shaders: Dictionary = {} # window_id (int) -> Shader (shader d'origine du material_override)

func setup(windows_ref: Node3D) -> void:
	windows = windows_ref
	# Matériau X-RAY: transparent, passe devant tout (no_depth_test)
	xray_overlay = StandardMaterial3D.new()
	xray_overlay.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	xray_overlay.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	xray_overlay.albedo_color = Color(1.0, 0.15, 0.15, 0.6)
	xray_overlay.no_depth_test = true
	xray_overlay.render_priority = 127
	xray_overlay.cull_mode = BaseMaterial3D.CULL_DISABLED

func on_window_created(id: int, quad: MeshInstance3D) -> void:
	# Les quads de fenêtres restent hors occlusion culling : peu nombreux, et
	# sinon ils clignotent quand le buffer d'occlusion est reconstruit (sortie
	# du focus).
	_set_occlusion_ignored(quad, true)

# Clic, molette ou prise sur la fenêtre : l'X-RAY a rempli son rôle.
func on_window_interacted(id: int) -> void:
	set_find(id, false)

func on_window_unmapped(id: int) -> void:
	xray_windows.erase(id)
	_original_shaders.erase(id)
	_end_flash(id)

# Bascule le highlight X-RAY d'une fenêtre (action FIND du menu fenêtres).
# Quand l'effet est actif, le shader de base est remplacé par une variante
# sans depth test pour que le contenu reste visible même derrière d'autres
# fenêtres (pas seulement le highlight rouge).
func toggle_find(id: int) -> void:
	set_find(id, not xray_windows.get(id, false))

# Active ou retire le highlight X-RAY (toggle_find, ou mise en avant d'une
# fenêtre déjà ouverte demandée par l'application : xdg-activation).
func set_find(id: int, active: bool) -> void:
	if active == xray_windows.get(id, false):
		return
	if active:
		xray_windows[id] = true
	else:
		xray_windows.erase(id)
	if windows.quads.has(id) and is_instance_valid(windows.quads[id]):
		var quad: MeshInstance3D = windows.quads[id]
		# L'occlusion culling retirerait la fenêtre du rendu quand elle est
		# derrière un mur/une fenêtre — incompatible avec l'effet X-RAY
		# (no_depth_test censé montrer le contenu à travers les obstacles).
		_set_occlusion_ignored(quad, true)
		if not active:
			_end_flash(id)
			quad.material_overlay = null
			# Restaurer le shader d'origine du material de base.
			if _original_shaders.has(id):
				var mat: ShaderMaterial = quad.material_override
				mat.shader = windows._window_shader() if mat.get_shader_parameter("opaque_mode") != false else windows._window_shader_translucent()
				_original_shaders.erase(id)
		else:
			set_quad_visible(id, true)
			quad.material_overlay = xray_overlay
			# Passer le material de base en mode sans depth test pour que
			# le contenu reste visible même quand une autre fenêtre est
			# devant.
			var mat: ShaderMaterial = quad.material_override
			if not _original_shaders.has(id):
				_original_shaders[id] = mat.shader
			mat.shader = windows._window_shader_no_depth()

func set_quad_visible(id: int, visible: bool) -> void:
	if windows.quads.has(id) and is_instance_valid(windows.quads[id]):
		var quad: MeshInstance3D = windows.quads[id]
		quad.visible = visible
		_set_quad_interactive(quad, visible)

func _set_quad_interactive(quad: MeshInstance3D, enabled: bool) -> void:
	for child in quad.get_children():
		if child is StaticBody3D:
			for shape_node in child.get_children():
				if shape_node is CollisionShape3D:
					shape_node.disabled = not enabled
		elif child is MeshInstance3D:
			_set_quad_interactive(child, enabled)

# Exempte (ou rétablit) les quads de la fenêtre de l'occlusion culling :
# appliqué de façon récursive aux MeshInstance3D enfants (le mesh racine
# est géré par l'appelant via windows.quads, ou bien transitivement ici).
func _set_occlusion_ignored(quad: MeshInstance3D, ignored: bool) -> void:
	quad.ignore_occlusion_culling = ignored
	for child in quad.get_children():
		if child is MeshInstance3D:
			_set_occlusion_ignored(child, ignored)

func process(delta: float) -> void:
	_update_xray(delta)
	_update_flashes(delta)

func _update_xray(delta: float) -> void:
	if xray_windows.is_empty():
		return
	xray_time += delta
	var pulse := (sin(xray_time * 6.0) * 0.5 + 0.5) # 0..1, ~1 Hz
	xray_overlay.albedo_color.a = 0.3 + pulse * 0.5

## Flash bref d'une fenêtre pour la repérer, ex. activée depuis une barre de tâches.
func flash_window(id: int) -> void:
	if windows.quads.has(id) and is_instance_valid(windows.quads[id]):
		_start_flash(id, windows.quads[id])

func _start_flash(id: int, quad: MeshInstance3D) -> void:
	var mat := StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.4, 0.4, .4)
	mat.no_depth_test = true
	mat.render_priority = 127
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	quad.material_overlay = mat
	flash_windows[id] = {"mat": mat, "elapsed": 0.0, "xray": false}

# Flash rouge quand l'effet "find" est activé. Le flash joue d'abord,
# puis le material overlay xray_overlay est appliqué en persistant.
func _start_xray_flash(id: int, quad: MeshInstance3D) -> void:
	_end_flash(id)
	var mat := StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.15, 0.15, 0.9)
	mat.no_depth_test = true
	mat.render_priority = 127
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	quad.material_overlay = mat
	flash_windows[id] = {"mat": mat, "elapsed": 0.0, "xray": true}

func _end_flash(id: int) -> void:
	if not flash_windows.has(id):
		return
	if windows.quads.has(id) and is_instance_valid(windows.quads[id]):
		windows.quads[id].material_overlay = null
	flash_windows.erase(id)

func _update_flashes(delta: float) -> void:
	if flash_windows.is_empty():
		return
	for id in flash_windows.keys():
		var entry: Dictionary = flash_windows[id]
		entry["elapsed"] += delta
		var t: float = entry["elapsed"] / FLASH_DURATION
		if t >= 1.0:
			var is_xray: bool = entry.get("xray", false)
			_end_flash(id)
			# Si c'était le flash rouge du find, appliquer le highlight
			# xray_overlay persistant une fois le flash terminé.
			if is_xray and xray_windows.get(id, false):
				if windows.quads.has(id) and is_instance_valid(windows.quads[id]):
					windows.quads[id].material_overlay = xray_overlay
		else:
			var mat: StandardMaterial3D = entry.get("mat")
			if mat:
				mat.albedo_color.a = (1.0 - t) * 0.9

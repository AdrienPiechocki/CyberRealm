extends CharacterBody3D

## Profondeur (sous y = 0) à partir de laquelle le joueur est ramené au spawn. Réglée par le Player de chaque niveau
## (Morrowind : 1, la mer) : le Player local étant conservé d'un niveau à l'autre, la valeur le suit via la méta
## LEVEL_DEPTH_META (valeur du niveau, que ses scripts peuvent abaisser temporairement sur MaxDepth).
@export var MaxDepth := 50
const LEVEL_DEPTH_META := "level_max_depth"
@export var StepHeight := 0.5 # hauteur max d'UNE marche
@export var StepSmoothSpeed := 12.0
@export var gravity:float = 9.8

var _cam_rest_y := 0.0
var _cam_rest_default := 0.0
var _head_follow := Vector3.ZERO     # écart caméra voulu (suivi de la tête de l'avatar)
var _head_applied := Vector3.ZERO    # part déjà ajoutée à Camera3D.position
# Curseur libre (souris non capturée) : le joueur ne marche pas, mais la vue peut encore bouger. La caméra sort alors de
# l'interpolation physique : la rotation, posée dans _input, s'affiche tout de suite au lieu d'être lissée sur un tick
# de plus (viseur en retard). Capturée, on garde l'interpolation de Godot (marche fluide, corps de l'avatar synchrone).
var _cam_free := false
var _head_follow_prev := Vector3.ZERO # écart de tête du tick précédent (interpolé à la main en mode _cam_free)
var _interp_applied := Vector3.ZERO   # décalage position interpolée / dernier tick ajouté à Camera3D.position
var _tick_prev_pos := Vector3.ZERO    # position au début du dernier tick (get_global_transform_interpolated() est périmée dans _process)
var _tick_prev_valid := false
var _body_radius := 0.3
var _floor_grace := 0.0

const PROP_LAYER := 1 << 20   # couche physique des objets de décor (props.gd du niveau)
var speed = 5
## Stick analogique : les 3/4 de la course du stick couvrent la marche (jusqu'à WALK_SPEED), le dernier quart monte
## jusqu'à la course (speed). Sans cette courbe, la vitesse suivait linéairement l'inclinaison et l'avatar passait de
## la marche à la course dans une bande étroite au milieu du stick. Le clavier (0 ou 1) n'est pas concerné.
const WALK_SPEED := 1.8
const STICK_WALK_ZONE := 0.75
var jump_speed = 3
var mouse_sensitivity = 0.002

# Vitesse angulaire du stick droit à pleine déflexion (rad/s), réponse
# quadratique pour la précision en near-center. La souris garde son chemin
# InputEventMouseMotion, inchangé. Les touches fléchées (actions look_*)
# suivent le même chemin.
var pad_look_speed := 2.5

# Visée au gyroscope de manette (Input.get_joy_gyroscope, rad/s).
# SDL (Switch/PlayStation convention) : gyro.x = roll, gyro.y = yaw, gyro.z = pitch.
# _gyro_device = premier joypad connecté avec capteurs.
var gyro_aim_enabled := false
var gyro_speed := 1.0
const GYRO_DEADZONE := 0.05
const GYRO_BASE_SCALE := 0.1
var _gyro_device := -1

var interact_mode_active := false
var focus_mode_active := false
# Positionné par wayland_room.gd : vrai quand la caméra libre est active.
# Le corps du joueur est figé (pas de gravité, pas de déplacement) et toute
# l'entrée jeu est routée vers le nœud FreeCam (scripts/player/free_cam.gd)
# via le retour anticipé de _input.
var freecam_active := false
## Mode vol (Super+Ctrl+F, basculé par wayland_room.gd) : inspiré de la caméra libre,
## mais c'est le corps qui vole — la vue reste celle de l'avatar et les collisions
## s'appliquent. Pas de gravité ; on avance vers la direction visée (regarder en
## haut + avancer = monter), le saut tenu fait monter, fly_down (Maj+Espace / LT)
## descendre. Sans entrée, sur place.
var fly_active := false
## Positionné par secondary_pointer.gd : la souris est sur un écran secondaire (ses
## mouvements y pilotent un pointeur) — ni regard ni déplacement.
var secondary_pointer_active := false
const FLY_SPEED := 8.0
var _menu_just_closed := false
# Positionné par wayland_room.gd : vrai quand la souris survole une layer
# surface (waybar/rofi) en mode visible. Empêche le click de recapturer la
# souris (FPS) pour laisser wayland_room forwarder le clic vers l'overlay.
var layer_pointer_active := false
# Positionné par wayland_room.gd : vrai tant que le session est verrouillé.
# Empêche la recapture de la souris (MOUSE_MODE_CAPTURED) pendant le lockscreen.
var session_locked := false
# Positionné par wayland_room.gd (via pins.zoom_changed) : vrai pendant la
# loupe sur une fenêtre épinglée. La souris est alors capturée pour recadrer le
# PiP : elle ne doit plus piloter la caméra, et le monde est figé comme pour le
# menu pause.
var pin_zoom_active := false
# Positionné par wayland_room.gd : vrai pendant le chargement de la map LAN
# (join pas encore finalisé). Gèle déplacement et caméra ; Escape (menu pause)
# reste fonctionnel pour pouvoir annuler la connexion.
var input_locked := false
## Saisie du chat en cours (chat_box.gd) : ni déplacement ni binds du joueur.
var chat_typing := false
# Référence paresseuse au compositeur, pour connaître la layer qui
# détient le focus clavier (rofi, menu waybar...).
var _compositor: WlrCompositor = null

# Diagnostic manette (CYBERREALM_PAD_DEBUG=1) : trace les événements bruts
# émis par le matériel — indispensable quand un pad dévie de la
# cartographie standard (sticks/gâchettes sur des axes inattendus).
var _pad_diag := OS.get_environment("CYBERREALM_PAD_DEBUG") == "1"
var _pad_diag_axes := {} # "device|axis" -> dernière valeur tracée
var _pad_diag_gyro_ticks := 0

var spawn_pos: Vector3 = Vector3.ZERO
var spawn_rotation: Vector3 = Vector3.ZERO
var spawn_scale: Vector3 = Vector3.ONE

func _ready():
	set_meta(LEVEL_DEPTH_META, MaxDepth)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	# Objets de décor physiques : collision (pour les pousser) mais jamais « plateforme » — leur mouvement ne
	# porte ni ne déplace le joueur.
	collision_mask |= PROP_LAYER
	platform_floor_layers = 0xFFFFFFFF & ~PROP_LAYER
	platform_wall_layers = 0xFFFFFFFF & ~PROP_LAYER
	spawn_pos = position
	spawn_rotation = rotation
	spawn_scale = scale
	_cam_rest_y = $Camera3D.position.y
	_cam_rest_default = _cam_rest_y
	for c in get_children():
		if c is CollisionShape3D and c.shape != null and "radius" in c.shape:
			_body_radius = c.shape.radius
			break
	floor_snap_length = StepHeight # colle au sol en descendant les escaliers
	$WindowMenuLayer/WindowMenu.visibility_changed.connect(_on_menu_visibility_changed)
	$PauseMenuLayer/PauseMenu.visibility_changed.connect(_on_menu_visibility_changed)
	$RadialMenuLayer/RadialMenu.visibility_changed.connect(_on_menu_visibility_changed)
	$PauseMenuLayer/PauseMenu.respawn_requested.connect(respawn)
	UITheme.stylesheet_reloaded.connect(_on_stylesheet_reloaded)
	_apply_cursor_css()
	# Vérification gyro : print de présence des capteurs manette, activé par
	# CYBERREALM_PAD_DEBUG=1 (ex. à valider avec une 8BitDo après passage à
	# Godot 4.8, dont le SDL 3.4.16 inclut le driver HIDAPI 8BitDo).
	if _pad_diag:
		for dev in Input.get_connected_joypads():
			print("PAD dev=%d guid=%s has_sensors=%s" % [
				dev, Input.get_joy_guid(dev), Input.has_joy_motion_sensors(dev)])

func respawn() -> void:
	set_fly_active(false)
	position = spawn_pos
	rotation = spawn_rotation
	tps_orbit_yaw = 0.0
	velocity = Vector3.ZERO

func _apply_cursor_css() -> void:
	var cursor := get_node_or_null("UI/Cursor")
	if cursor is Label and (cursor as Label).label_settings != null:
		(cursor as Label).label_settings.font_size = int(UITheme.get_number("hud", "cursor-size", 24.0))

func _on_stylesheet_reloaded() -> void:
	_apply_cursor_css()

func _get_compositor() -> WlrCompositor:
	if _compositor == null or not is_instance_valid(_compositor):
		var scene := get_tree().current_scene
		if scene != null:
			_compositor = scene.get_node_or_null("WlrCompositor") as WlrCompositor
	return _compositor

func _keyboard_busy() -> bool:
	var comp := _get_compositor()
	return comp != null and comp.get_keyboard_focus_layer_id() >= 0

func _physics_process(delta):
	_tick_prev_pos = global_position
	_tick_prev_valid = true
	if freecam_active:
		return
	if position.y <= -MaxDepth:
		position = spawn_pos
	if fly_active:
		velocity.y = 0.0
	else:
		if velocity.y > jump_speed:
			velocity.y = jump_speed
		velocity.y += -gravity * delta
	if secondary_pointer_active or $WindowMenuLayer/WindowMenu.visible or $PauseMenuLayer/PauseMenu.visible or focus_mode_active or _keyboard_busy() or input_locked or chat_typing or session_locked or pin_zoom_active or $RadialMenuLayer/RadialMenu.visible or $TutorialLayer/Tutorial.visible:
		velocity.x = 0
		velocity.z = 0
		move_and_slide()
		return
	var input := Input.get_vector("left", "right", "forward", "back")
	if input != Vector2.ZERO:
		input = input.normalized() * stick_speed_factor(input.length(), WALK_SPEED / float(speed))
	var movement_dir: Vector3
	if fly_active:
		movement_dir = fly_direction(get_view_yaw(), ($Camera3D as Camera3D).rotation.x, input,
			Input.is_action_pressed("jump", true) and not _menu_just_closed, Input.is_action_pressed("fly_down", true))
		if tps_active:
			if tps_face_view:
				_tps_turn_body_to(rotation.y + tps_orbit_yaw, delta)
			elif Vector2(movement_dir.x, movement_dir.z).length() > 0.01:
				_tps_turn_body_to(atan2(-movement_dir.x, -movement_dir.z), delta)
	elif tps_active:
		# TPS, déplacement directionnel : l'entrée est lue dans le repère de la caméra (lacet du corps + orbite),
		# et le personnage pivote en douceur vers sa direction de marche, sans entraîner la caméra.
		movement_dir = Basis(Vector3.UP, rotation.y + tps_orbit_yaw) * Vector3(input.x, 0, input.y)
		if tps_face_view:
			_tps_turn_body_to(rotation.y + tps_orbit_yaw, delta)
		elif input != Vector2.ZERO:
			_tps_turn_body_to(atan2(-movement_dir.x, -movement_dir.z), delta)
	else:
		movement_dir = transform.basis * Vector3(input.x, 0, input.y)
	var pad_cursor_active := Input.is_action_pressed("layer_interact", true) or layer_pointer_active
	if fly_active:
		velocity = movement_dir * FLY_SPEED if not pad_cursor_active else Vector3.ZERO
	elif not pad_cursor_active:
		velocity.x = movement_dir.x * speed
		velocity.z = movement_dir.z * speed
	else:
		velocity.x = 0
		velocity.z = 0

	# Stick droit / flèches : caméra analogique, active dans tous les modes
	# (souris capturée incluse — la souris passe par _input, sans conflit).
	# Réponse quadratique : précision près du centre, vitesse pleine en bord.
	# RT tenu (mode curseur pad) ou layer focus actif : le stick gauche
	# appartient au curseur souris, pas au joueur ; la caméra reste libre.
	# Clavier virtuel affiché (mode interaction à la manette) : le stick droit envoie les flèches, pas la caméra.
	var osk_visible: bool = ($KeyboardLayer/VirtualKeyboard as Control).visible
	if not pad_cursor_active and not osk_visible:
		var look := Vector2(Input.get_joy_axis(0, JOY_AXIS_RIGHT_X), Input.get_joy_axis(0, JOY_AXIS_RIGHT_Y)).limit_length(1.0)
		if look != Vector2.ZERO:
			var look_amt: Vector2 = look * look.length()
			_look_yaw(-look_amt.x * pad_look_speed * delta)
			$Camera3D.rotation.x = clampf($Camera3D.rotation.x - look_amt.y * pad_look_speed * delta, -deg_to_rad(80), deg_to_rad(80))
		if gyro_aim_enabled:
			if _gyro_device >= 0 and not Input.get_connected_joypads().has(_gyro_device):
				_gyro_device = -1
			if _gyro_device < 0:
				_resolve_gyro_device()
			if _gyro_device >= 0:
				var raw_gyro := Input.get_joy_gyroscope(_gyro_device)
				if _pad_diag:
					_pad_diag_gyro_ticks += 1
					if _pad_diag_gyro_ticks >= 20 and (absf(raw_gyro.x) > 0.02 or absf(raw_gyro.y) > 0.02 or absf(raw_gyro.z) > 0.02):
						_pad_diag_gyro_ticks = 0
						print("GYRO dev=%d x=%+.3f y=%+.3f z=%+.3f" % [_gyro_device, raw_gyro.x, raw_gyro.y, raw_gyro.z])
				_apply_gyro_aim(raw_gyro, gyro_speed, delta)

	if not interact_mode_active:
		if not fly_active:
			_step_up(delta)
		move_and_slide()
		_push_rigid_bodies()
		if not fly_active and is_on_floor() and Input.is_action_just_pressed("jump", true) and not _menu_just_closed:
			velocity.y = jump_speed
		$UI/Cursor.label_settings.font_color = UITheme.get_color("hud", "cursor-color", Color(1, 1, 1))
	else:
		$UI/Cursor.label_settings.font_color = UITheme.get_color("hud", "cursor-active-color", Color(0, 0, 0))
	_menu_just_closed = false

## Mode vol : direction de déplacement (longueur 0..1) pour l'entrée `input` (stick /
## ZQSD), dans la vue de lacet `yaw` et de tangage `pitch` — avancer suit le regard,
## montée comprise ; `up` (saut tenu) ajoute une montée verticale, `down` (fly_down
## tenu) une descente (les deux : s'annulent).
static func fly_direction(yaw: float, pitch: float, input: Vector2, up: bool, down: bool = false) -> Vector3:
	var dir := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, pitch) * Vector3(input.x, 0, input.y)
	if up:
		dir += Vector3.UP
	if down:
		dir += Vector3.DOWN
	return dir.limit_length(1.0)

func set_fly_active(on: bool) -> void:
	fly_active = on
	velocity = Vector3.ZERO

func set_gyro_aim_enabled(enabled: bool) -> void:
	gyro_aim_enabled = enabled
	if not enabled:
		if _gyro_device >= 0:
			Input.set_joy_motion_sensors_enabled(_gyro_device, false)
		_gyro_device = -1
	else:
		_resolve_gyro_device()

func _resolve_gyro_device() -> void:
	_gyro_device = -1
	for dev in Input.get_connected_joypads():
		if Input.has_joy_motion_sensors(dev):
			_gyro_device = dev
			Input.set_joy_motion_sensors_enabled(dev, true)
			return

func _apply_gyro_aim(gyro: Vector3, sens: float, delta: float) -> void:
	var scaled := sens * GYRO_BASE_SCALE
	if absf(gyro.x) <= GYRO_DEADZONE and absf(gyro.y) <= GYRO_DEADZONE:
		return
	_look_yaw(gyro.y * scaled * delta)
	# Modification directe de rotation.x avec clamp
	$Camera3D.rotation.x = clampf($Camera3D.rotation.x + gyro.x * scaled * delta, -deg_to_rad(80), deg_to_rad(80))

# Lissage caméra au rendu (pas au tick physique) : supprime le tremblement.
func _process(delta: float) -> void:
	# Le suivi de la tête de l'avatar (full body awareness) s'ajoute APRÈS le lissage des marches : on retire celui
	# de la frame précédente avant de lisser, sinon il serait lissé (retard) puis accumulé.
	var free := Input.mouse_mode != Input.MOUSE_MODE_CAPTURED
	if free != _cam_free:
		_cam_free = free
		$Camera3D.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF if free \
				else Node.PHYSICS_INTERPOLATION_MODE_INHERIT
		$Camera3D.reset_physics_interpolation()
	$Camera3D.position -= _head_applied + _interp_applied
	$Camera3D.position.y = lerpf($Camera3D.position.y, _cam_rest_y, 1.0 - exp(-StepSmoothSpeed * delta))
	if _cam_free:
		var f := Engine.get_physics_interpolation_fraction()
		_head_applied = _head_follow_prev.lerp(_head_follow, f)
		var interp_pos := global_position
		# Au-delà de 3 m d'écart (téléportation) : pas d'interpolation.
		if _tick_prev_valid and _tick_prev_pos.distance_squared_to(global_position) < 9.0:
			interp_pos = _tick_prev_pos.lerp(global_position, f)
		_interp_applied = global_transform.basis.inverse() * (interp_pos - global_position)
	else:
		_head_applied = _head_follow
		_interp_applied = Vector3.ZERO
	$Camera3D.position += _head_applied + _interp_applied
	if tps_active:
		_update_tps_camera(delta)

# ── Vue 3e personne ──────────────────────────────────────────────────
# Le Camera3D du joueur reste la « tête » (visée, fenêtres, pitch réseau, prise d'objets) ; en TPS le rendu passe
# par une seconde caméra reculée le long de l'axe du regard (collision avec le décor). Comme elle est exactement
# sur l'axe tête→regard, le centre de l'écran vise toujours le même point que le viseur en première personne.
const TPS_DISTANCE := 3.0
const TPS_MIN_DISTANCE := 0.4        # plus près que ça, la caméra reste collée à la tête
const TPS_MARGIN := 0.25
const TPS_MAX_DISTANCE := 8.0
const TPS_ZOOM_STEP := 0.4
var tps_active := false
var tps_distance := TPS_DISTANCE     # distance voulue (réglable)
var tps_dist_now := 0.0              # distance réelle après collision
var _tps_cam: Camera3D = null
var tps_orbit_yaw := 0.0             # angle de la caméra autour du personnage (relatif à son orientation)
## Vitesse de rotation du personnage vers sa direction de marche en TPS (taux exponentiel, 1/s).
const TPS_TURN_RATE := 12.0
## Positionné par wayland_room.gd : en TPS, le personnage se tourne vers la caméra (mode interaction, fenêtre
## saisie ou redimensionnée), car la caméra « tête » sert alors de repère aux fenêtres.
var tps_face_view := false

## Fraction de la vitesse maximale pour une inclinaison `m` (0..1) du stick : jusqu'à STICK_WALK_ZONE, marche (de 0
## à `walk_fraction`) ; au-delà, montée linéaire jusqu'à la course (1). m = 1 (clavier, stick à fond) -> 1.
static func stick_speed_factor(m: float, walk_fraction: float) -> float:
	m = clampf(m, 0.0, 1.0)
	if m <= STICK_WALK_ZONE:
		return m / STICK_WALK_ZONE * walk_fraction
	return lerpf(walk_fraction, 1.0, (m - STICK_WALK_ZONE) / (1.0 - STICK_WALK_ZONE))

## Lacet de la vue : en TPS, la caméra orbite librement autour du personnage, qui ne s'oriente que d'après son
## déplacement (mouvement directionnel). Sinon, la vue fait pivoter le corps.
func _look_yaw(angle: float) -> void:
	if tps_active and not freecam_active and not tps_face_view:
		tps_orbit_yaw = wrapf(tps_orbit_yaw + angle, -PI, PI)
	else:
		_commit_tps_orbit()
		rotate_y(angle)

## TPS : pivote le corps vers le lacet monde `target`, en compensant l'orbite pour que la caméra reste immobile.
func _tps_turn_body_to(target: float, delta: float) -> void:
	var diff := angle_difference(rotation.y, target)
	if absf(diff) < 0.0005:
		return
	var step := diff * (1.0 - exp(-TPS_TURN_RATE * delta))
	rotate_y(step)
	tps_orbit_yaw = wrapf(tps_orbit_yaw - step, -PI, PI)

## Lacet monde de la vue (orbite TPS comprise).
func get_view_yaw() -> float:
	return rotation.y + (tps_orbit_yaw if tps_active else 0.0)

## Pitch de la tête vu par les autres : en TPS, inversé quand la caméra est devant le personnage (il la regarde),
## comme pour l'avatar local (avatar.gd, _orbit_pitch_sign).
func get_head_pitch() -> float:
	var p := ($Camera3D as Camera3D).rotation.x
	return p * cos(tps_orbit_yaw) if tps_active else p

func _commit_tps_orbit() -> void:
	if tps_orbit_yaw != 0.0:
		rotate_y(tps_orbit_yaw)
		tps_orbit_yaw = 0.0

## Le joueur est-il réellement en l'air (saut, chute) ? Utilisé par l'avatar pour l'animation de saut. S'appuie sur la
## physique (is_on_floor + la tolérance de _step_up qui absorbe le clignotement dans les escaliers) : une montée de
## marches ou de pente reste « au sol ». Un élan vers le haut compte tout de suite comme un saut.
func is_airborne() -> bool:
	if is_on_floor():
		return false
	return _floor_grace <= 0.0 or velocity.y > 1.0

## Écart (repère du joueur) à ajouter à la caméra pour qu'elle suive la tête animée de l'avatar.
func set_head_follow(offset: Vector3) -> void:
	_head_follow_prev = _head_follow
	_head_follow = offset
	# Caméra interpolée par Godot : appliqué tout de suite (l'avatar l'appelle après la mise à jour de son animation,
	# dans la même frame), la caméra suit la tête sans retard d'une frame. En mode _cam_free, _process interpole.
	if not _cam_free:
		$Camera3D.position += offset - _head_applied
		_head_applied = offset

## Hauteur de la caméra « tête » (1ère personne) : celle de la tête de l'avatar. NAN = hauteur par défaut de la scène.
func set_eye_height(y: float) -> void:
	_cam_rest_y = _cam_rest_default if is_nan(y) else y

## Molette en TPS : steps > 0 éloigne la caméra, < 0 la rapproche.
func zoom_tps(steps: float) -> void:
	tps_distance = clampf(tps_distance + steps * TPS_ZOOM_STEP, TPS_MIN_DISTANCE, TPS_MAX_DISTANCE)

func set_tps(on: bool) -> void:
	if on == tps_active:
		return
	tps_active = on
	if not on:
		# Retour en 1ère personne : on reprend le regard de l'avatar, pas celui de la caméra en orbite. Le corps
		# ne pivote pas, et le pitch suit la tête (même facteur que l'avatar : inversé si la caméra était devant).
		var head := $Camera3D as Camera3D
		head.rotation.x *= cos(tps_orbit_yaw)
		tps_orbit_yaw = 0.0
	if on:
		if _tps_cam == null:
			_tps_cam = Camera3D.new()
			_tps_cam.name = "TpsCamera"
			# Placée à chaque image (_process) en coordonnées monde : elle ne doit hériter ni de la transformation
			# du joueur ni de son interpolation physique. Sinon, quand le corps pivote vers sa direction de marche,
			# l'orientation INTERPOLÉE du parent (en retard d'une fraction de tick) s'ajoutait à la caméra reculée
			# de plusieurs mètres : va-et-vient visible à chaque tick.
			_tps_cam.top_level = true
			_tps_cam.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
			add_child(_tps_cam)
		tps_dist_now = 0.0
		_update_tps_camera(1.0)
	refresh_current_camera()

## Rend courante la bonne caméra (appelé aussi à la sortie de la vue libre).
func refresh_current_camera() -> void:
	if freecam_active:
		return
	if tps_active and _tps_cam != null:
		_tps_cam.make_current()
	else:
		$Camera3D.make_current()

## Caméra qui produit l'image du joueur (pour projeter les rayons de visée).
func get_view_camera() -> Camera3D:
	return _tps_cam if tps_active and _tps_cam != null else $Camera3D as Camera3D

## Rayon de visée sous la souris/viseur : [origine, direction]. En TPS l'origine est avancée jusqu'à la tête
## pour que la portée d'interaction se compte depuis le joueur, pas depuis la caméra reculée.
func aim_ray(mouse_pos: Vector2) -> Array:
	var cam := get_view_camera()
	var origin := cam.project_ray_origin(mouse_pos)
	var dir := cam.project_ray_normal(mouse_pos)
	if tps_active:
		origin += dir * tps_dist_now
	return [origin, dir]

func _update_tps_camera(delta: float) -> void:
	var head := $Camera3D as Camera3D
	# Position de la tête telle qu'elle est RENDUE (interpolée entre deux ticks), orientation de la vue : lacet du
	# corps + orbite, constant quand le corps pivote (l'orbite compense) ; base sans l'échelle du joueur.
	var hp := head.global_position if _cam_free else head.get_global_transform_interpolated().origin
	var cam_basis := Basis(Vector3.UP, tps_orbit_yaw) * head.global_basis.orthonormalized()
	var back := cam_basis.z * head.global_basis.get_scale().z    # distance à l'échelle du joueur, comme avant
	var want := tps_distance
	var q := PhysicsRayQueryParameters3D.create(hp, hp + back * (tps_distance + TPS_MARGIN), 1, [get_rid()])
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		want = clampf(hp.distance_to(hit.position) - TPS_MARGIN, TPS_MIN_DISTANCE, tps_distance)
	# Se rapproche vite (pas de traversée de mur), s'éloigne en douceur.
	tps_dist_now = want if want < tps_dist_now or tps_dist_now == 0.0 \
			else lerpf(tps_dist_now, want, 1.0 - exp(-8.0 * delta))
	_tps_cam.global_transform = Transform3D(cam_basis, hp + back * tps_dist_now)
	# Mêmes réglages de rendu que la tête (l'intérieur y pose son propre Environment, interiors.gd).
	if _tps_cam.environment != head.environment:
		_tps_cam.environment = head.environment
	if _tps_cam.attributes != head.attributes:
		_tps_cam.attributes = head.attributes
	_tps_cam.cull_mask = head.cull_mask
	_tps_cam.fov = head.fov
	_tps_cam.near = head.near
	_tps_cam.far = head.far
	_tps_cam.keep_aspect = head.keep_aspect

func _ground_y(from: Vector3, length: float) -> float:
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * length, collision_mask, [get_rid()])
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty() or hit.normal.y < cos(floor_max_angle):
		return NAN
	return hit.position.y

func _step_up(delta: float) -> void:
	# Petite tolérance : is_on_floor() clignote en montant
	if is_on_floor():
		_floor_grace = 0.1
	else:
		_floor_grace -= delta
	if _floor_grace <= 0.0 or velocity.y > 0.0:
		return
	var h := Vector3(velocity.x, 0.0, velocity.z)
	if h.is_zero_approx():
		return
	var dir := h.normalized()
	var xf := global_transform

	# Rien devant : pas de marche
	var fwd := KinematicCollision3D.new()
	if not test_move(xf, dir * (h.length() * delta + 0.05), fwd):
		return
	# Pente praticable : move_and_slide la monte déjà, pas de step-up
	if fwd.get_normal().y >= cos(floor_max_angle) - 0.01:
		return

	# Hauteur de montée limitée par le dégagement au-dessus de la tête
	var up := Vector3.UP * StepHeight
	var col := KinematicCollision3D.new()
	if test_move(xf, up, col):
		up = col.get_travel()
	if up.y < 0.05:
		return

	# Corps relevé : doit pouvoir avancer un peu
	if test_move(xf.translated(up), dir * 0.05):
		return

	# Hauteur du sol actuel, puis du dessus de la marche juste devant le bord
	# de la capsule (indépendant de la profondeur des marches)
	var base := _ground_y(xf.origin + Vector3.UP * 0.05, 4.0)
	if is_nan(base):
		return
	var ahead := xf.origin + dir * (_body_radius + 0.03)
	ahead.y = base + up.y + 0.02
	var top := _ground_y(ahead, up.y + 0.04)
	if is_nan(top):
		return

	var gained := top - base
	if gained > 0.03 and gained <= up.y:
		global_position.y += gained
		$Camera3D.position.y -= gained # rattrapé par le lerp dans _process

func _on_menu_visibility_changed() -> void:
	if not $WindowMenuLayer/WindowMenu.visible \
			and not $PauseMenuLayer/PauseMenu.visible \
			and not $RadialMenuLayer/RadialMenu.visible:
		_menu_just_closed = true

func _input(event):
	if _pad_diag:
		_pad_diag_event(event)
	# Saisie du chat : les touches vont à la ligne de saisie (Échap la ferme, cf. chat_box.gd). À la manette, la
	# saisie passe par le clavier virtuel : A doit encore activer la touche focalisée (seul chemin qui l'active).
	if secondary_pointer_active and event is InputEventMouse:
		return # la souris pilote le pointeur d'un écran secondaire
	if chat_typing:
		if event is InputEventJoypadButton and event.pressed:
			_pad_menu_activate(event)
		return
	# Caméra libre : le joueur n'est plus pilotable — seuls la gestion du
	# menu pause (Escape) reste ici, tout le reste de l'input est géré par
	# le nœud FreeCam.
	if freecam_active:
		if event.is_action_pressed("pause_menu") and not session_locked \
				and not _get_compositor().get_keyboard_focus_layer_id() >= 0:
			$PauseMenuLayer/PauseMenu.show_menu()
		return
	# Manette dans les menus : activer le bouton focalisé directement.
	if event is InputEventJoypadButton and event.pressed:
		if _pad_menu_activate(event):
			return
	if focus_mode_active:
		return
	# Loupe sur un PiP : la souris est capturée pour recadrer la fenêtre
	# épinglée. Retour sans condition — pinned_windows consomme l'input de la
	# loupe (molette, mouvement, Échap), et le joueur ne doit surtout pas
	# ouvrir le menu pause sur l'Échap qui referme la loupe. Cette sortie
	# inconditionnelle rend le comportement indépendant de l'ordre de
	# propagation de _input entre les deux nœuds.
	if pin_zoom_active:
		return
	if $RadialMenuLayer/RadialMenu.visible:
		return
	if $TutorialLayer/Tutorial.visible:
		# Tutoriel ouvert : la souris reste libre (les boutons du tuto
		# capturent le clic) et aucun input ne touche au jeu.
		if event is InputEventMouseMotion or (event is InputEventMouseButton and event.pressed):
			if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		return
	if $PauseMenuLayer/PauseMenu.visible:
		# Afficher la souris uniquement quand l'utilisateur la bouge (pas au d-pad).
		if event is InputEventMouseMotion or (event is InputEventMouseButton and event.pressed):
			if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		return
	if $CaptureSelectorLayer/CaptureSelector.visible:
		return
	# Sélecteur d'écran secondaire (bind send_to_screen), créé par wayland_room.
	var screen_picker := get_node_or_null("ScreenPickerLayer/ScreenPicker")
	if screen_picker and screen_picker.visible:
		return
	# Chargement de la map LAN : tout l'input jeu est gelé (déplacement,
	# caméra, clics) sauf Escape pour ouvrir le menu pause (annuler).
	if input_locked and not event.is_action_pressed("pause_menu"):
		return
	if event.is_action_pressed("pause_menu") and not interact_mode_active:
		if session_locked:
			return
		if $WindowMenuLayer/WindowMenu.visible:
			return
		# Un overlay keyboard-interactive (rofi, menu waybar...) détient le
		# clavier : laisser l'Escape lui être routé au lieu d'ouvrir le menu
		# pause.
		if _get_compositor() and _get_compositor().get_keyboard_focus_layer_id() >= 0:
			return
		$PauseMenuLayer/PauseMenu.show_menu()
	if $PauseMenuLayer/PauseMenu.visible or $CaptureSelectorLayer/CaptureSelector.visible or $WindowMenuLayer/WindowMenu.visible:
		return
	if event is InputEventMouseButton and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE:
		if layer_pointer_active or session_locked:
			return
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_look_yaw(-event.relative.x * mouse_sensitivity)
		# Modification directe de rotation.x avec clamp
		$Camera3D.rotation.x = clampf($Camera3D.rotation.x - event.relative.y * mouse_sensitivity, -deg_to_rad(80), deg_to_rad(80))

## Trace brute des événements manette (axes dédupliqués à ±0.05). La liste
## des pads connectés est imprimée une fois au premier événement reçu.
func _pad_diag_event(event: InputEvent) -> void:
	if event is InputEventJoypadButton:
		if event.pressed:
			print("[PadDiag] device=%d button=%d pressed" % [
				event.device, event.button_index])
	elif event is InputEventJoypadMotion:
		var key := "%d|%d" % [event.device, event.axis]
		var prev := float(_pad_diag_axes.get(key, 99.0))
		if absf(event.axis_value - prev) > 0.05:
			_pad_diag_axes[key] = event.axis_value
			print("[PadDiag] device=%d axis=%d value=%+.2f" % [
				event.device, event.axis, event.axis_value])
	elif _pad_diag_axes.is_empty() or not _pad_diag_axes.has("_pads_listed"):
		_pad_diag_axes["_pads_listed"] = true
		for d in Input.get_connected_joypads():
			print("[PadDiag] pad connected : device=%d name=\"%s\" guid=%s" % [
				d, Input.get_joy_name(d), Input.get_joy_guid(d)])

func _pad_menu_activate(event: InputEventJoypadButton) -> bool:
	# A sert à la fois de jump (jeu) et de confirm (menus).
	# Si un bouton UI est focalisé, A l'active (comme ui_accept).
	if event.button_index != JOY_BUTTON_A:
		return false
	var fe := get_viewport().gui_get_focus_owner()
	if fe == null or not fe is BaseButton:
		return false
	if fe.disabled:
		return false
	# Bouton toggle (CheckButton…) : émettre `pressed` ne bascule pas l'état
	# (flip interne du GUI). On laisse l'événement atteindre le GUI, seul
	# capable de toggler correctement.
	if fe.toggle_mode:
		return false
	fe.pressed.emit()
	get_viewport().set_input_as_handled()
	return true


# Le joueur pousse les RigidBody3D qu'il percute (objets de décor physiques) ; la vitesse transmise reste
# modeste pour qu'un simple frôlement ne les propulse pas.
func _push_rigid_bodies() -> void:
	for i in get_slide_collision_count():
		var col := get_slide_collision(i)
		var rb := col.get_collider() as RigidBody3D
		if rb == null:
			continue
		var push := -col.get_normal()
		push.y = 0.0
		var spd := Vector3(velocity.x, 0.0, velocity.z).length()
		var impulse := Vector3.ZERO
		if spd >= 0.1 and push != Vector3.ZERO:
			impulse = push.normalized() * minf(spd, 4.0) * minf(rb.mass, 3.0) * 0.5
		if rb.freeze:       # objet de décor encore figé : le contact enclenche sa physique (ou la demande au serveur)
			if rb.has_method("touch"):
				rb.touch(impulse)
			continue
		if impulse == Vector3.ZERO:
			continue
		rb.sleeping = false
		rb.apply_impulse(impulse, col.get_position() - rb.global_position)

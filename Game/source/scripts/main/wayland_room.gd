extends Node3D
## Exemple minimal: instancie un quad texturé par fenêtre Wayland mappée,
## et route les clics/raycasts de la caméra vers le compositeur.
## À brancher sur une scène avec un Camera3D enfant nommé "Camera3D".
##
## Orchestrateur : chaque sous-système vit dans un node enfant dédié —
##   Windows3D      -> quads 3D des fenêtres/popups, déplacement, resize
##   FocusMode      -> mode focus plein écran 2D
##   LayerSurfaces  -> overlays waybar/rofi + session lock
##   PinnedWindows  -> PiP des fenêtres épinglées
##   Effects        -> X-RAY + flash d'ouverture

@onready var compositor: WlrCompositor = $WlrCompositor
@onready var player = get_tree().get_first_node_in_group("player")
@onready var ui: CanvasLayer = player.get_node("UI")
@onready var window_menu = player.get_node("WindowMenuLayer/WindowMenu")
@onready var capture_selector = player.get_node("CaptureSelectorLayer/CaptureSelector")
@onready var pause_menu = player.get_node("PauseMenuLayer/PauseMenu")
@onready var radial_menu = player.get_node("RadialMenuLayer/RadialMenu")
@onready var keyboard: VirtualKeyboard = player.get_node("KeyboardLayer/VirtualKeyboard")
@onready var tutorial = player.get_node("TutorialLayer/Tutorial")

const WindowLayouts := preload("res://scripts/main/window_layouts.gd")
var win3d: Node3D
var focus: Node3D
var layers: Node3D
var pins: Node3D
var secondary_screens: Node # écrans secondaires de la session KMS (scripts/windows/secondary_screens.gd)
var secondary_pointer: Node # souris sur les écrans secondaires (scripts/windows/secondary_pointer.gd)
var screen_picker: PanelContainer # bind send_to_screen : écran secondaire + case (scripts/ui/screen_picker.gd)
var _screen_picker_window := -1 # fenêtre que le sélecteur envoie
var fx: Node3D
var presenter: Node3D # présente le viewport à l'output headless pour OBS
const XcursorTheme := preload("res://scripts/xcursor_theme.gd")
const SystemConfig := preload("res://scripts/system_config.gd")
const ScreenConfig := preload("res://scripts/secondary_screen_config.gd")
# Environnement que le jeu pose lui-même aux apps (cf. start_headless).
const GAME_APP_ENV := {"PULSE_SINK": "cyberrealm-spatial"}
const AppThemeScript := preload("res://scripts/ui/app_theme.gd")

var _app_theme_timer: Timer
var desktop_bridge: Node # MPRIS et notifications pour les objets du monde, cf. scripts/main/desktop_bridge.gd
var annotations_view: Node # annotations sur les fenêtres partagées, cf. scripts/windows/annotations_view.gd
var control_request: CanvasLayer # demande de contrôle d'une fenêtre partagée, cf. scripts/ui/control_request.gd
var text_input_osk: Node # clavier virtuel sur les champs de texte, cf. scripts/main/text_input_osk.gd
var window_audio: Node # son des fenêtres (spatialisé / partagé), cf. scripts/main/window_audio.gd
var voice_manager: Node # chat vocal, cf. scripts/main/voice_manager.gd
var context_hints: Control # aide contextuelle sur les raccourcis, cf. scripts/ui/context_hints.gd
var chat_box: Control # chat textuel et emotes (multijoueur), cf. scripts/ui/chat_box.gd
var window_layouts: Node # disposition des fenêtres retrouvée, cf. scripts/main/window_layouts.gd
var capture_privacy: Node # fenêtres noires dans le partage d'écran, cf. scripts/windows/capture_privacy.gd
var toplevel_bridge: Node # barres de tâches + raccourcis capturés par une fenêtre, cf. scripts/main/toplevel_bridge.gd
var global_shortcuts: Node # raccourcis globaux (portail GlobalShortcuts), cf. scripts/input/global_shortcuts.gd
var lan: Node # multijoueur LAN (hôte/join, avatars)
var cmd: Node # drone de commandes IPC (cyberrealm-exec)
var interactor: Node3D # clic gauche sur les objets du niveau (scripts user)
var file_share: Node3D # drag & drop de fichiers sur un avatar → rsync LAN

const LEVEL_BAKER := preload("res://scripts/baking/level_baker.gd")
const OCCLUSION_BAKER := preload("res://scripts/baking/occlusion_baker.gd")
const COMMAND_NODE := preload("res://scripts/ipc/command_node.gd")
const CONTEXT_HINTS := preload("res://scripts/ui/context_hints.gd")
const FREE_CAM_SCRIPT := preload("res://scripts/player/free_cam.gd")

# Diagnostic rendu (CYBERREALM_RENDER_DEBUG=1) : FPS + draw calls + primitives
# + VRAM toutes les RENDER_DEBUG_PERIOD_SEC, pour comparer deux machines.
const RENDER_DEBUG_ENV := "CYBERREALM_RENDER_DEBUG"
const RENDER_DEBUG_PERIOD_SEC := 2.0
var _rdi_enabled := false
var _rdi_accum := 0.0
var _rdi_frames := 0

var _selector_waiting := false # choix envoyé à portal-wlr, en attente de consommation
var interact_mode_active := false
# True quand l'événement qui a déclenché interact_mode venait de la manette
# (pour afficher le clavier virtuel à l'activation, en dehors des menus).
var _interact_pad_pressed := false

# Vue libre (Super+Shift+F) : le nœud FreeCam détaché de la caméra du joueur
# et l'avatar personnel planté à la position du joueur (visible en solo).
var _freecam: Node3D = null
var _freecam_avatar: Node = null
var _body_avatar: Node = null

# Agent d'authentification polkit : polkitd n'accepte qu'un seul agent par
# session logind, donc le nôtre ne peut s'enregistrer que si l'agent KDE hôte
# (plasma-polkit-agent) est arrêté. On le coupe au lancement du jeu et on le
# relance à la sortie. L'adresse du bus D-Bus du host est capturée AVANT que
# launch_portals() remplace DBUS_SESSION_BUS_ADDRESS par le bus privé du jeu.
var _host_session_bus := ""
# Valeur d'origine de WAYLAND_DISPLAY, capturée au boot avec _host_session_bus :
# nécessaire pour relancer l'agent polkit hôte sur le display du DESKTOP si le
# jeu a pivoté WAYLAND_DISPLAY vers un autre compositeur.
var _host_wayland_display := ""
var _host_agent_stopped := false

# Niveaux : le niveau choisi dans le menu (World, persisté) s'il existe
# encore, sinon le premier level custom de res://user/, sinon le défaut.
const LEVEL_CATALOG := preload("res://scripts/main/level_catalog.gd")
const DEFAULT_LEVEL_PATH := LEVEL_CATALOG.DEFAULT_LEVEL_PATH
const CUSTOM_LEVEL_PATH := LEVEL_CATALOG.CUSTOM_LEVEL_PATH
const SETTINGS_PATH := "user://settings.json"
# Chargement en cours d'un niveau choisi dans le menu ("" = aucun).
var _level_loading_path := ""

var _level_path := ""
var _menu_just_closed := false
# Flash blanc plein écran à la prise de capture d'écran (aucun texte).
var _flash_layer: CanvasLayer = null
var _flash_rect: ColorRect = null
var _flash_tween: Tween = null
# Vrai si le tuto a été lancé automatiquement au premier lancement : à sa
# fermeture on mémorise tutorial_seen dans les settings persistants.
var _tutorial_first_run := false
# Vrai tant que le niveau affiché est celui de l'hôte LAN (apply_host_level) :
# à la déconnexion, le joueur doit retrouver SON niveau personnel.
var _level_swapped := false
# Niveau vidé par unload_level_for_swap() (contenu libéré avant le chargement
# du niveau de l'hôte) : seuls le Player et les avatars distants y restent.
var _level_stripped := false
# Transform d'origine du Player dans le niveau personnel (capturé au boot,
# avant toute session LAN) : sert de spawn au retour après déconnexion.
var _local_spawn_transform := {}

const POLKIT_AGENT_CANDIDATES := [
	"/usr/lib/polkit-kde-authentication-agent-1",
	"/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1",
]

# Drag-and-drop icon overlay
var drag_icon_rect: TextureRect
var drag_icon_size := Vector2.ZERO

# Dedup gestes pinch : le driver Wayland de Godot génère chaque update en
# double (deux InputEventMagnifyGesture identiques par événement wire — l'écart
# de 2^24 sur get_instance_id() entre les deux le confirme). Le second forward
# multiplierait pinch_scale deux fois dans le compositeur (zoom 2× trop vite),
# on ne garde donc que le premier de la paire (même facteur dans une courte
# fenêtre temporelle).
var _last_pinch_factor := 1.0
var _last_pinch_time_msec := -1
const PINCH_DEDUP_WINDOW_MS := 100
# InputEventPanGesture.delta → valeur wl_pointer.axis (pixels de surface).
# Le driver wayland de Godot passe la valeur axis brute ; le driver kms divise
# celle de libinput par 10 (kms_input.cpp), on la remultiplie.
const KMS_PAN_TO_AXIS := 10.0

func _load_level() -> void:
	# Niveau choisi dans le menu World (persisté), sinon le premier niveau
	# custom (res://user/level.tscn, puis res://user/**/level.tscn), sinon le défaut. Les assets des niveaux custom doivent avoir été importés
	# par l'éditeur Godot (dossier res://user/) pour être chargés au runtime.
	var level_path := LEVEL_CATALOG.resolve_startup_level(LEVEL_CATALOG.read_saved_level(SETTINGS_PATH))
	print("[level] boot level: %s" % level_path)
	var scene: PackedScene = load(level_path)
	if scene == null and level_path != DEFAULT_LEVEL_PATH:
		push_error("Unable to load the level '%s', falling back to the default level" % level_path)
		level_path = DEFAULT_LEVEL_PATH
		scene = load(level_path)
	_level_path = level_path
	if scene == null:
		push_error("Unable to load the level '%s'" % level_path)
		return
	var level := scene.instantiate()
	level.name = "Level"
	add_child(level)

# Blob baked du niveau courant pour le LAN (LevelBaker) : meshes/matériaux/
# textures embarqués → le client peut charger la map même sans ses assets
# (maps custom `res://user/` jouables en LAN). Le Player est exclu du blob
# (chaque machine réutilise son joueur local) ; le spawn est transmis à part.
func _bake_level_for_lan() -> Dictionary:
	var level := get_node_or_null("Level") as Node3D
	if level == null:
		return {}
	return LEVEL_BAKER.bake(level)

# Applique le niveau de l'hôte (reçu via le LAN, sous forme de blob baked) :
# on instancie sa scène mais on RÉUTILISE le Player local (et son UI/menus) —
# tout le câblage du jeu (managers, signaux) référence ce node. Seul
# l'environnement change ; le joueur est repositionné au spawn de l'hôte
# (transmis explicitement — le blob baked exclut le Player).
func apply_host_level(scene: PackedScene, spawn_pos: Vector3 = Vector3.ZERO, spawn_rotation: Vector3 = Vector3.ZERO, spawn_scale: Vector3 = Vector3.ONE) -> bool:
	if _swap_level(scene, spawn_pos, spawn_rotation, spawn_scale, true):
		_level_swapped = true
		return true
	return false

# Retour au niveau personnel du joueur après une déconnexion LAN : même
# mécanique que apply_host_level, mais avec SA scène d'origine (_level_path)
# et SON spawn d'origine. No-op si aucun niveau hôte n'a été appliqué (hôte,
# connexion échouée avant transfert…) — le joueur est déjà chez lui.
func restore_local_level() -> bool:
	if not _level_swapped and not _level_stripped:
		return true
	var scene: PackedScene = load(_level_path)
	if scene == null:
		scene = load(DEFAULT_LEVEL_PATH)
	if scene == null:
		push_error("Unable to restore the personal level '%s'" % _level_path)
		return false
	var t: Dictionary = _local_spawn_transform
	if _swap_level(scene, t.get("pos", Vector3.ZERO), t.get("rot", Vector3.ZERO), t.get("scale", Vector3.ONE), false):
		_level_swapped = false
		return true
	return false

## Libère le contenu du niveau courant AVANT le chargement du niveau de l'hôte.
## Sans cela les deux niveaux coexistent en mémoire GPU pendant le chargement,
## puis les blocs de l'allocateur (256 Mo) restent fragmentés une fois l'ancien
## libéré : ~3 Go de mémoire GPU perdue mesurés avec Morrowind (sur un iGPU,
## c'est de la RAM). Le Player (gelé) et le conteneur des avatars distants sont
## conservés ; _swap_level() les reprend ensuite comme d'habitude. En cas
## d'échec du chargement, restore_local_level() recharge le niveau personnel.
func unload_level_for_swap() -> void:
	var level := get_node_or_null("Level")
	if level == null or _level_stripped:
		return
	var keep: Array[Node] = []
	if player != null and is_instance_valid(player):
		keep.append(player)
	var pc = lan.get("_players_container") if lan != null else null
	if pc is Node and is_instance_valid(pc):
		keep.append(pc)
	if _freecam != null and is_instance_valid(_freecam):
		_close_freecam()
	_strip_level_node(level, keep)
	_level_stripped = true
	if player != null:
		# Plus de sol : sans gel, le joueur tomberait dans le vide pendant le chargement.
		player.set_physics_process(false)
	print("[level] local level unloaded before loading the host level")

static func _strip_level_node(node: Node, keep: Array[Node]) -> void:
	for c in node.get_children():
		if keep.has(c):
			continue
		var holds_kept := false
		for k in keep:
			if c.is_ancestor_of(k):
				holds_kept = true
				break
		if holds_kept:
			_strip_level_node(c, keep)
		else:
			node.remove_child(c)
			c.queue_free()

# Changement d'environnement à la volée (menu pause → World). Refusé pendant
# une session multijoueur : le niveau baké et envoyé aux autres joueurs est
# celui sélectionné au moment d'héberger, il ne doit pas changer sous eux.
# Chargement en thread (un gros niveau prend plusieurs secondes) puis échange
# via _swap_level, en réutilisant le Player local ; le joueur apparaît au
# spawn du Player embarqué dans la nouvelle scène.
func change_level(path: String) -> void:
	if not LEVEL_CATALOG.is_valid_level_path(path) or not ResourceLoader.exists(path):
		pause_menu.set_level_status("Level not found: %s" % path)
		return
	if lan != null and lan.is_session_active():
		pause_menu.set_level_status("Can't change level during a multiplayer session.")
		return
	if _level_loading_path != "":
		pause_menu.set_level_status("Already loading %s…" % LEVEL_CATALOG.display_name(_level_loading_path))
		return
	if path == _level_path and not _level_swapped:
		pause_menu.set_level_status("%s is already loaded." % LEVEL_CATALOG.display_name(path))
		return
	var err := ResourceLoader.load_threaded_request(path, "PackedScene", true)
	if err != OK:
		pause_menu.set_level_status("Unable to load %s (%s)" % [path, error_string(err)])
		return
	_level_loading_path = path
	var label := LEVEL_CATALOG.display_name(path)
	var progress := []
	while true:
		var st := ResourceLoader.load_threaded_get_status(path, progress)
		if st != ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			break
		pause_menu.set_level_status("Loading %s… %d%%" % [label, int(float(progress[0]) * 100.0)])
		await get_tree().process_frame
	var scene := ResourceLoader.load_threaded_get(path) as PackedScene
	_level_loading_path = ""
	if scene == null:
		pause_menu.set_level_status("Unable to load %s" % label)
		return
	# Une session a pu démarrer pendant le chargement : ne rien changer.
	if lan != null and lan.is_session_active():
		pause_menu.set_level_status("Multiplayer session started — level change cancelled.")
		return
	if not _swap_level(scene, Vector3.ZERO, Vector3.ZERO, Vector3.ONE, true):
		pause_menu.set_level_status("Unable to apply %s" % label)
		return
	_level_path = path
	_level_swapped = false
	# Nouveau spawn de référence (retour après une session LAN rejointe).
	_local_spawn_transform = {"pos": player.position, "rot": player.rotation, "scale": player.scale}
	pause_menu.on_level_changed(path)
	print("[level] switched to %s" % path)

func get_current_level_path() -> String:
	return _level_path

## Nom du monde affiché par le menu pause (« Host's world » quand on joue sur
## le niveau reçu d'un hôte LAN).
func get_current_level_label() -> String:
	if _level_swapped:
		return "Host's world"
	return LEVEL_CATALOG.display_name(_level_path) if _level_path != "" else "—"

func is_level_loading() -> bool:
	return _level_loading_path != ""

## Réglages que le niveau porte sur son Player (profondeur limite) : reportés sur le Player local conservé.
static func _apply_level_player_settings(level_player: Node, local_player: Node) -> void:
	if "MaxDepth" in level_player and "MaxDepth" in local_player:
		local_player.set("MaxDepth", level_player.get("MaxDepth"))
		local_player.set_meta("level_max_depth", level_player.get("MaxDepth"))

# Remplace le niveau courant par `scene` en réutilisant le Player local, puis
# le repositionne au transform transmis. `use_scene_player_spawn` : si vrai et
# qu'aucun spawn n'est transmis, utiliser celui du Player embarqué dans la
# scène (comportement apply_host_level) ; sinon le transform passé fait foi.
func _swap_level(scene: PackedScene, spawn_pos: Vector3, spawn_rotation: Vector3, spawn_scale: Vector3, use_scene_player_spawn: bool) -> bool:
	if scene == null:
		return false
	# Le changement de niveau (join/host LAN) termine la vue libre : le joueur
	# est repositionné au spawn, l'ancre avatar serait périmée.
	if _freecam != null and is_instance_valid(_freecam):
		_close_freecam()
	_spawn_body_avatar.call_deferred()      # échelle d'apparition du joueur potentiellement différente
	var old_level := get_node_or_null("Level") as Node3D
	if old_level == null:
		return false
	var new_level := scene.instantiate()
	if new_level == null:
		return false
	var old_player := old_level.find_child("Player", true, false) as Node3D
	var scene_player := new_level.find_child("Player", true, false) as Node3D
	if use_scene_player_spawn and scene_player != null and spawn_pos == Vector3.ZERO:
		spawn_pos = scene_player.position
		spawn_rotation = scene_player.rotation
		spawn_scale = scene_player.scale
	if old_player != null:
		# Enfants du Player apportés par le niveau (lampe…) : ceux de l'ancien niveau partent, ceux du nouveau
		# (embarqués dans le blob de l'hôte, ou présents dans la scène locale) sont reportés sur le Player local.
		# Sans cela chaque joueur gardait la lampe de SON niveau local, pas celle du niveau joué.
		for c in old_player.get_children():
			if LEVEL_BAKER.is_level_player_child(old_player, c):
				old_player.remove_child(c)
				c.queue_free()
		if scene_player != null:
			for c in scene_player.get_children():
				if LEVEL_BAKER.is_level_player_child(scene_player, c):
					scene_player.remove_child(c)
					c.set_meta(LEVEL_BAKER.LEVEL_PLAYER_CHILD_META, true)
					old_player.add_child(c)
		var new_parent: Node = new_level
		var idx := -1
		if scene_player != null:
			_apply_level_player_settings(scene_player, old_player)
			new_parent = scene_player.get_parent()
			idx = scene_player.get_index()
			new_parent.remove_child(scene_player)
			# Les exports des scripts du niveau (Boat.player…) visent le
			# placeholder : les rediriger vers le vrai Player avant _ready.
			_rebind_refs(new_level, scene_player, old_player)
			scene_player.queue_free()
		old_player.get_parent().remove_child(old_player)
		new_parent.add_child(old_player)
		if idx >= 0:
			new_parent.move_child(old_player, idx)
		old_player.position = spawn_pos
		old_player.rotation = spawn_rotation
		old_player.scale = spawn_scale
		if "spawn_pos" in old_player:
			old_player.set("spawn_pos", spawn_pos)
		if "spawn_rotation" in old_player:
			old_player.set("spawn_rotation", spawn_rotation)
		if "spawn_scale" in old_player:
			old_player.set("spawn_scale", spawn_scale)
	# Bascule du manager LAN AVANT de libérer l'ancien niveau (les avatars
	# distants sont déplacés vers le nouveau conteneur).
	if lan:
		lan.on_level_swapped(new_level)
	for c in old_level.get_children():
		old_level.remove_child(c)
		c.queue_free()
	# Retirer l'ancien niveau de l'arbre AVANT d'ajouter le nouveau : sinon
	# add_child() renomme le nouveau (conflit de nom "Level") en "@Node3D@…"
	# et tout le $Level/… du jeu casse.
	remove_child(old_level)
	old_level.queue_free()
	new_level.name = "Level"
	add_child(new_level)
	if _level_stripped:
		_level_stripped = false
		if player != null:
			player.set_physics_process(true)
	# Niveau appliqué : son 1er rendu compile les shaders. Les avatars distants
	# restent invisibles jusqu'à ce que le niveau soit stable, puis sont
	# préchauffés hors viewport principal (évite un TDR au 1er rendu d'un
	# avatar skinné custom combiné aux captures Wayland).
	if lan:
		lan.mark_level_stable()
	# Occluders runtime pour la map appliquée (custom ou blob LAN) : réduit la
	# charge GPU en intérieur (l'occlusion culling ne dessine plus ce qui est
	# derrière les murs/gros volumes). No-op si la scène embarque déjà un
	# OccluderInstance3D baké dans l'éditeur.
	if OCCLUSION_BAKER.bake(new_level) > 0:
		print("[occ] occlusion culling generated for the applied level")
	# Ré-appliquer les réglages environnement persistés : le niveau appliqué
	# possède son propre WorldEnvironment (valeurs de SA scène), on remet les
	# toggles/ajustements validés dans le menu pause.
	_apply_environment_settings(pause_menu.get_environment_settings())
	return true

# Réglages environnement : le niveau est PRIORITAIRE sur les settings.
# - toggles : si la scène du niveau active l'effet, il reste actif quoi qu'en
#   disent les settings ; sinon le setting s'applique.
# - ajustements : si la scène du niveau active adjustment_*, ses valeurs sont
#   conservées ; sinon les settings s'appliquent.
# Les valeurs d'origine du niveau sont capturées une seule fois (meta sur
# l'Environment), sinon un 2e appel lirait nos propres valeurs écrasées.
const ENV_TOGGLE_KEYS := [
	"ssr_enabled", "ssao_enabled", "ssil_enabled", "sdfgi_enabled",
	"glow_enabled", "fog_enabled", "volumetric_fog_enabled",
]
const ENV_ADJUST_KEYS := [
	"adjustment_brightness", "adjustment_contrast", "adjustment_saturation",
]
const ENV_LEVEL_META := "level_env_values"

func _apply_environment_settings(settings: Dictionary) -> void:
	_update_window_color_comp.call_deferred()
	if settings.is_empty():
		return
	var we := _level_world_environment()
	if we == null or we.environment == null:
		return
	var env := we.environment
	if not env.has_meta(ENV_LEVEL_META):
		var base := {"adjustment_enabled": env.adjustment_enabled}
		for key in ENV_TOGGLE_KEYS + ENV_ADJUST_KEYS:
			base[key] = env.get(key)
		env.set_meta(ENV_LEVEL_META, base)
	var level_vals: Dictionary = env.get_meta(ENV_LEVEL_META)

	# Les réglages du joueur priment ; les valeurs du niveau ne servent que de
	# défaut pour les clés que le joueur n'a pas encore réglées.
	for key in ENV_TOGGLE_KEYS:
		env.set(key, settings[key] if settings.has(key) else level_vals[key])

	env.adjustment_enabled = settings.get("adjustment_enabled", level_vals["adjustment_enabled"])
	for key in ENV_ADJUST_KEYS:
		env.set(key, settings[key] if settings.has(key) else level_vals[key])

# Les fenêtres 3D ne doivent subir ni le tonemap ni l'ajustement couleur de
# l'Environment (post-traitement du viewport) : leurs shaders appliquent
# l'inverse via les globals window_tm (mode, white, exposition) et window_bcs
# (luminosité, contraste, saturation).
func _update_window_color_comp() -> void:
	var bcs := Vector3.ONE
	var tm := Color(0, 1, 1, 0)
	var we := _level_world_environment()
	if we != null and we.environment != null:
		var env := we.environment
		if env.adjustment_enabled:
			bcs = Vector3(env.adjustment_brightness, env.adjustment_contrast, env.adjustment_saturation)
		tm = Color(float(env.tonemap_mode), maxf(1.0, env.tonemap_white), env.tonemap_exposure, 0.0)
	RenderingServer.global_shader_parameter_set("window_bcs", bcs)
	RenderingServer.global_shader_parameter_set("window_tm", tm)

var _private_config := ""

func _apply_app_theme() -> void:
	if _private_config == "":
		return
	var scheme: String = pause_menu.get_color_scheme()
	AppThemeScript.apply(scheme)
	AppThemeScript.apply_kde_colors(scheme, pause_menu.get_accent_color())

func _level_world_environment() -> WorldEnvironment:
	var level := get_node_or_null("Level")
	if level == null:
		return null
	return _search_world_environment(level)

func _search_world_environment(node: Node) -> WorldEnvironment:
	if node is WorldEnvironment:
		return node as WorldEnvironment
	for child in node.get_children():
		var found := _search_world_environment(child)
		if found != null:
			return found
	return null

func _add_manager(script: Script, node_name: String) -> Node3D:
	var node := Node3D.new()
	node.name = node_name
	node.set_script(script)
	add_child(node)
	return node

func _init() -> void:
	# Le niveau (level custom de l'utilisateur, sinon level par défaut) est
	# instancié en premier, avant les sous-systèmes.
	_load_level()

func _ready() -> void:
	_setup_waypoints()
	# Spawn d'origine du joueur dans SON niveau (le Player._ready() vient de
	# le capturer) : référence pour restore_local_level() après une déconnexion
	# LAN. À capturer avant toute session, rien n'a encore bougé le joueur.
	_local_spawn_transform = {"pos": player.position, "rot": player.rotation, "scale": player.scale}
	# Occluders runtime pour le niveau de boot (custom ou défaut). Le niveau
	# est dans l'arbre : les transforms globaux sont valides.
	if OCCLUSION_BAKER.bake($Level as Node3D) > 0:
		print("[occ] occlusion culling generated for the boot level")

	# Diagnostic rendu : GPU + méthode de rendu une fois, puis stats
	# périodiques si CYBERREALM_RENDER_DEBUG=1.
	print("[render] GPU: %s — method: %s" % [
		RenderingServer.get_video_adapter_name(),
		RenderingServer.get_current_rendering_method(),
	])
	_rdi_enabled = OS.get_environment(RENDER_DEBUG_ENV) == "1"
	if _rdi_enabled:
		# Mesure GPU/CPU du viewport principal, lue dans le diagnostic périodique.
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	# S'auto-déclare : sans cette ligne, un log sans "[render] fps=" est
	# ambigu (variable d'env non arrivée au process ? _process gelé ?). On écrit
	# donc l'état, pour qu'un log muet se lise sans deviner.
	print("[render] diagnostic periodique : %s" % [
		"ACTIF (fps toutes les %.1fs)" % RENDER_DEBUG_PERIOD_SEC if _rdi_enabled
		else "INACTIF — %s absent de l'environnement du process" % RENDER_DEBUG_ENV,
	])

	# Plafond FPS surchargeable : le projet tourne à run/max_fps=60 (rendre
	# plus vite que l'écran ne sert qu'à chauffer). CYBERREALM_MAX_FPS=30
	# réduit encore l'utilisation GPU sans toucher au projet ; 0 = illimité.
	var max_fps_env := OS.get_environment("CYBERREALM_MAX_FPS")
	if max_fps_env != "":
		Engine.max_fps = int(max_fps_env)
		print("[render] max_fps = ", Engine.max_fps)

	# Diagnostic : la rotation de la vue est posée dans _input, hors tick physique ; avec
	# l'interpolation physique elle n'apparaît qu'au tick suivant puis est lissée sur un tick
	# de plus, d'où un viseur en retard. CYBERREALM_PHYS_INTERP=0 la coupe pour comparer
	# (le déplacement du joueur saccade alors au rythme des ticks).
	if OS.get_environment("CYBERREALM_PHYS_INTERP") == "0":
		get_tree().root.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		print("[render] physics_interpolation désactivée")

	# Capturé avant launch_portals() qui remplace DBUS_SESSION_BUS_ADDRESS par
	# le bus privé du jeu (sinon systemctl --user viserait le mauvais bus).
	_host_session_bus = OS.get_environment("DBUS_SESSION_BUS_ADDRESS")
	# Display Wayland d'origine du desktop (même garde-fou que ci-dessus : si le
	# jeu pivote WAYLAND_DISPLAY, on conserve la valeur hôte pour relancer
	# l'agent polkit GNOME sur le bon display à la sortie).
	_host_wayland_display = OS.get_environment("WAYLAND_DISPLAY")

	# Sous-systèmes, créés avant toute connexion de signal.
	win3d = _add_manager(preload("res://scripts/windows/windows_3d.gd"), "Windows3D")
	focus = _add_manager(preload("res://scripts/windows/focus_mode.gd"), "FocusMode")
	layers = _add_manager(preload("res://scripts/windows/layer_surfaces.gd"), "LayerSurfaces")
	pins = _add_manager(preload("res://scripts/windows/pinned_windows.gd"), "PinnedWindows")
	fx = _add_manager(preload("res://scripts/windows/effects.gd"), "Effects")
	presenter = _add_manager(preload("res://scripts/windows/present_manager.gd"), "PresentManager")
	# Raccourcis globaux (portail GlobalShortcuts) : moitié « clavier » du backend
	# compositors/portal-shortcuts. Nœud simple (pas Node3D) : aucune scène 3D.
	global_shortcuts = Node.new()
	global_shortcuts.name = "GlobalShortcuts"
	global_shortcuts.set_script(preload("res://scripts/input/global_shortcuts.gd"))
	add_child(global_shortcuts)

	win3d.setup(compositor, player)
	focus.setup(compositor, player, ui, win3d, keyboard)
	layers.setup(compositor, player, ui, focus, pause_menu, window_menu, keyboard)
	layers.win3d = win3d
	pins.setup(ui, focus, layers, compositor)
	# Loupe sur un PiP : la souris est capturée pour recadrer, elle ne doit donc
	# plus piloter la caméra du joueur et le monde se fige.
	pins.zoom_changed.connect(_on_pin_zoom_changed)
	fx.setup(win3d)
	win3d.window_interacted.connect(fx.on_window_interacted)
	presenter.setup(compositor)
	# Session KMS multi-écran : fond d'écran + fenêtres choisies sur les autres écrans.
	# Branché avant start_headless pour voir toutes les fenêtres et layers mappés.
	secondary_screens = Node.new()
	secondary_screens.name = "SecondaryScreens"
	secondary_screens.set_script(preload("res://scripts/windows/secondary_screens.gd"))
	add_child(secondary_screens)
	secondary_screens.setup(compositor, win3d, focus, pause_menu.get_secondary_screens())
	pause_menu.secondary_screens_changed.connect(Callable(secondary_screens, "apply"))
	pause_menu.page_system.open_windows = Callable(secondary_screens, "get_open_windows")
	# La souris passe sur les écrans secondaires par les bords de la disposition des écrans.
	secondary_pointer = Node.new()
	secondary_pointer.name = "SecondaryPointer"
	secondary_pointer.set_script(preload("res://scripts/windows/secondary_pointer.gd"))
	secondary_pointer.screens = secondary_screens
	secondary_pointer.compositor = compositor
	secondary_pointer.focus = focus
	secondary_pointer.player = player
	secondary_pointer.layers = layers
	secondary_pointer.can_leave = _pointer_can_leave
	secondary_pointer.process_mode = Node.PROCESS_MODE_ALWAYS
	# Dernier enfant de la racine : son _input passe AVANT celui des menus du jeu (GameMenu remet la souris
	# visible à chaque mouvement) et de la scène ; il suit la vie de la salle.
	get_tree().root.add_child.call_deferred(secondary_pointer)
	tree_exiting.connect(secondary_pointer.queue_free)
	compositor.window_unmapped.connect(secondary_pointer.on_window_unmapped)
	compositor.pointer_lock_changed.connect(secondary_pointer.on_pointer_lock_changed)

	# Disposition des fenêtres retrouvée d'une session à l'autre (scripts/main/window_layouts.gd).
	# window_unmapped est branché AVANT les autres gestionnaires : l'état épinglé / focus de la
	# fenêtre doit être relevé avant que pins et focus ne le défassent.
	window_layouts = Node.new()
	window_layouts.name = "WindowLayouts"
	window_layouts.set_script(preload("res://scripts/main/window_layouts.gd"))
	add_child(window_layouts)
	window_layouts.setup(compositor, win3d, focus, pins)
	window_layouts.level_key = Callable(self, "_waypoint_level_key")
	# Une seule option pour les deux : apps relancées ET fenêtres replacées.
	window_layouts.enabled = Callable(pause_menu, "is_session_restore_enabled")
	window_layouts.reopen = Callable(pause_menu, "is_session_restore_enabled")
	compositor.window_unmapped.connect(window_layouts.on_window_unmapped)
	# Fenêtres privées (Super+Ctrl+H) : noires dans le partage d'écran, mémorisées par app.
	capture_privacy = Node.new()
	capture_privacy.name = "CapturePrivacy"
	capture_privacy.set_script(preload("res://scripts/windows/capture_privacy.gd"))
	add_child(capture_privacy)
	capture_privacy.setup(compositor, win3d, focus, pins, window_menu)
	win3d.window_created.connect(capture_privacy.on_window_created)
	presenter.privacy = capture_privacy
	capture_privacy.keyboard = keyboard
	capture_privacy.hide_keyboard = pause_menu.is_osk_hidden_from_capture
	win3d.window_created.connect(window_layouts.on_window_created)
	compositor.window_title_changed.connect(window_layouts.on_window_title_changed)
	compositor.window_texture_updated.connect(window_layouts.on_window_texture_updated)

	compositor.window_mapped.connect(_on_window_mapped)
	compositor.window_unmapped.connect(focus.on_window_unmapped)
	compositor.window_unmapped.connect(pins.on_window_unmapped)
	compositor.window_unmapped.connect(fx.on_window_unmapped)
	compositor.window_unmapped.connect(win3d.on_window_unmapped)
	compositor.window_decorations_changed.connect(win3d.on_window_decorations_changed)
	compositor.window_title_changed.connect(win3d.on_window_title_changed)
	compositor.window_texture_updated.connect(_on_window_texture_updated)
	compositor.popup_mapped.connect(_on_popup_mapped)
	compositor.popup_unmapped.connect(_on_popup_unmapped)
	compositor.popup_texture_updated.connect(_on_popup_texture_updated)
	compositor.pointer_lock_changed.connect(focus.on_pointer_lock_changed)
	focus.zone_capture_selected.connect(_on_focus_zone_capture)
	compositor.drag_icon_updated.connect(_on_drag_icon_updated)
	compositor.drag_icon_removed.connect(_on_drag_icon_removed)
	compositor.layer_surface_mapped.connect(layers.on_layer_surface_mapped)
	compositor.layer_surface_unmapped.connect(layers.on_layer_surface_unmapped)
	compositor.layer_surface_texture_updated.connect(layers.on_layer_surface_texture_updated)
	compositor.layer_surface_layout_changed.connect(layers.on_layer_surface_layout_changed)
	compositor.layer_surface_keyboard_interactive_changed.connect(layers.on_layer_surface_keyboard_interactive_changed)
	compositor.layer_popup_mapped.connect(layers.on_layer_popup_mapped)
	compositor.session_lock_locked.connect(layers.on_session_lock_locked)
	compositor.session_lock_unlocked.connect(layers.on_session_lock_unlocked)
	compositor.session_lock_surface_texture_updated.connect(layers.on_session_lock_surface_texture_updated)

	# Barres de tâches (foreign-toplevel-management) et raccourcis capturés par une fenêtre
	# (keyboard-shortcuts-inhibit) : voir scripts/main/toplevel_bridge.gd.
	toplevel_bridge = Node.new()
	toplevel_bridge.name = "ToplevelBridge"
	toplevel_bridge.set_script(preload("res://scripts/main/toplevel_bridge.gd"))
	add_child(toplevel_bridge)
	toplevel_bridge.setup(compositor, win3d, focus, fx, pause_menu)
	toplevel_bridge.can_enter_focus = func() -> bool:
		return not player.freecam_active and not pause_menu.visible
	toplevel_bridge.is_on_secondary_screen = secondary_screens.is_on_screen
	win3d.window_created.connect(fx.on_window_created)

	compositor.start_headless()
	# Écrans secondaires capturables par le partage d'écran (sélecteur OBS).
	secondary_screens.privacy = capture_privacy
	capture_privacy.extra_controls = secondary_screens.game_overflow_controls
	secondary_screens.start_capture_outputs()
	# Son spatialisé des fenêtres : les apps lancées par le jeu visent la sortie « cyberrealm-spatial », qui n'existe
	# que si l'option est active (window_audio.gd) ; absente, elles gardent la sortie par défaut. PULSE_SINK pour les
	# apps PulseAudio ; les apps PipeWire natives (mpv) y sont dirigées par le jeu (AudioShare::route_native_streams,
	# qui les reconnaît à ce PULSE_SINK dans leur environnement). Vérifié : un flux d'ENREGISTREMENT qui vise une sortie reste sur le micro par défaut
	# (WirePlumber ne le relie pas au monitor de la sortie). Pas de PIPEWIRE_NODE : PipeWire en fait le target.object
	# de TOUS les flux natifs du processus, vidéo comprise → partage d'écran (portal-wlr, OBS, Discord) cassé.
	for k in GAME_APP_ENV:
		compositor.set_app_env(k, GAME_APP_ENV[k])
	# Les apps gardent le vrai XDG_CONFIG_HOME (~/.config). Plus de dossier privé
	# dans $XDG_RUNTIME_DIR : il masquait la config réelle (Firefox, Konsole, fish)
	# dès qu'il était reconstruit à partir d'un autre dossier. Conséquence :
	# _private_config reste "" et le thème des apps (_apply_app_theme) n'est pas appliqué.
	# Variables de l'utilisateur (menu pause) : par-dessus celles du jeu.
	_on_app_env_changed(pause_menu.get_app_env())
	# Purge un éventuel handshake de capture périmé : si le jeu ou portal-wlr
	# s'est terminé pendant l'attente d'un choix (cyberrealm-capture-pending),
	# le fichier reste dans $XDG_RUNTIME_DIR entre deux sessions. Sans purge,
	# _poll_capture_pending() ouvrirait le sélecteur au lancement suivant alors
	# qu'aucune source OBS ne demande de capture.
	_cleanup_stale_capture_files()
	# Purge les blobs LAN périmés dans user:// (app_userdata) : bakes de
	# niveau/avatar transférés lors de sessions précédentes. Les IDs de pair
	# étant aléatoires à chaque session, avatar_peer_<id>.scn n'est jamais
	# réutilisé et s'accumule sinon indéfiniment. Au démarrage, aucune session
	# LAN n'est active : ces fichiers sont forcément obsolètes.
	_cleanup_stale_user_files()
	# Portails de capture pour OBS : xdg-desktop-portal (backend wlr) +
	# xdg-desktop-portal-wlr, dans la session du jeu (socket cyberrealm-0).
	# IMPORTANT : sans set_portal_backend, XDG_CURRENT_DESKTOP hérite de
	# "KDE" (le jeu est lancé depuis Plasma) → le xdg-desktop-portal privé
	# route ScreenCast vers le backend kde (xdg-desktop-portal-kde), qui
	# exige KWin sur le compositeur → échec "denied or cancelled by user".
	# "dwl:wlr" fait matcher wlr-portals.conf → backend wlr (vérifié).
	compositor.set_portal_backend("dwl:wlr")
	# Déclare le backend GlobalShortcuts au xdg-desktop-portal privé (avant son
	# lancement), puis le démarre une fois le bus privé créé par launch_portals().
	global_shortcuts.prepare()
	compositor.launch_portals()
	global_shortcuts.start_backend(compositor)
	# Pont avec le bureau (MPRIS, notifications) pour les objets du monde : après launch_portals pour hériter
	# du bus privé du jeu ; le bus de l'hôte lui est passé (scripts/main/desktop_bridge.gd).
	desktop_bridge = Node.new()
	desktop_bridge.name = "DesktopBridge"
	desktop_bridge.set_script(preload("res://scripts/main/desktop_bridge.gd"))
	add_child(desktop_bridge)
	desktop_bridge.start(_host_session_bus)
	# Les layer surfaces sont ancrées à l'écran : le compositeur doit
	# connaître la taille du viewport pour le layout (arrange_layer_surfaces).
	_sync_output_size()
	# Changement de mode à chaud (session KMS, menu Display) : nouvelle taille.
	get_viewport().size_changed.connect(_sync_output_size)
	# Layout clavier sauvegardé (menu pause) appliqué avant le lancement des apps.
	var kl: Dictionary = pause_menu.get_keyboard_layout()
	compositor.set_keyboard_layout(kl.get("layout", "fr"), kl.get("variant", ""))
	# Thème/taille du curseur (menu pause) : avant le lancement des apps, qui
	# héritent de XCURSOR_THEME/XCURSOR_SIZE.
	var ct: Dictionary = pause_menu.get_cursor_theme()
	_on_cursor_theme_changed(ct["theme"], ct["size"])
	# Agent d'authentification polkit (menu pause) : stopper l'agent KDE hôte
	# puis lancer le nôtre dans la session du jeu (bus D-Bus privé) pour que
	# les demandes d'autorisation (pkexec...) affichent leur dialogue sur le
	# compositeur du jeu.
	var polkit_agent := _find_polkit_agent()
	if polkit_agent != "":
		_stop_host_polkit_agent()
	compositor.set_polkit_agent(polkit_agent)
	# Display X11 du jeu : KWin 6.8+ (MAJ d'octobre 2026) héberge déjà :0 et
	# :1 (--xwayland-init-display :1) — un satellite fixé sur :1 échouait
	# ("server already running") et les apps X11 atterrissaient sur le bureau
	# KDE via l'XAUTHORITY hérité de la session Plasma. On choisit donc un
	# display libre et on le publie tout de suite pour cyberrealm-launch
	# (aucun laps de temps avant la publication, cyberrealm-0 existe déjà).
	var x11_display := ":%d" % X11Display.pick_free_display()
	if x11_display == ":-1":
		push_error("wayland_room: aucun display X11 libre — XWayland non démarré")
	else:
		if not X11Display.write_runtime_file(OS.get_environment("XDG_RUNTIME_DIR"), x11_display):
			push_error("wayland_room: publication du display %s impossible (cyberrealm-x11-display)" % x11_display)
		compositor.launch_app("xwayland-satellite %s" % x11_display)
		await get_tree().create_timer(0.2).timeout
		compositor.set_x11_display(x11_display)
	# Apps à lancer automatiquement au démarrage (configurées depuis le menu pause)
	for cmd in pause_menu.get_startup_apps():
		compositor.launch_app(cmd)
	# Reprise de session : les apps encore ouvertes à la dernière fermeture du jeu.
	# L'agent polkit est lancé par le jeu lui-même : jamais relancé par la reprise.
	window_layouts.restore_session(pause_menu.get_startup_apps() + [_find_polkit_agent()])
	# Setup du menu de navigation entre fenêtres
	window_menu.setup(compositor, _get_window_texture, _get_window_shared, win3d.get_grabbed_window_id)
	window_menu.action_grab.connect(_on_window_menu_grab)
	window_menu.action_focus.connect(_on_window_menu_focus)
	window_menu.action_toggle_hide.connect(_on_window_menu_toggle_hide)
	window_menu.action_find.connect(_on_window_menu_find)
	window_menu.action_pin.connect(_on_window_menu_pin)
	window_menu.action_share.connect(_on_window_menu_share)
	window_menu.action_screenshot.connect(_on_window_menu_screenshot)
	window_menu.action_quit.connect(_on_window_menu_quit)
	window_menu.action_private.connect(_on_window_menu_private)
	window_menu.action_orbit.connect(_on_window_menu_orbit)
	window_menu.action_orbit_group.connect(_on_window_menu_orbit_group)
	window_menu.action_grab_group.connect(_on_window_menu_grab_group)
	window_menu.action_send_to_screen.connect(_on_window_menu_send_to_screen)
	# Toute action du menu sur une fenêtre (sauf FIND, qui pilote l'effet) éteint son X-RAY.
	for sig in [window_menu.action_grab, window_menu.action_focus, window_menu.action_toggle_hide,
			window_menu.action_pin, window_menu.action_share, window_menu.action_screenshot,
			window_menu.action_quit, window_menu.action_private, window_menu.action_orbit,
			window_menu.action_orbit_group, window_menu.action_grab_group, window_menu.action_send_to_screen]:
		(sig as Signal).connect(func(wid: int) -> void: win3d.window_interacted.emit(wid))
	window_menu.setup_states(capture_privacy.is_private, win3d.is_window_orbiting,
		func() -> bool: return not secondary_screens.get_picker_screens().is_empty(),
		win3d.can_group_grab, win3d.is_group_grabbed)
	window_menu.menu_closed.connect(_on_window_menu_closed)
	# Sélecteur de cible de capture OBS : ouvert quand portal-wlr signale une
	# nouvelle source « Screen Capture (PipeWire) » (cyberrealm-capture-pending).
	capture_selector.setup(compositor)
	capture_selector.extra_screens = Callable(secondary_screens, "get_capture_targets")
	capture_selector.target_chosen.connect(_on_capture_selector_chosen)
	capture_selector.selector_cancelled.connect(_on_capture_selector_cancelled)
	# Bind send_to_screen : sélecteur de l'écran secondaire et de la case.
	var picker_layer := CanvasLayer.new()
	picker_layer.name = "ScreenPickerLayer"
	player.add_child(picker_layer)
	screen_picker = PanelContainer.new()
	screen_picker.name = "ScreenPicker"
	screen_picker.set_script(preload("res://scripts/ui/screen_picker.gd"))
	picker_layer.add_child(screen_picker)
	screen_picker.slot_chosen.connect(_on_screen_picker_chosen)
	screen_picker.screens_provider = Callable(secondary_screens, "get_picker_screens")
	screen_picker.store_setting = Callable(pause_menu, "store_secondary_screen")

	pause_menu.visibility_changed.connect(_on_pause_menu_visibility_changed)
	pause_menu.visibility_changed.connect(_on_menu_visibility_changed)
	window_menu.visibility_changed.connect(_on_menu_visibility_changed)
	pause_menu.app_launch_requested.connect(compositor.launch_app)
	pause_menu.quit_requested.connect(_on_quit_requested)
	pause_menu.keyboard_layout_changed.connect(compositor.set_keyboard_layout)
	pause_menu.polkit_agent_changed.connect(_on_polkit_agent_changed)
	pause_menu.cursor_theme_changed.connect(_on_cursor_theme_changed)
	pause_menu.app_env_changed.connect(_on_app_env_changed)
	pause_menu.pins_layer_changed.connect(_on_pins_layer_changed)
	pause_menu.pins_opacity_changed.connect(_on_pins_opacity_changed)
	pause_menu.pins_position_changed.connect(_on_pins_position_changed)
	# Bordure de la loupe des pins = couleur d'accentuation.
	pause_menu.accent_color_changed.connect(pins.set_pins_border_color)
	# Accent : aussi publié aux applications via le portail Settings.
	global_shortcuts.set_accent(UITheme.accent_color)
	pause_menu.accent_color_changed.connect(global_shortcuts.set_accent)
	global_shortcuts.set_color_scheme(pause_menu.get_color_scheme())
	pause_menu.color_scheme_changed.connect(global_shortcuts.set_color_scheme)
	# Thème des apps Qt/GTK (icônes + couleurs KDE) : fichiers de config, réécrits
	# après un court délai (le sélecteur de couleur émet en continu pendant le drag).
	_app_theme_timer = Timer.new()
	_app_theme_timer.one_shot = true
	_app_theme_timer.wait_time = 0.4
	_app_theme_timer.timeout.connect(_apply_app_theme)
	add_child(_app_theme_timer)
	_apply_app_theme()
	pause_menu.color_scheme_changed.connect(func(_s: String): _app_theme_timer.start())
	pause_menu.accent_color_changed.connect(func(_c: Color): _app_theme_timer.start())
	pause_menu.pins_size_divisor_changed.connect(_on_pins_size_divisor_changed)
	# Appliquer la couche, la transparence, la position, la taille et la couleur
	# de bordure des fenêtres épinglées
	pins.set_pins_above_focus(pause_menu.get_pins_above_focus())
	pins.set_pins_opacity(pause_menu.get_pins_opacity())
	pins.set_pins_position(pause_menu.get_pins_position())
	# La taille d'abord : elle recalcule PIN_SIZE, dont dépend le ratio utilisé
	# par la loupe.
	pins.set_pins_size_divisor(pause_menu.get_pins_size_divisor())
	pins.set_pins_border_color(pause_menu.get_accent_color())
	# Appliquer les réglages graphiques & contrôles
	pause_menu._apply_aa(pause_menu.get_aa_mode())
	Engine.max_fps = pause_menu.get_fps_limit()
	player.mouse_sensitivity = 0.002 * pause_menu.get_mouse_sens_mult()
	player.pad_look_speed = 2.5 * pause_menu.get_pad_look_sens_mult()
	focus.SPEED = 700.0 * pause_menu.get_focus_stick_sens_mult()
	layers.SPEED = 700.0 * pause_menu.get_focus_stick_sens_mult()
	pause_menu.mouse_sens_changed.connect(func(mult: float):
		player.mouse_sensitivity = 0.002 * mult
	)
	pause_menu.pad_look_sens_changed.connect(func(mult: float):
		player.pad_look_speed = 2.5 * mult
	)
	player.set_gyro_aim_enabled(pause_menu.is_gyro_aim_enabled())
	player.gyro_speed = pause_menu.get_gyro_sens_mult()
	pause_menu.gyro_aim_changed.connect(func(enabled: bool):
		player.set_gyro_aim_enabled(enabled)
	)
	pause_menu.gyro_sens_changed.connect(func(mult: float):
		player.gyro_speed = mult
	)
	pause_menu.focus_stick_sens_changed.connect(func(mult: float):
		focus.SPEED = 700.0 * mult
		layers.SPEED = 700.0 * mult
	)
	pause_menu.graphics_settings_changed.connect(func(_aa: String, fps: int):
		Engine.max_fps = fps
	)
	win3d.set_snapping_enabled(not pause_menu.is_snapping_disabled())
	pause_menu.snapping_disabled_changed.connect(func(disabled: bool):
		win3d.set_snapping_enabled(not disabled)
	)
	pause_menu.ui_hides_names_changed.connect(func(_on: bool):
		_refresh_name_labels()
	)
	pause_menu.environment_settings_changed.connect(func(settings: Dictionary):
		_apply_environment_settings(settings)
	)
	# Réglages environnement persistés : appliqués au WorldEnvironment du niveau
	# de boot (SSR/SSAO/SDFGI/ajustements…) et re-appliqués après chaque swap.
	_apply_environment_settings(pause_menu.get_environment_settings())
	# Menu radial contextuel (B sur manette)
	radial_menu.radial_action.connect(_on_radial_action)
	# Clavier virtuel
	keyboard.setup(compositor, pause_menu, radial_menu)
	keyboard.keyboard_closed.connect(_on_keyboard_closed)
	pause_menu.setup_keyboard(keyboard)
	# Tout menu du jeu qui s'ouvre masque le clavier virtuel et quitte le mode
	# interaction (le clavier n'a de raison d'être qu'en jeu, jamais derrière
	# un menu). Le clavier lui-même (un GameMenu aussi) n'est PAS branché ici.
	for menu: Control in [pause_menu, window_menu, radial_menu, capture_selector, screen_picker, tutorial]:
		menu.visibility_changed.connect(_on_game_menu_visibility_changed.bind(menu))

	# Tutoriel de premier lancement : capture les menus réels et montre les
	# commandes. Se relance via pause_menu → Tutorial.
	tutorial.setup(pause_menu, radial_menu, window_menu)
	tutorial.closed.connect(_on_tutorial_closed)

	# Multijoueur LAN : l'hôte est serveur, chaque machine garde son propre
	# compositeur/bureau, seuls les avatars des joueurs sont partagés.
	lan = Node.new()
	lan.name = "LAN"
	lan.set_script(preload("res://scripts/network/lan_manager.gd"))
	add_child(lan)
	# Couleur du joueur en LAN (pseudo du chat, annotations, contrôle à distance) : la couleur d'accentuation.
	lan.setup(get_node("Level") as Node3D, pause_menu.get_lan_player_name(), pause_menu.get_accent_color())
	lan.level_bake_provider = _bake_level_for_lan
	lan.level_apply_requested.connect(apply_host_level)
	lan.local_level_restore_requested.connect(restore_local_level)
	lan.level_unload_requested.connect(unload_level_for_swap)
	# Diffusée après un court délai : le sélecteur de couleur émet en continu pendant le glissé.
	var lan_color_timer := Timer.new()
	lan_color_timer.one_shot = true
	lan_color_timer.wait_time = 0.4
	lan_color_timer.timeout.connect(func(): lan.update_local_color(pause_menu.get_accent_color()))
	add_child(lan_color_timer)
	pause_menu.accent_color_changed.connect(func(_c: Color): lan_color_timer.start())
	pause_menu.lan_avatar_changed.connect(lan.set_selected_avatar)
	pause_menu.level_change_requested.connect(change_level)
	pause_menu.set_level_ref(self)
	pause_menu.lan_name_changed.connect(lan.update_local_name)
	# Avatar choisi au menu LAN (persisté) : appliqué avant tout host/join.
	lan.set_selected_avatar(pause_menu.get_lan_avatar_path())
	# Corps du joueur local (full body awareness) : reconstruit quand l'avatar ou le nom changent.
	pause_menu.lan_avatar_changed.connect(func(_p): _spawn_body_avatar.call_deferred())
	pause_menu.fullbody_changed.connect(func(_on): _refresh_body_view())
	pause_menu.head_bob_changed.connect(func(_on): _refresh_body_view())
	_spawn_body_avatar.call_deferred()
	pause_menu.lan_host_requested.connect(lan.host_game)
	# Mode vol autorisé (règle de session) : celle de l'hôte, transmise aux clients.
	lan.allow_fly = pause_menu.is_lan_fly_allowed()
	pause_menu.lan_allow_fly_changed.connect(lan.set_allow_fly)
	lan.session_rules_changed.connect(_enforce_fly_rule)
	lan.session_state_changed.connect(func(_active: bool): _enforce_fly_rule())
	pause_menu.lan_host_invite_requested.connect(lan.host_invite)
	pause_menu.lan_join_invite_requested.connect(lan.join_invite)
	pause_menu.lan_join_requested.connect(lan.join_game)
	pause_menu.lan_disconnect_requested.connect(lan.disconnect_session)
	pause_menu.lan_discover_requested.connect(lan.discover_games)
	pause_menu.tutorial_requested.connect(func(): tutorial.show_tutorial())
	pause_menu.lan_video_settings_changed.connect(lan.set_video_settings)
	lan.status_changed.connect(pause_menu.set_lan_status)
	lan.status_changed.connect(func(_text: String):
		pause_menu.set_lan_connected(lan.is_session_active())
	)
	lan.session_state_changed.connect(pause_menu.set_lan_connected)
	lan.players_changed.connect(pause_menu.set_lan_players)
	# Chat textuel et emotes (scripts/ui/chat_box.gd, réseau : scripts/network/lan/chat.gd).
	chat_box = Control.new()
	chat_box.name = "ChatBox"
	chat_box.set_script(preload("res://scripts/ui/chat_box.gd"))
	ui.add_child(chat_box)
	chat_box.setup(lan, keyboard)
	chat_box.avatar_for = _avatar_for_peer
	chat_box.layers = layers
	chat_box.bubbles_enabled = Callable(pause_menu, "is_chat_bubbles_enabled")
	chat_box.typing_changed.connect(func(typing: bool): player.chat_typing = typing)
	lan.session_state_changed.connect(func(active: bool): radial_menu.social_available = active)
	# Aide contextuelle sur les raccourcis (option de la page General).
	context_hints = Control.new()
	context_hints.name = "ContextHints"
	context_hints.set_script(CONTEXT_HINTS)
	context_hints.context_provider = _hint_context
	context_hints.enabled_provider = Callable(pause_menu, "are_context_hints_enabled")
	context_hints.label_provider = _hint_label
	context_hints.layers = layers
	ui.add_child(context_hints)
	# Partage de fenêtre : seulement en session (bouton SHARE du menu fenêtres, raccourci share_window, radial).
	window_menu.set_share_available(lan.is_session_active())
	lan.session_state_changed.connect(window_menu.set_share_available)
	# Son des fenêtres : spatialisé (option) et partagé par fenêtre (scripts/main/window_audio.gd).
	window_audio = Node.new()
	window_audio.name = "WindowAudio"
	window_audio.set_script(preload("res://scripts/main/window_audio.gd"))
	add_child(window_audio)
	window_audio.setup(compositor, win3d, focus, pins, lan, pause_menu)
	window_audio.screens = secondary_screens
	compositor.window_unmapped.connect(window_audio.on_window_unmapped)
	# Champ de texte actif dans une fenêtre (text_input_v3) : clavier virtuel selon l'option.
	text_input_osk = Node.new()
	text_input_osk.name = "TextInputOSK"
	text_input_osk.set_script(preload("res://scripts/main/text_input_osk.gd"))
	add_child(text_input_osk)
	text_input_osk.setup(compositor, keyboard, pause_menu, func() -> bool: return focus.is_active() or interact_mode_active,
			func() -> bool: return focus.is_active())
	# Prise de contrôle d'une fenêtre partagée (réseau : scripts/network/lan/remote_control.gd).
	lan.remote_control.win3d = win3d
	lan.popup_share.win3d = win3d
	win3d.owner_gate = lan.remote_control
	focus.remote_control = lan.remote_control
	control_request = CanvasLayer.new()
	control_request.name = "ControlRequest"
	control_request.set_script(preload("res://scripts/ui/control_request.gd"))
	add_child(control_request)
	control_request.setup(lan.remote_control, _peer_name, func(wid: int) -> String: return String(win3d.window_titles.get(wid, "window")))
	lan.remote_control.control_changed.connect(_on_control_changed)
	lan.remote_control.guest_control_changed.connect(_on_guest_control_changed)
	# Annotations sur les fenêtres partagées (réseau : scripts/network/lan/annotations.gd).
	lan.annotations.win3d = win3d
	annotations_view = Node.new()
	annotations_view.name = "AnnotationsView"
	annotations_view.set_script(preload("res://scripts/windows/annotations_view.gd"))
	add_child(annotations_view)
	annotations_view.setup(lan.annotations, lan, win3d, focus)
	# Chat vocal (scripts/main/voice_manager.gd, réseau : scripts/network/lan/voice.gd).
	voice_manager = Node.new()
	voice_manager.name = "VoiceManager"
	voice_manager.set_script(preload("res://scripts/main/voice_manager.gd"))
	add_child(voice_manager)
	voice_manager.setup(compositor, lan, pause_menu)
	voice_manager.avatar_for = _avatar_for_peer
	voice_manager.can_push_to_talk = func() -> bool:
		return not chat_box.is_typing() and not focus.is_active() and not pause_menu.visible
	pause_menu.voice_manager = voice_manager
	lan.players_changed.connect(func(roster: Array):
		var ids := {}
		for p in roster:
			ids[int(p.get("id", 0))] = true
		for peer in voice_manager._players.keys():
			if not ids.has(int(peer)):
				voice_manager.forget_peer(int(peer)))
	lan.discovery_results.connect(pause_menu.set_lan_discovery_results)
	lan.pin_changed.connect(pause_menu.set_lan_pin)
	lan.windows_provider = win3d.get_windows_state
	# Fenêtres en orbite : elles bougent avec le joueur, envoyées à la cadence d'un déplacement.
	lan.windows_moving_provider = func() -> bool: return win3d.is_window_interacting() or win3d.orbit.is_moving()
	lan.window_image_provider = win3d.get_window_image
	lan.window_version_provider = win3d.get_window_texture_version
	lan.compositor = win3d.compositor
	lan.pins = pins
	lan.focus = focus
	# Le focus local réclame la copie CPU des captures le temps de sa salve
	# d'analyse de transparence (agrégé avec les besoins du partage LAN).
	focus.cpu_capture_notify = Callable(lan, "set_cpu_capture_consumer")
	win3d.cpu_capture_notify = Callable(lan, "set_cpu_capture_consumer")
	lan.local_player = player
	win3d.windows_state_changed.connect(_on_windows_state_changed)

	# Drone de commandes IPC : cyberrealm-exec peut envoyer des commandes
	# au jeu en runtime (launch, windows, close, focus, etc.)
	cmd = COMMAND_NODE.new()
	cmd.name = "CommandNode"
	add_child(cmd)
	cmd.setup(compositor, win3d, focus, layers, pins, lan, player)

	# Interactions monde : clic gauche sur un objet du niveau portant un
	# script exposant interact() (convention documentée dans user/README.md).
	# Le relais RPC passe par ce node (même NodePath sur tous les pairs).
	interactor = Node3D.new()
	interactor.name = "Interactor"
	interactor.set_script(preload("res://scripts/interaction/world_interactor.gd"))
	add_child(interactor)
	interactor.setup(player, lan)

	# Partage de fichiers : drag & drop Wayland lâché sur un avatar → offre
	# rsync (prompt mot de passe SSH chez le destinataire, cf. README).
	file_share = Node3D.new()
	file_share.name = "FileShare"
	file_share.set_script(preload("res://scripts/network/file_share_manager.gd"))
	add_child(file_share)
	file_share.setup(player, lan, compositor)
	pause_menu.set_lan_ref(lan)
	compositor.file_drop_received.connect(file_share.on_files_dropped)

	# TextureRect pour l'icône de drag-and-drop
	drag_icon_rect = TextureRect.new()
	drag_icon_rect.stretch_mode = TextureRect.STRETCH_KEEP
	drag_icon_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	drag_icon_rect.visible = false
	drag_icon_rect.z_index = 100
	ui.add_child(drag_icon_rect)

	# Tutoriel au premier lancement (mémorisé via settings). Le await laisse
	# le viewport se rendre une première fois avant la capture des menus.
	if not pause_menu.get_tutorial_seen():
		_tutorial_first_run = true
		await get_tree().process_frame
		tutorial.show_tutorial()

# ── Dispatch des signaux compositeur vers les sous-systèmes ─────────

func _on_window_mapped(id: int, title: String, app_id: String) -> void:
	win3d.on_window_mapped(id, title, app_id)
	window_menu.on_window_opened(id)
	# Une nouvelle fenêtre ouverte pendant le mode focus s'ouvre aussi en
	# focus, par-dessus la/les fenêtre(s) précédente(s).
	# Ouverte avec le pointeur sur un écran secondaire : elle y apparaît.
	if focus.is_active():
		if not focus.is_remote() and secondary_pointer != null and secondary_pointer.open_here(id):
			return
		focus.enter_focus(id, true)

func _on_window_texture_updated(id: int, texture: Texture2D, width: int, height: int) -> void:
	win3d.on_texture_updated(id, texture, width, height)
	pins.on_window_texture_updated(id, texture)
	focus.on_window_texture_updated(id, texture, width, height)
	# Rafraîchir la preview du menu si ouvert
	if window_menu.visible:
		window_menu.refresh_preview()

func _on_popup_mapped(id: int, parent_window_id: int, parent_popup_id: int, x: int, y: int, width: int, height: int) -> void:
	win3d.on_popup_mapped(id, parent_window_id, parent_popup_id, x, y, width, height)
	focus.on_popup_mapped(id, parent_window_id, parent_popup_id, x, y, width, height)

func _on_popup_unmapped(id: int) -> void:
	# Popup d'une layer surface: overlay 2D, pas de quad 3D.
	if layers.on_popup_unmapped(id):
		return
	win3d.on_popup_unmapped(id)
	focus.on_popup_unmapped(id)

func _on_popup_texture_updated(id: int, texture: Texture2D, width: int, height: int) -> void:
	# Popup d'une layer surface: on met simplement à jour l'overlay 2D.
	if layers.on_popup_texture_updated(id, texture, width, height):
		return
	win3d.on_popup_texture_updated(id, texture, width, height)
	focus.on_popup_texture_updated(id, texture, width, height)

# Une fenêtre locale a changé (ouverte, fermée, déplacée, redimensionnée,
# cachée, plein écran…) : prévient le LAN pour qu'il resynchronise les quads
# noirs que voient les autres joueurs.
func _on_windows_state_changed() -> void:
	if lan:
		lan.request_windows_sync()

# ── Binds custom et helpers d'entrée ─────────────────────────────────

# Vrai quand un overlay keyboard-interactive (rofi, waybar...) détient le
# focus clavier : les touches sont routées vers lui, aucun bind du jeu ne
# doit se déclencher.
func _keyboard_busy() -> bool:
	return layers.keyboard_busy()

# Détecte si l'événement correspond à un custom bind et lance sa commande.
# Renvoie true si l'événement a été consommé.
func _try_custom_bind(event: InputEvent) -> bool:
	if _keyboard_busy() or interact_mode_active:
		return false
	var binds: Array = pause_menu.get_custom_binds()
	for bind in binds:
		if not bind is Dictionary:
			continue
		var command: String = bind.get("command", "")
		if command == "":
			continue
		var matched := false
		if bind.get("type", "") == "mouse":
			if event is InputEventMouseButton and event.pressed:
				matched = event.button_index == int(bind.get("code", -1)) \
					and _event_matches_mods(event, bind.get("mods", {}))
		else:
			if event is InputEventKey and event.pressed and not event.echo:
				var kev := event as InputEventKey
				var code := kev.physical_keycode
				if code == 0:
					code = kev.keycode
				matched = code == int(bind.get("code", 0)) \
					and _event_matches_mods(kev, bind.get("mods", {}))
		if matched:
			compositor.launch_app(command)
			return true
	return false

# Vrai si les modificateurs de l'événement correspondent exactement à ceux du bind.
func _event_matches_mods(event: InputEvent, mods: Dictionary) -> bool:
	var ev := event as InputEventWithModifiers
	if ev == null:
		return mods.is_empty()
	return ev.ctrl_pressed == mods.get("ctrl", false) \
		and ev.shift_pressed == mods.get("shift", false) \
		and ev.alt_pressed == mods.get("alt", false) \
		and ev.meta_pressed == mods.get("super", false)

# En MOUSE_MODE_CAPTURED (souris FPS), get_mouse_position() reste figée à
# l'endroit où le curseur était au moment de la capture — pas au centre de
# l'écran. Le viseur est au centre du viewport : c'est donc ce centre qui
# doit guider le rayon, sinon les clics sont décalés d'autant.
func _aim_pos() -> Vector2:
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		return get_viewport().get_visible_rect().size / 2.0
	if focus.is_active():
		return focus.mouse_pos
	return layers._cursor_pos

# Cast un rayon depuis la souris et renvoie la fenêtre touchée : {"local": wid}
# pour une fenêtre du compositeur local, {"remote_peer": pid, "remote_wid":
# wid} pour une fenêtre d'un autre joueur (vue seule), {} sinon.
func _raycast_window_target(mouse_pos: Vector2) -> Dictionary:
	var aim: Array = player.aim_ray(mouse_pos)
	var ray_origin: Vector3 = aim[0]
	var ray_dir: Vector3 = aim[1]
	var to = ray_origin + ray_dir * 1000.0
	var space := get_world_3d().direct_space_state
	var params := PhysicsRayQueryParameters3D.create(ray_origin, to)
	params.exclude = [player.get_rid()]     # jamais son propre corps (caméra à hauteur de tête)
	var hit := space.intersect_ray(params)
	if hit.is_empty():
		return {}
	var body: Node3D = hit.collider
	if body.has_meta("window_id"):
		return {"local": body.get_meta("window_id")}
	if body.has_meta("remote_window"):
		var info: Dictionary = body.get_meta("remote_window")
		return {"remote_peer": int(info.get("peer_id", -1)), "remote_wid": int(info.get("wid", -1))}
	return {}

# Pin/unpin d'une fenêtre en PiP (touche P ou menu fenêtres).
func _toggle_pin(wid: int) -> void:
	if pins.is_pinned(wid):
		pins.unpin(wid)
		_action_message("Window unpinned")
	else:
		if not win3d.quads.has(wid):
			return
		pins.pin(wid, win3d.get_window_texture(wid))
		_action_message("Window pinned")

# Pin/unpin d'une fenêtre DISTANTE en PiP (vue seule, aucun input).
func _toggle_remote_pin(peer_id: int, wid: int) -> void:
	if pins.is_pinned_remote(peer_id, wid):
		pins.unpin_remote(peer_id, wid)
		_action_message("Window unpinned")
	else:
		var tex: Texture2D = lan.get_remote_window_texture(peer_id, wid)
		if tex != null:
			pins.pin_remote(peer_id, wid, tex)
			_action_message("Window pinned")

# Loupe sur le PiP (SUPER+SHIFT+P) : fige le joueur. La souris reste capturée,
# mais elle recadre la fenêtre épinglée au lieu de tourner la caméra.
func _on_pin_zoom_changed(active: bool) -> void:
	player.pin_zoom_active = active

# Noms des joueurs (Label3D des avatars) : masqués avec le HUD si l'option
# « toggle_ui hides player names » est active. Le meta Engine sert aux avatars
# créés pendant que l'UI est masquée (cf. avatar.gd).
func _refresh_name_labels() -> void:
	var hidden: bool = not ui.visible and bool(pause_menu.does_toggle_ui_hide_names())
	Engine.set_meta("hide_avatar_names", hidden)
	for n in get_tree().get_nodes_in_group("avatar_name_label"):
		(n as Label3D).visible = not hidden

# ── Boucle principale ────────────────────────────────────────────────

# toggle_ui masque/affiche le CanvasLayer $Level/Player/UI. Or ce layer
# héberge aussi les overlays du mode focus (focus_mode.gd) : le cacher
# pendant un focus ferait disparaître la fenêtre focalisée. Le raccourci est
# donc ignoré tant que le focus est actif (comme window_menu/layer_interact/
# freecam) ou que le clavier virtuel est occupé.
static func _ui_toggle_allowed(focus_active: bool, keyboard_busy: bool) -> bool:
	return not focus_active and not keyboard_busy

func _process(delta: float) -> void:
	# TPS : le personnage se tourne vers la caméra tant que la caméra « tête » sert de repère aux fenêtres.
	player.tps_face_view = interact_mode_active or win3d.is_moving or win3d.is_resizing
	fx.process(delta)
	toplevel_bridge.process()

	# Diagnostic rendu périodique (comparaison entre machines).
	if _rdi_enabled:
		_rdi_accum += delta
		_rdi_frames += 1
		if _rdi_accum >= RENDER_DEBUG_PERIOD_SEC:
			var vp_rid := get_viewport().get_viewport_rid()
			print("[render] fps=%d gpu_vp=%.2fms cpu_vp=%.2fms setup_cpu=%.2fms grab=%s focus=%s pip=%s pinprio=%d draw_calls=%d prims=%d vram=%.0fMB scale3d=%.2f" % [
				int(_rdi_frames / _rdi_accum),
				RenderingServer.viewport_get_measured_render_time_gpu(vp_rid),
				RenderingServer.viewport_get_measured_render_time_cpu(vp_rid),
				RenderingServer.get_frame_setup_time_cpu(),
				bool(win3d.get("is_moving")),
				bool(focus.get("focus_mode")),
				# pip/pinprio : le contrat de priorité de capture se lit ici.
				# pip=true pinprio=-1 => le PiP est affiché mais NON prioritaire
				# (le bug). pip=false pinprio=-1 => correct, rien à afficher.
				("oui" if pins.is_pip_visible() else "non"),
				pins.capture_priority_id(),
				RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
				RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME),
				RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576.0,
				get_viewport().scaling_3d_scale,
			])
			_rdi_accum = 0.0
			_rdi_frames = 0

	# La présentation du viewport vers l'output headless (capture OBS) et la
	# synchro du curseur sont gérées par PresentManager :
	# elles doivent continuer de tourner pendant que le menu pause gèle
	# l'arbre, sinon la capture se figerait sur la dernière frame.

	# Suivi de l'icône de drag-and-drop. STRETCH_KEEP dessine la texture à sa
	# taille NATIVE (pas celle du rect) : centrer sur la texture réelle, sinon
	# l'icône est décalée de la moitié de l'écart. Sous souris capturée,
	# get_mouse_position() est figée : le curseur compositeur est alors piloté
	# par le viseur central (_aim_pos) — l'icône suit donc le réticule.
	# Pointeur sur un écran secondaire : l'icône y est dessinée (secondary_screens.gd).
	if drag_icon_rect and drag_icon_rect.texture != null:
		drag_icon_rect.visible = secondary_pointer == null or not secondary_pointer.active
		var sz := drag_icon_size
		if drag_icon_rect.texture != null:
			sz = Vector2(drag_icon_rect.texture.get_width(),
				drag_icon_rect.texture.get_height())
		drag_icon_rect.position = _aim_pos() - sz / 2.0
		# Adapter le z-index si le mode focus change pendant un drag actif
		var target_z := 2100 if focus.is_active() else 100
		if drag_icon_rect.z_index != target_z:
			drag_icon_rect.z_index = target_z

	# Session verrouillée : tout le pointeur part vers la surface de
	# verrouillage (le curseur y est visible), rien ne va au jeu.
	# player.session_locked est posé par layer_surfaces aux événements
	# session_lock_locked/unlocked (gate de mouvement du joueur).
	if layers.is_locked():
		# Forcer la souris visible pendant le lock : si un event ou un autre
		# mode a remis la souris en CAPTURED entre-temps, le lockscreen ne
		# recevrait aucun input pointeur.
		if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		layers.handle_locked_input()
		layers.handle_layer_pointer(delta)
		return

	# Sélecteur de cible de capture OBS : quand portal-wlr écrit
	# cyberrealm-capture-pending (une source PipeWire ajoutée dans OBS), on
	# ouvre le sélecteur pour choisir l'écran ou une fenêtre.
	_poll_capture_pending()

	if capture_selector.visible or screen_picker.visible:
		return

	# Souris sur un écran secondaire : le monde et la fenêtre en focus ne reçoivent rien.
	if secondary_pointer != null and secondary_pointer.active:
		return

	# Tutoriel ouvert : le monde est gelé pendant les pages d'onboarding.
	if tutorial.is_visible_open():
		return

	# Menu pause ouvert : aucun input ne doit aller au monde — ni clics
	# forwardés aux fenêtres, ni binds, ni raycast. Seul le menu pause est
	# interactif (sa souris/clavier sont gérés par le Control lui-même).
	if pause_menu.visible:
		return

	# Chat : pendant la saisie, aucun bind ni interaction (les touches vont à la ligne de saisie).
	if chat_box.is_typing():
		return
	# Contrôle d'une fenêtre partagée (lot J) : demander / rendre (fenêtre distante), reprendre (fenêtre locale).
	# Aussi en mode focus distant ; jamais pendant qu'une fenêtre locale capture les raccourcis.
	if lan.is_session_active() and not layers.keyboard_busy() and not window_menu.visible \
			and not (focus.is_active() and not focus.is_remote()) \
			and Input.is_action_just_pressed("request_control", true):
		_toggle_control()
	# Mode annotation (lot K) : aussi en mode focus (y compris vue seule), et en solo sur ses fenêtres.
	if lan != null and not layers.keyboard_busy() and not window_menu.visible \
			and Input.is_action_just_pressed("annotate", true):
		_toggle_annotate()
	if lan.is_session_active() and not focus.is_active() and not interact_mode_active \
			and not layers.keyboard_busy() and not window_menu.visible:
		if Input.is_action_just_pressed("chat", true) and not chat_box.just_closed():
			chat_box.open()
			return

	# Prompt de partage de fichiers (drag & drop sur un avatar) : modal,
	# le monde est gelé comme pour le menu pause.
	if file_share != null and file_share.is_modal_open():
		return

	# Map de l'hôte en cours de réception (join LAN pas encore finalisé) :
	# geler le joueur local — il n'est pas encore entré dans la session.
	# (`lan` est créé après un await dans _ready() : null pendant les
	# premières frames.)
	if lan != null:
		player.input_locked = lan.is_waiting_for_host_map()
	if player.input_locked:
		return


	# Menu radial (B sur manette) : toggle ouverture/fermeture.
	# Bloqué en vue libre : le menu radial porte des actions de ciblage fenêtre
	# (focus, pin, kill, share…) qui reposent sur la caméra du joueur.
	if Input.is_action_just_pressed("radial_menu", true) and not player.freecam_active:
		if radial_menu.visible:
			radial_menu.hide_menu()
		elif not _menu_just_closed \
				and not focus.in_game() \
				and not window_menu.visible and not pause_menu.visible:
			var ctx := _determine_radial_context()
			# L'entree « ZOOM PIN » n'existe que si un pin est vivant : le radial
			# ne connait pas pinned_windows, on lui passe donc l'etat, pas la
			# reference. Pose avant show_menu, qui construit la liste d'entrees.
			radial_menu.pin_active = pins.has_pin()
			# Idem pour « GRAB GROUP » : l'entree n'existe que si la fenetre
			# visee a une voisine collee, un groupe d'une fenetre n'etant
			# qu'un grab ordinaire. Pose avant show_menu, qui construit la
			# liste d'entrees.
			var aimed := _raycast_window_target(_aim_pos())
			radial_menu.group_grab_available = aimed.has("local") \
				and win3d.can_group_grab(aimed["local"])
			radial_menu.group_grab_active = aimed.has("local") \
				and win3d.is_group_grabbed(aimed["local"])
			radial_menu.control_label = _control_label(_control_target())
			var at := _annotation_target()
			radial_menu.annotate_label = "STOP ANNOTATING" if annotations_view.active else \
				("ANNOTATE" if not at.is_empty() else "")
			radial_menu.clear_annotations = not at.is_empty() and int(at[0]) == lan.annotations.my_id() \
				and not lan.annotations.strokes(at[0], at[1]).is_empty()
			radial_menu.show_menu(ctx)
	# Roue d'emotes (action emote_wheel) : le menu radial ouvert directement sur les emotes, même bascule que
	# radial_menu. Aussi en solo (emotes jouées localement, cf. chat.gd send_emote). Pas en mode focus : le
	# radial du focus n'a pas d'emotes, Super+W part à la fenêtre.
	elif Input.is_action_just_pressed("emote_wheel", true) and not player.freecam_active \
			and not focus.is_active():
		if radial_menu.visible:
			radial_menu.hide_menu()
		elif not _menu_just_closed and not focus.in_game() and not window_menu.visible and not pause_menu.visible \
				and not chat_box.is_typing() and not layers.keyboard_busy() and not interact_mode_active:
			radial_menu.show_menu("emotes", -1, _emote_wheel_items())

	_menu_just_closed = false
	# Menu radial ouvert : geler le monde
	if radial_menu.visible:
		return

	# Pas d'interaction avec les fenêtres en vue libre : le menu fenêtres est
	# lui aussi désactivé (il ne reste que la capture d'écran).
	if Input.is_action_just_pressed("window_menu", true) and not focus.is_active() and not layers.keyboard_busy() and not player.freecam_active:
		if window_menu.visible:
			layers.deactivate_layer_interact()
			window_menu.hide_menu()
		else:
			_open_window_menu()

	# Tab : bascule le mode "interaction layer" — libère la souris pour
	# survoler/cliquer waybar, quickshell ou les overlays non interactifs
	# (sinon elle est capturée et fait tourner la caméra FPS). Bloqué en vue
	# libre (la souris reste capturée pour le regard de la caméra).
	if Input.is_action_just_pressed("layer_interact", true) and not interact_mode_active and not focus.is_active() and not layers.keyboard_busy() and not player.freecam_active:
		layers.toggle_layer_interact()
		_action_message("Pointer on the desktop overlays" if layers.layer_interact_active else "Pointer back to the game")

	if window_menu.visible or capture_selector.visible:
		return

	# Vue libre (Super+Shift+F) : caméra détachée du joueur pour cadrer vos
	# captures. Interdite pendant le focus d'une fenêtre ou le mode
	# interaction (l'aim de ciblage repose sur la caméra du joueur).
	if Input.is_action_just_pressed("freecam", true) \
			and not focus.is_active() and not interact_mode_active \
			and not layers.keyboard_busy():
		_toggle_freecam()
		_action_message("Free camera on" if player.freecam_active else "Free camera off")
		return

	# Mode vol (Super+Ctrl+F) : comme la vue libre, mais le corps vole avec la
	# vue de l'avatar (collisions comprises). Pas pendant la vue libre.
	if Input.is_action_just_pressed("fly", true) and not focus.is_active() and not interact_mode_active \
			and not layers.keyboard_busy() and not player.freecam_active:
		if not player.fly_active and lan != null and not lan.fly_allowed():
			chat_box.add_system("Fly mode is not allowed on this server")
			return
		player.set_fly_active(not player.fly_active)
		_action_message("Fly mode on" if player.fly_active else "Fly mode off")
		return

	# Vue 3e personne (F5) : caméra reculée derrière le joueur, qui devient visible (avatar personnel).
	if Input.is_action_just_pressed("toggle_tps", true) \
			and not focus.is_active() and not layers.keyboard_busy() and not player.freecam_active:
		_set_tps(not player.tps_active)
		_action_message("Third-person view" if player.tps_active else "First-person view")

	# Masque/affiche le HUD (réticule, FPS) pour des captures propres.
	# Bloqué en mode focus (le layer UI porte les overlays focus).
	if Input.is_action_just_pressed("toggle_ui", true) \
			and _ui_toggle_allowed(focus.is_active(), layers.keyboard_busy()):
		ui.visible = not ui.visible
		_refresh_name_labels()
		_action_message("HUD shown" if ui.visible else "HUD hidden")
		return

	# Mode focus: le raccourci focus (ex. Super+F) pour sortir, kill_window
	# pour fermer la fenêtre, sinon router les inputs souris/clavier.
	# is_action_just_pressed(exact=true) : seul le bind exact (modifieurs
	# compris) déclenche la sortie — F seul, Ctrl+F... vont à la fenêtre.
	if focus.is_active():
		# Une fenêtre (VM, bureau à distance) capture les raccourcis : aucun bind
		# du jeu ne se déclenche, l'échappatoire passe par focus.handle_input_event.
		var inhibited: bool = toplevel_bridge.shortcuts_inhibited()
		if not inhibited and Input.is_action_just_pressed("focus_window", true):
			focus.leave_focus()
			pins.set_zooming(false)
			return
		# Kill : seulement pour une fenêtre LOCALE en focus. Le focus d'une
		# fenêtre distante est vue seule : pas de fermeture possible.
		if not inhibited and not focus.is_remote() and Input.is_action_just_pressed("kill_window", true):
			WindowLayouts.request_close(compositor, focus.get_focus_window_id())
			_action_message("Closing the window")
			return
		# Partage de la fenêtre focalisée (locale seulement : une fenêtre distante n'est pas la nôtre).
		if not inhibited and not focus.is_remote() and lan.is_session_active() \
				and Input.is_action_just_pressed("share_window", true):
			var fid: int = focus.get_focus_window_id()
			if fid != -1:
				var on: bool = not win3d.is_window_shared(fid)
				win3d.set_window_shared(fid, on)
				# Le quad 3D (et son indicateur de partage) est masqué par le focus : confirmation dans le chat.
				_action_message("Window shared" if on else "Window no longer shared")
			return
		# Fenêtre privée (noire dans le partage d'écran) : la fenêtre focalisée, locale seulement.
		if not inhibited and not focus.is_remote() and Input.is_action_just_pressed("private_window", true):
			var pid: int = focus.get_focus_window_id()
			if pid != -1:
				var priv: bool = capture_privacy.toggle(pid)
				_action_message("Window hidden from screen sharing" if priv else "Window visible in screen sharing")
			return
		# Fenêtre focalisée sur un écran secondaire (session KMS), locale seulement.
		if not inhibited and not focus.is_remote() and Input.is_action_just_pressed("send_to_screen", true):
			var sid: int = focus.get_focus_window_id()
			if sid != -1:
				_open_screen_picker(sid)
			return
		if not inhibited and Input.is_action_just_pressed("pin_zoom", true) and not interact_mode_active:
			_toggle_pin_zoom()
			return
		# Loupe : plus aucun input monde, la molette et le mouvement souris
		# appartiennent au recadrage du PiP (pinned_windows._input). Sans ce
		# retour, handle_focus_input enverrait la molette au client Wayland en
		# plus du zoom.
		if pins.zooming:
			return
		# Un overlay interactif (celui de Ludodex ouvert) détient le clavier : la souris est à lui
		# aussi. La fenêtre focalisée ne reçoit plus rien tant qu'il est ouvert, sinon ses widgets
		# ne seraient ni cliquables ni déplaçables.
		if layers.keyboard_busy() and layers.handle_layer_pointer(delta):
			return
		# Mode annotation : la souris dessine au lieu de cliquer dans la fenêtre.
		if annotations_view.handle_focus(focus.mouse_pos):
			focus.handle_annotation_pointer(delta)
			return
		focus.handle_focus_input(delta)
		return

	# Layer surfaces (waybar/rofi): quand la souris est visible et survole
	# une layer surface ou son popup, on forward l'input vers elle et on
	# laisse le raycast 3D de côté (les overlays 2D passent devant la scène).
	if not pause_menu.visible and layers.handle_layer_pointer(delta):
		return

	# Clavier occupé par un overlay keyboard-interactive (rofi, waybar...):
	# les touches partent vers l'overlay, les binds du jeu (focus, pin,
	# interact_mode, grab...) ne doivent pas se déclencher.
	if layers.keyboard_busy():
		return

	# Impr. écran : capture native du viewport (ce que le joueur voit) dans le
	# dossier de captures du menu pause. Identique en vue libre : on capture
	# alors ce que la caméra détachée voit.
	if Input.is_action_just_pressed("screenshot", true) and not interact_mode_active:
		_take_screenshot()
		return

	# Vue libre : AUCUNE interaction avec les fenêtres. Les binds ci-dessous
	# (focus, pin, kill, hide, share, interact...) font un raycast depuis la
	# caméra du joueur, figée pendant la caméra détachée — inopérants et
	# trompeurs ici. La capture d'écran ci-dessus reste le seul accès.
	if player.freecam_active:
		return

	# F en visant une fenêtre → entrer en mode focus. Le rayon part de la
	# position réelle du viseur (_aim_pos), pas de get_mouse_position() :
	# en mode capturé celle-ci reste figée à l'endroit de la capture.
	# Une fenêtre DISTANTE entre aussi en focus mais en VUE SEULE (aucun
	# input forwardé, pas de kill).
	if Input.is_action_just_pressed("focus_window", true) and not interact_mode_active:
		# Pas de recentrage : le focus reprend le curseur là où il est
		# (sinon il saute au centre au premier mouvement).
		layers.deactivate_layer_interact(false)
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			focus.enter_focus(target["local"])
			return
		if target.has("remote_peer"):
			# Fenêtre d'un autre joueur : seulement si elle est partagée (sinon il n'y a rien à voir, quad noir).
			if lan.is_remote_window_shared(target["remote_peer"], target["remote_wid"]):
				focus.enter_remote_focus(target["remote_peer"], target["remote_wid"],
					lan.get_remote_window_texture(target["remote_peer"], target["remote_wid"]))
			else:
				chat_box.add_system("This window isn't shared")
			return

	# P en visant une fenêtre → pin/unpin PiP
	if Input.is_action_just_pressed("pin_window", true) and not interact_mode_active:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			_toggle_pin(target["local"])
			return
		if target.has("remote_peer"):
			_toggle_remote_pin(target["remote_peer"], target["remote_wid"])
			return

	if Input.is_action_just_pressed("pin_zoom", true) and not interact_mode_active:
		_toggle_pin_zoom()
	# Loupe : le monde est gelé. Ce retour coupe tout ce qui suit — notamment
	# win3d.process_raycast, dont le scroll de grab ferait changer la
	# profondeur de la fenêtre en même temps que le zoom du PiP.
	if pins.zooming:
		return

	# Vue TPS : la molette règle la distance de la caméra, tant qu'elle ne sert pas à une fenêtre
	# (grab, resize, fenêtre visée) ni au mode interaction.
	if player.tps_active and not interact_mode_active and not win3d.is_moving and not win3d.is_resizing \
			and (Input.is_action_just_pressed("scroll_up", false) or Input.is_action_just_pressed("scroll_down", false)) \
			and _raycast_window_target(_aim_pos()).is_empty():
		player.zoom_tps(-1.0 if Input.is_action_just_pressed("scroll_up", false) else 1.0)

	# K en visant une fenêtre LOCALE → demander sa fermeture (close). Les
	# fenêtres distantes ne sont pas fermables (aucune interaction).
	if Input.is_action_just_pressed("kill_window", true) and not interact_mode_active:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			WindowLayouts.request_close(compositor, target["local"])
			_action_message("Closing the window")
			return

	# H en visant une fenêtre LOCALE → masquer/afficher (HIDE/SHOW)
	if Input.is_action_just_pressed("hide_window", true) and not interact_mode_active:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			win3d.toggle_hide(target["local"])
			_action_message("Window shown" if win3d.quads[target["local"]].visible else "Window hidden")
			return

	# Super+Ctrl+H en visant une fenêtre LOCALE → privée (noire dans le partage d'écran OBS/Discord).
	# Correspondance exacte (modifieurs compris) : Super+H (hide_window) ne la déclenche pas, et inversement.
	if Input.is_action_just_pressed("private_window", true) and not interact_mode_active:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			var priv: bool = capture_privacy.toggle(target["local"])
			_action_message("Window hidden from screen sharing" if priv else "Window visible in screen sharing")
			return

	# Super+O en visant une fenêtre LOCALE → orbite : elle suit la position du joueur, pas sa rotation.
	if Input.is_action_just_pressed("orbit_window", true) and not interact_mode_active:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			_toggle_orbit(target["local"])
			return
	# Super+Maj+O : tout le groupe de fenêtres collées de la fenêtre visée.
	if Input.is_action_just_pressed("orbit_group", true) and not interact_mode_active:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			_toggle_orbit(target["local"], true)
			return

	# Super+M en visant une fenêtre LOCALE → l'afficher sur un écran secondaire (session KMS).
	if Input.is_action_just_pressed("send_to_screen", true) and not interact_mode_active:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			_open_screen_picker(target["local"])
			return

	# S en visant une fenêtre LOCALE → basculer le partage screenshare
	# (visibilité chez les autres joueurs, aucune interaction distante).
	if lan.is_session_active() and Input.is_action_just_pressed("share_window", true) and not interact_mode_active:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			var shared: bool = not win3d.is_window_shared(target["local"])
			win3d.set_window_shared(target["local"], shared)
			_action_message("Window shared" if shared else "Window no longer shared")
			return

	# On inverse l'état du mode interaction à chaque fois que la touche est pressée
	# (le clic molette sert au client en mode focus, pas au toggle du mode interaction).
	if Input.is_action_just_pressed("interact_mode", true) and not focus.is_active():
		var new_interact := not interact_mode_active
		if new_interact:
			# Activation depuis la manette → afficher le clavier.
			if _interact_pad_pressed and not keyboard.visible:
				keyboard.show_menu(null, false)
		else:
			# Désactivation (quelle que soit la source) → refermer le clavier.
			# Le signal keyboard_closed (_on_keyboard_closed) coupe alors
			# interact_mode : on repose la valeur calculée ici APRÈS, pour ne
			# pas que le "not" réactive le mode.
			if keyboard.visible:
				keyboard.hide_menu()
			compositor.release_all_keys()
		interact_mode_active = new_interact
		player.interact_mode_active = new_interact
		_action_message("Interaction mode on" if new_interact else "Interaction mode off")

	var mouse_pos := _aim_pos()
	var aim: Array = player.aim_ray(mouse_pos)
	var ray_origin: Vector3 = aim[0]
	var ray_dir: Vector3 = aim[1]
	# Mode annotation : le réticule dessine sur la fenêtre visée au lieu d'interagir avec elle.
	var annotating: bool = annotations_view.handle_3d(get_world_3d().direct_space_state, ray_origin, ray_dir, [player.get_rid()])
	if not annotating:
		win3d.process_raycast(ray_origin, ray_dir, delta, interact_mode_active)
	# Interaction monde (clic gauche sur un objet scripté du niveau) : même
	# rayon, évalué APRÈS le système de fenêtres — un clic qui touche une
	# surface Wayland lui appartient et n'interagit jamais avec le monde.
	if interactor != null and not annotating:
		interactor.update_aim(ray_origin, ray_dir)
	# Cible de drop pendant un drag Wayland (même rayon caméra).
	if file_share != null:
		file_share.update_drag(ray_origin, ray_dir)
	# Résidu d'une activation manette non consommée par le toggle
	# interact_mode (ex. focus actif) : ne pas le reporter à une activation
	# suivante au clavier/souris.
	_interact_pad_pressed = false
	

func _input(event: InputEvent) -> void:
	# Saisie du chat : les touches vont à la ligne de saisie, rien au monde ni aux fenêtres.
	if chat_box != null and chat_box.is_typing():
		return
	# Tout input (même celui du joueur qui ne vise aucune surface : WASD,
	# caméra) réarme le timer d'inactivité du compositeur — sans ça, les
	# clients abonnés à ext-idle-notify-v1 verraient la session passer idle
	# pendant que le joueur se balade dans la pièce.
	# Les events de souris "warped" (Input.warp_mouse / changement de mode de
	# capture) sont synthétiques : générés par notre propre gestion de souris
	# (ex. l'overlay fade-to-lock). Ils ne représentent pas une activité
	# utilisateur réelle et annuleraient le lock d'inactivité.
	if not OS.has_feature("editor") and not (event is InputEventMouseMotion and event.get("warped") == true):
		compositor.notify_activity()
	if event is InputEventKey and OS.get_environment("CYBERREALM_INPUT_DEBUG") == "1":
		print("key _input: code=", event.physical_keycode, " unicode=", event.unicode,
			" shift=", event.shift_pressed, " pressed=", event.pressed)

	if pause_menu.visible:
		return

	# Session verrouillée : tout le clavier part vers le lockscreen (le
	# champ password de quickshell), aucun bind du jeu ne doit répondre.
	if layers.is_locked():
		if event is InputEventKey:
			layers.forward_keyboard_event(event)
			return
		elif event is InputEventJoypadButton:
			layers.forward_gamepad_event(event)
			return

	# Une layer surface keyboard-interactive (rofi, waybar menu) détient le
	# focus clavier : forward vers elle, quel que soit le mode de la souris.
	if layers.keyboard_busy() and not capture_selector.visible and not screen_picker.visible:
		if event is InputEventKey:
			layers.forward_keyboard_event(event)
			return
		elif event is InputEventJoypadButton:
			layers.forward_gamepad_event(event)
			return
	# Raccourcis globaux (portail xdg GlobalShortcuts, ex. l'overlay de Ludodex) :
	# prioritaires sur le mode focus et les binds — la touche est consommée. Ici, donc
	# APRÈS le lockscreen et les layers keyboard-interactive : un overlay qui a pris le
	# clavier reçoit ses propres touches (il referme lui-même avec la sienne).
	if event is InputEventKey and not capture_selector.visible and not screen_picker.visible \
			and not toplevel_bridge.shortcuts_inhibited() and global_shortcuts.try_event(event):
		get_viewport().set_input_as_handled()
		return
	# Overlay interactif ouvert PAR-DESSUS une fenêtre en mode focus : la molette et les mouvements
	# de souris ne sont pas forwardés à cette fenêtre (le pointeur est à l'overlay, voir _process).
	if event is InputEventMouse and layers.keyboard_busy() and focus.is_active():
		return
	# interact_mode déclenché à la manette (bouton ou axe) : signaler au
	# _process pour afficher le clavier virtuel en même temps que l'activation.
	if (event is InputEventJoypadButton and event.pressed \
			and event.is_action_pressed("interact_mode")) \
			or (event is InputEventJoypadMotion \
			and event.is_action_pressed("interact_mode")):
		_interact_pad_pressed = true
	# Gestes touchpad (pinch → zoom). Godot forwarde InputEventMagnifyGesture
	# (factor incrémental) ; le compositeur maintient l'état du geste et route
	# via le focus pointeur du seat (fenêtre survolée en 3D, fenêtre active en
	# mode focus). Sans focus, wlroots ignore le geste. Interdit en vue libre :
	# aucun zoom de fenêtre depuis la caméra détachée.
	if event is InputEventMagnifyGesture and not window_menu.visible and not capture_selector.visible and not screen_picker.visible and not player.freecam_active:
		var mg := event as InputEventMagnifyGesture
		var now := Time.get_ticks_msec()
		# Ignorer le second événement de la paire (doublon du driver Wayland).
		if mg.factor == _last_pinch_factor and _last_pinch_time_msec != -1 \
				and now - _last_pinch_time_msec < PINCH_DEDUP_WINDOW_MS:
			get_viewport().set_input_as_handled()
			return
		_last_pinch_factor = mg.factor
		_last_pinch_time_msec = now
		print("[gesture] magnify received factor=", mg.factor, " hovered=", win3d.is_in_window, " focus=", focus.is_active())
		compositor.forward_pointer_pinch(mg.factor, 0.0, 0.0)
		get_viewport().set_input_as_handled()
		return
	# Scroll au trackpad : Godot en fait un InputEventPanGesture (la molette
	# reste un InputEventMouseButton, relayé ailleurs). Même routage que le
	# pinch, par le focus pointeur du seat. Souris capturée hors mode focus
	# (vue FPS) : le focus du seat peut être resté sur la dernière fenêtre
	# survolée, on ne scrolle rien.
	if event is InputEventPanGesture and not window_menu.visible and not capture_selector.visible \
			and not screen_picker.visible and not player.freecam_active \
			and not focus.is_remote() \
			and (focus.is_active() or Input.mouse_mode != Input.MOUSE_MODE_CAPTURED):
		var d := (event as InputEventPanGesture).delta * (KMS_PAN_TO_AXIS if DisplayServer.get_name() == "kms" else 1.0)
		compositor.forward_pointer_axis_finger(d.x, d.y)
		get_viewport().set_input_as_handled()
		return

	# En mode focus, forward le clavier et tracker la souris capturée.
	# Le focus DISTANT (vue seule) consomme aussi tout l'input (via
	# handle_input_event) pour que rien ne fuie vers les binds du jeu.
	if focus.is_active() and not capture_selector.visible and not screen_picker.visible \
			and (focus.is_remote() or focus.get_focus_window_id() != -1):
		# Mode annotation : les clics dessinent (traités dans _process), rien ne part à la fenêtre.
		if annotations_view.active and (event is InputEventMouseButton or event is InputEventMouseMotion):
			if event is InputEventMouseButton:
				get_viewport().set_input_as_handled()
			return
		# Custom binds avec Super : ils passent avant la fenêtre, qui reçoit sinon tout le clavier. Les
		# autres restent à l'application, comme toute la frappe quand elle capture les raccourcis (VM…).
		if event is InputEventKey and (event as InputEventKey).meta_pressed and not window_menu.visible \
				and not toplevel_bridge.shortcuts_inhibited() and _try_custom_bind(event):
			get_viewport().set_input_as_handled()
			return
		if focus.handle_input_event(event):
			return

	# Custom binds: une touche enregistrée lance une commande/app.
	if not interact_mode_active and not layers.keyboard_busy() and not window_menu.visible and not capture_selector.visible \
			and not screen_picker.visible:
		if _try_custom_bind(event):
			get_viewport().set_input_as_handled()
			return

	if win3d.focused_window_id == -1 or not interact_mode_active:
		return

	if event is InputEventKey:
		var key_event := event as InputEventKey
		# Ignorer les échos de répétition clavier Godot : chaque DOWN/UP doit
		# arriver apparié à xkbcommon, sinon un modificateur peut rester
		# "coincé" (état xkb désynchronisé tant qu'on ne recharge pas le keymap).
		if key_event.echo:
			return
		var code = key_event.physical_keycode
		if code == 0:
			code = key_event.keycode
		# Touches mortes AZERTY : Godot compose l'accent et avale la touche
		# morte + le relâchement de la lettre — reconstruire la séquence pour
		# le client (voir focus_mode._try_reconstruct_composed_key).
		if focus._try_reconstruct_composed_key(key_event):
			get_viewport().set_input_as_handled()
			return
		if OS.get_environment("CYBERREALM_INPUT_DEBUG") == "1":
			print("key interact: code=", code, " unicode=", key_event.unicode,
				" shift=", key_event.shift_pressed, " pressed=", key_event.pressed,
				" client_shift=", focus._client_shift)
		# Heal : rétablit l'état Shift du client si son relâchement a été avalé
		# par l'IM lors d'une touche morte.
		focus._prepare_key_forward(key_event, code)

		# Chevrons AZERTY : la touche ISO (physique KEY_QUOTELEFT/96) donne '<'
		# non-shifté et '>' shifté — même touche evdev 86, le Shift est forwardé
		# à part. Remap par code physique (pas par unicode, nul au relâchement)
		# pour que l'UP parte avec le MÊME evdev que le DOWN : sinon la touche
		# reste enfoncée côté client (auto-repeat en boucle) et les appuis
		# suivants sont bloqués par le garde-fou pressed_keys.
		if key_event.unicode == 60 or key_event.unicode == 62 or code == KEY_QUOTELEFT:
			code = KEY_LESS

		if key_event.pressed and lan != null:
			lan.remote_control.owner_key()      # touche du propriétaire : il reprend le siège (remote_control.gd)
		compositor.forward_keyboard_key(code, key_event.location, key_event.pressed)
		get_viewport().set_input_as_handled()

# ── Drag-and-drop ────────────────────────────────────────────────────

func _on_drag_icon_updated(texture: Texture2D, width: int, height: int) -> void:
	drag_icon_rect.texture = texture
	drag_icon_size = Vector2(width, height)
	drag_icon_rect.visible = true
	drag_icon_rect.pivot_offset = drag_icon_size / 2.0
	# Au-dessus des overlays focus (z>=2000) quand le mode focus est actif
	drag_icon_rect.z_index = 2100 if focus.is_active() else 100

func _on_drag_icon_removed() -> void:
	drag_icon_rect.visible = false
	drag_icon_rect.texture = null
	drag_icon_rect.z_index = 100

# ── Window menu helpers ──────────────────────────────────────────────

func _get_window_texture(wid: int) -> Texture2D:
	return win3d.get_window_texture(wid)

func _get_window_shared(wid: int) -> bool:
	return win3d.is_window_shared(wid)

# Ouvre le menu fenêtres et coupe les modes souris/clavier (MOUSE MODE =
# layer_interact, KEYBOARD MODE = interact) : le menu est un overlay 2D,
# aucune interaction ne doit fuir vers les apps pendant qu'il est affiché.
func _open_window_menu() -> void:
	layers.deactivate_layer_interact()
	if interact_mode_active:
		compositor.release_all_keys()
		interact_mode_active = false
		player.interact_mode_active = false
	window_menu.show_menu()

## `cyberrealm-exec grab|release` : saisit la fenêtre visée (comme SUPER+G), ou la repose.
## Deux commandes et non une bascule : « attrape » ne doit jamais lâcher ce qu'on tient.
func ipc_grab(on: bool) -> Dictionary:
	if focus.is_active():
		return {"ok": false, "error": "focus mode"}
	var held: int = win3d.get_grabbed_window_id()
	if not on:
		if held == -1:
			return {"ok": false, "error": "nothing held"}
		if win3d.is_group_grabbed(held):
			win3d.toggle_group_grab(held)
		else:
			win3d.toggle_grab_window(held)
		_action_message("Window released")
		return {"ok": true, "output": held}
	if held != -1:
		return {"ok": true, "output": held}
	var target := _raycast_window_target(_aim_pos())
	if not target.has("local"):
		return {"ok": false, "error": "no window aimed"}
	win3d.toggle_grab_window(target["local"])
	_action_message("Window grabbed")
	return {"ok": true, "output": target["local"]}

func _on_window_menu_grab(wid: int) -> void:
	# Toggle ON/OFF : grab ON → fermer le menu et amener la fenêtre à la
	# distance de spawn (elle peut être loin ou hors de vue) ; grab OFF →
	# relâcher la prise, le menu reste ouvert.
	win3d.toggle_grab_window(wid, true)
	_action_message("Window grabbed" if win3d.get_grabbed_window_id() == wid else "Window released")
	window_menu.hide_menu()

func _on_window_menu_focus(wid: int) -> void:
	focus.enter_focus(wid)
	window_menu.hide_menu()

func _on_window_menu_toggle_hide(wid: int) -> void:
	win3d.toggle_hide(wid)
	if win3d.quads.has(wid):
		_action_message("Window shown" if win3d.quads[wid].visible else "Window hidden")
	window_menu.hide_menu()

func _on_window_menu_find(wid: int) -> void:
	fx.toggle_find(wid)
	window_menu.hide_menu()

func _on_window_menu_pin(wid: int) -> void:
	_toggle_pin(wid)
	window_menu.hide_menu()

func _on_window_menu_share(wid: int) -> void:
	# Partage « screenshare » : on ne fait que basculer la visibilité du quad
	# chez les autres joueurs — aucune interaction distante possible. Seulement en session.
	if not lan.is_session_active():
		return
	var shared: bool = not win3d.is_window_shared(wid)
	win3d.set_window_shared(wid, shared)
	_action_message("Window shared" if shared else "Window no longer shared")
	window_menu.hide_menu()

func _on_window_menu_screenshot(wid: int) -> void:
	# On ferme le menu avant de capturer (comme GRAB/FOCUS) pour un cliché
	# propre de la fenêtre. La capture part de la texture CPU de la fenêtre
	# (celle de la preview du menu / du partage OBS) : grim ne peut pas isoler
	# un quad 3D, on sauvegarde l'image directement.
	window_menu.hide_menu()
	_take_window_screenshot(wid)

# ── Captures d'écran ─────────────────────────────────────────────────

# Capture plein écran : readback natif Godot du viewport (world + overlays
# 2D, menus compris), enregistré dans le dossier de captures du menu pause.
func _set_tps(on: bool) -> void:
	player.set_tps(on)
	_refresh_body_view()


# Corps du joueur local : un avatar (celui qu'il a choisi, éventuellement custom) enfant du joueur. En 1ère
# personne la tête est cachée (full body awareness), en 3e personne il est entier. CYBERREALM_NO_FULLBODY=1 le coupe.
func _spawn_body_avatar() -> void:
	if _body_avatar != null and is_instance_valid(_body_avatar):
		_body_avatar.queue_free()
	_body_avatar = null
	player.set_eye_height(NAN)
	if OS.get_environment("CYBERREALM_NO_FULLBODY") == "1" or lan == null or not is_instance_valid(lan):
		return
	var av: Node = lan.spawn_freecam_avatar(player)
	if av == null:
		return
	av.name = "BodyAvatar"
	av.scale = Vector3.ONE      # l'échelle du joueur (parent) s'applique déjà
	var lbl := av.find_child("NameLabel", true, false) as Node3D
	if lbl != null:
		lbl.visible = false          # pas de pseudo flottant au-dessus de soi
		lbl.remove_from_group("avatar_name_label")
	_body_avatar = av
	_refresh_body_view()


func _refresh_body_view() -> void:
	if _body_avatar == null or not is_instance_valid(_body_avatar):
		if player.tps_active:
			_spawn_body_avatar()
		return
	var fp: bool = not player.tps_active
	var enabled: bool = pause_menu.is_fullbody_enabled()
	var supported: bool = _body_avatar.set_first_person(fp)
	# Suivi de la tête : complet avec le head bobbing (corps visible ou non), position fixe prise sur la tête au
	# démarrage si le corps est visible sans head bobbing, aucun sinon (et jamais en vue libre).
	var bob: bool = pause_menu.is_head_bob_enabled()
	var follow := 0     # avatar.gd HeadFollow : 0 OFF, 1 FIXED, 2 FULL
	if not player.freecam_active:
		follow = 2 if bob else (1 if enabled else 0)
	_body_avatar.set("head_follow_mode", follow)
	# Option « Full body awareness » coupée : pas de corps en 1ère personne (la 3e personne le montre toujours).
	_body_avatar.set_suppressed(player.freecam_active or (fp and not enabled))
	# Caméra à hauteur de la tête de l'avatar (chaque avatar a sa taille) ; hauteur d'origine si le corps est coupé.
	var use_head: bool = supported and (not fp or enabled)
	player.set_eye_height(_body_avatar.get_eye_height_local() if use_head else NAN)


func _toggle_freecam() -> void:
	if _freecam != null and is_instance_valid(_freecam):
		_close_freecam()
	else:
		_open_freecam()
		return


func _open_freecam() -> void:
	if _freecam != null and is_instance_valid(_freecam):
		return
	layers.deactivate_layer_interact()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	var fc: Node3D = Node3D.new()
	fc.name = "FreeCam"
	fc.set_script(FREE_CAM_SCRIPT)
	fc.player = player
	fc.sensitivity = player.mouse_sensitivity
	fc.pad_look_speed = player.pad_look_speed
	var we := _level_world_environment()
	if we != null:
		fc.environment = we.environment
		fc.camera_attributes = we.camera_attributes
	player.add_child(fc)
	_freecam = fc
	player.freecam_active = true
	_refresh_body_view()
	# Avatar personnel planté à la position du joueur (visible même en solo).
	if lan != null and is_instance_valid(lan):
		_freecam_avatar = lan.spawn_freecam_avatar(player)


func _close_freecam() -> void:
	if _freecam != null and is_instance_valid(_freecam):
		_freecam.queue_free()
	_freecam = null
	if _freecam_avatar != null and is_instance_valid(_freecam_avatar):
		_freecam_avatar.queue_free()
	_freecam_avatar = null
	player.freecam_active = false
	_refresh_body_view()
	# La caméra détachée a pris current=true : la rendre au joueur (tête ou caméra TPS).
	player.refresh_current_camera()


func _take_screenshot() -> void:
	var img: Image = get_viewport().get_texture().get_image()
	if img == null or img.is_empty():
		return
	_save_screenshot_img(img, "cyberrealm")

# Capture d'une fenêtre : image CPU de la fenêtre sélectionnée (même source
# que la preview du menu fenêtres et que la capture OBS d'une fenêtre).
func _take_window_screenshot(wid: int) -> void:
	var img: Image = win3d.get_window_image(wid)
	if img == null or img.is_empty():
		return
	_save_screenshot_img(img, "cyberrealm-window-%d" % wid)

# Capture d'une zone (PrtSc en mode focus) : le viewport complet est croppé
# sur le rectangle choisi, puis enregistré comme les autres screenshots.
# La marquise et l'assombrissement ont déjà été masqués par focus (émis avant
# l'émission du signal) ; le curseur, lui, doit être masqué ici : on attend la
# fin du render de la frame pour que get_image() ne voie ni l'overlay ni le
# curseur, sinon le carré de sélection ET le curseur apparaîtraient dans le
# cliché. Le curseur est restauré dès que la frame « propre » est capturée.
func _on_focus_zone_capture(screen_rect: Rect2) -> void:
	var local_cursor_visible := false
	if focus.cursor_overlay != null and focus.cursor_overlay.visible:
		local_cursor_visible = true
		focus.cursor_overlay.visible = false
	var remote_cursor_visible := false
	if focus.remote_cursor_overlay != null and focus.remote_cursor_overlay.visible:
		remote_cursor_visible = true
		focus.remote_cursor_overlay.visible = false
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	if focus.cursor_overlay != null:
		focus.cursor_overlay.visible = local_cursor_visible
	if focus.remote_cursor_overlay != null:
		focus.remote_cursor_overlay.visible = remote_cursor_visible
	if img == null or img.is_empty():
		return
	var crop: Rect2i = focus.zone_rect_to_int(screen_rect, Vector2i(img.get_width(), img.get_height()))
	if crop.size.x <= 0 or crop.size.y <= 0:
		return
	_save_screenshot_img(img.get_region(crop), "cyberrealm-zone")

func _save_screenshot_img(img: Image, prefix: String) -> void:
	# Readbacks GPU (viewport) peuvent arriver dans un format non PNG-friendly :
	# on normalise en RGBA8 comme le fait present_manager avant l'upload.
	img.convert(Image.FORMAT_RGBA8)
	# Copie dans le presse-papier des fenêtres (image/png), même si
	# l'enregistrement du fichier échoue ensuite.
	var copied := false
	if compositor and compositor.has_method("clipboard_set_image_png"):
		var png := img.save_png_to_buffer()
		if not png.is_empty():
			compositor.clipboard_set_image_png(png)
			copied = true
	var folder: String = pause_menu.get_screenshot_folder()
	if folder.is_empty():
		if copied:
			_flash_screenshot()
			_action_message("Screenshot copied to the clipboard")
		return
	var err := DirAccess.make_dir_recursive_absolute(folder)
	if err != OK and not DirAccess.dir_exists_absolute(folder):
		if copied:
			_flash_screenshot()
			_action_message("Screenshot copied to the clipboard")
		return
	var t := Time.get_datetime_dict_from_system()
	var path := "%s/%s-%04d%02d%02d-%02d%02d%02d.png" % [
		folder, prefix,
		t.get("year", 0), t.get("month", 0), t.get("day", 0),
		t.get("hour", 0), t.get("minute", 0), t.get("second", 0),
	]
	var saved := img.save_png(path) == OK
	if not saved and not copied:
		return
	_flash_screenshot()
	_action_message("Screenshot saved: %s" % path.get_file() if saved else "Screenshot copied to the clipboard")

# Privée / orbite : bascule sur place, le menu reste ouvert (le bouton affiche le nouvel état).
func _on_window_menu_private(wid: int) -> void:
	var priv: bool = capture_privacy.toggle(wid)
	_action_message("Window hidden from screen sharing" if priv else "Window visible in screen sharing")

func _on_window_menu_orbit(wid: int) -> void:
	_toggle_orbit(wid)

func _on_window_menu_orbit_group(wid: int) -> void:
	_toggle_orbit(wid, true)

# Grab de tout le groupe collé, comme GRAB : saisi → le menu se ferme ; relâché → il reste ouvert.
func _on_window_menu_grab_group(wid: int) -> void:
	win3d.toggle_group_grab(wid)
	if win3d.is_group_grabbed(wid):
		_action_message("Window group grabbed")
		window_menu.hide_menu()
	else:
		_action_message("Window group released")

# Le sélecteur d'écran remplace le menu fenêtre (il reprend la souris à sa fermeture).
func _on_window_menu_send_to_screen(wid: int) -> void:
	window_menu.hide_menu()
	_open_screen_picker(wid)

func _on_window_menu_quit(wid: int) -> void:
	WindowLayouts.request_close(compositor, wid)
	_action_message("Closing the window")

func _on_window_menu_closed() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

func _on_keyboard_closed() -> void:
	# Le B qui a refermé le clavier virtuel ne doit pas rouvrir le menu
	# radial dans la même frame (le toggle radial est pollé en _process).
	_menu_just_closed = true
	# Le clavier virtuel suit le mode interaction : le refermer (B/START sur
	# le clavier, toggle manette, action radial) coupe aussi ce mode.
	if interact_mode_active:
		compositor.release_all_keys()
		interact_mode_active = false
		player.interact_mode_active = false
	# Mode focus : la souris revient à la fenêtre (visible, ou capturée si le client a verrouillé le pointeur) ; la
	# capturer comme en vue FPS figeait le curseur piloté au stick.
	if focus.is_active():
		focus.restore_pointer_after_layer()
	elif not layers.layer_interact_active:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

# Un menu du jeu (pause, fenêtres, radial, capture, tuto) s'ouvre : on
# masque le clavier virtuel et on coupe le mode interaction, comme le fait
# déjà l'ouverture du menu pause.
func _on_game_menu_visibility_changed(menu: Control) -> void:
	if not menu.visible:
		return
	if keyboard.visible:
		keyboard.hide_menu()
	if interact_mode_active:
		compositor.release_all_keys()
		interact_mode_active = false
		player.interact_mode_active = false

# ── Menu radial contextuel ────────────────────────────────────────

func _determine_radial_context() -> String:
	if focus.is_active():
		return "focus"
	var target := _raycast_window_target(_aim_pos())
	if target.has("local") or target.has("remote_peer"):
		return "window"
	return "fps"

# ── Aide contextuelle (context_hints.gd) ─────────────────────────

## Situation du joueur pour l'aide ; {} quand rien ne doit s'afficher (menu, saisie, verrouillage…).
func _hint_context() -> Dictionary:
	if lan == null or chat_box == null or file_share == null:
		return {} # _ready pas terminé
	for menu: Control in [pause_menu, window_menu, radial_menu, capture_selector, screen_picker, tutorial, keyboard]:
		if menu.visible:
			return {}
	if layers.is_locked() or layers.keyboard_busy() or chat_box.is_typing() or file_share.is_modal_open() \
			or player.input_locked or (secondary_pointer != null and secondary_pointer.active) \
			or focus.zone_select_active:
		return {}
	var session: bool = lan.is_session_active()
	var ctx := {"session": session, "has_pin": pins.has_pin()}
	if pins.zooming:
		ctx["mode"] = "zoom"
	elif annotations_view.active:
		ctx["mode"] = "annotate"
	elif focus.is_active():
		if focus.in_game():
			return {} # jeu en plein écran : rien par-dessus
		ctx["mode"] = "focus"
		ctx["remote"] = focus.is_remote()
		ctx["inhibited"] = toplevel_bridge.shortcuts_inhibited()
	elif player.freecam_active:
		ctx["mode"] = "freecam"
	elif win3d.is_moving:
		ctx["mode"] = "moving"
	elif win3d.is_resizing:
		ctx["mode"] = "resizing"
	elif interact_mode_active:
		ctx["mode"] = "interact"
	elif layers.layer_interact_active:
		ctx["mode"] = "pointer"
	else:
		var target := _raycast_window_target(_aim_pos())
		if target.has("local"):
			var wid: int = target["local"]
			ctx.merge({"mode": "window", "shared": win3d.is_window_shared(wid), "private": win3d.is_window_private(wid),
				"pinned": pins.is_pinned(wid), "grouped": win3d.can_group_grab(wid), "orbiting": win3d.orbit.is_orbiting(wid),
				"screens": not secondary_screens.get_picker_screens().is_empty()})
		elif target.has("remote_peer"):
			ctx.merge({"mode": "remote_window",
				"shared": lan.is_remote_window_shared(target["remote_peer"], target["remote_wid"]),
				"pinned": pins.is_pinned_remote(target["remote_peer"], target["remote_wid"])})
		elif player.fly_active:
			ctx["mode"] = "fly"
		else:
			ctx.merge({"mode": "explore", "has_windows": not win3d.quads.is_empty(), "custom": _hint_custom_binds()})
	return ctx

## Bind d'une action, clavier/souris ou manette, tel qu'affiché dans l'aide ("" = aucun).
func _hint_label(action: String, pad: bool) -> String:
	if not InputMap.has_action(action):
		return ""
	var keys: Node = pause_menu.page_keybinds
	if pad:
		var t: String = keys._gamepad_binding_text(action)
		return "" if t == "None" else t
	for ev in InputMap.action_get_events(action):
		if ev is InputEventKey:
			var kev: InputEventKey = ev.duplicate()
			if kev.keycode == KEY_NONE:
				kev.keycode = _hint_logical_key(kev.physical_keycode)
			kev.physical_keycode = KEY_NONE
			return keys._kb_event_text(kev)
		if ev is InputEventMouseButton:
			return keys._kb_event_text(ev)
	return ""

## Lettre de la disposition de l'utilisateur pour une touche physique.
func _hint_logical_key(physical: int) -> int:
	var kl: Dictionary = pause_menu.get_keyboard_layout()
	return CONTEXT_HINTS.logical_key(physical, DisplayServer.get_name(),
		String(kl.get("layout", "")), String(kl.get("variant", "")))

## Les raccourcis personnalisés (lancement d'applications), pour l'aide de départ.
func _hint_custom_binds() -> Array:
	var out := []
	for bind in pause_menu.get_custom_binds():
		if not bind is Dictionary or String(bind.get("command", "")) == "":
			continue
		var shown: Dictionary = bind.duplicate()
		if shown.get("type", "") != "mouse":
			# Enregistré en position physique (cf. _try_custom_bind) ; JSON relit les nombres en float.
			shown["code"] = _hint_logical_key(int(shown.get("code", 0)))
		var text := String(pause_menu.page_keybinds._custom_bind_text(shown))
		out.append([text.get_slice(" → ", 0), "Run " + String(bind["command"]).left(40)])
	return out

# ── Prise de contrôle d'une fenêtre partagée (lot J) ──────────────────

func _peer_name(peer: int) -> String:
	var info: Variant = lan._players.get(peer, {})
	return String(info.get("name", "Player %d" % peer)) if info is Dictionary else "Player %d" % peer

## Fenêtre concernée : la fenêtre distante du focus distant, sinon celle visée. {} si aucune.
func _control_target() -> Dictionary:
	if focus.is_active():
		if focus.is_remote():
			return {"remote_peer": focus.get_remote_peer(), "remote_wid": focus.get_remote_wid()}
		return {}
	return _raycast_window_target(_aim_pos())

func _control_label(t: Dictionary) -> String:
	if not lan.is_session_active() or lan.window_share_restricted():
		return ""
	if t.has("remote_peer"):
		if lan.remote_control.is_controlling(t["remote_peer"], t["remote_wid"]):
			return "RELEASE CONTROL"
		return "REQUEST CONTROL" if lan.is_remote_window_shared(t["remote_peer"], t["remote_wid"]) else ""
	if t.has("local") and lan.remote_control.controller_of(t["local"]) != -1:
		return "TAKE BACK CONTROL"
	return ""

func _toggle_control() -> void:
	var t := _control_target()
	var rc = lan.remote_control
	if t.has("remote_peer"):
		var peer: int = t["remote_peer"]
		var wid: int = t["remote_wid"]
		if rc.is_controlling(peer, wid):
			rc.release_control(peer, wid)
		elif _control_label(t) == "REQUEST CONTROL" and rc.request_control(peer, wid):
			_action_message("Control of %s's window requested…" % _peer_name(peer))
	elif t.has("local") and rc.controller_of(t["local"]) != -1:
		rc.revoke(t["local"])

# ── Annotations (lot K) ──────────────────────────────────────────────

## Fenêtre partagée concernée : [owner, wid] (vue focus, sinon fenêtre visée), [] si non annotable.
func _annotation_target() -> Array:
	if lan == null:
		return []
	var me: int = lan.annotations.my_id()
	var t: Array = []
	if focus.is_active():
		if focus.is_remote():
			t = [focus.get_remote_peer(), focus.get_remote_wid()]
		elif focus.get_focus_window_id() != -1:
			t = [me, focus.get_focus_window_id()]
	else:
		var aim := _raycast_window_target(_aim_pos())
		if aim.has("local"):
			t = [me, aim["local"]]
		elif aim.has("remote_peer"):
			t = [aim["remote_peer"], aim["remote_wid"]]
	return t if not t.is_empty() and lan.annotations.is_annotatable(t[0], t[1]) else []

func _toggle_annotate() -> void:
	if not annotations_view.active and _annotation_target().is_empty():
		chat_box.add_system("Annotations: aim at one of your windows or a shared window" if lan.is_session_active()
			else "Annotations: aim at a window")
		return
	annotations_view.toggle()
	_action_message("Annotation mode: left click draws, right click erases your strokes" if annotations_view.active
		else "Annotation mode off")

## Invité : le propriétaire a accordé / refusé / retiré le contrôle de sa fenêtre.
func _on_control_changed(owner: int, wid: int, active: bool) -> void:
	if active:
		chat_box.add_system("You control %s's window: your mouse and keys go to it in focus view" % _peer_name(owner))
		if not (focus.is_active() and focus.is_remote()):
			focus.enter_remote_focus(owner, wid, lan.get_remote_window_texture(owner, wid))
	else:
		chat_box.add_system("You don't control %s's window" % _peer_name(owner))

## Propriétaire : un invité prend / perd le contrôle d'une de mes fenêtres.
func _on_guest_control_changed(guest: int, wid: int, active: bool) -> void:
	chat_box.add_system("%s %s « %s »" % [_peer_name(guest), "now controls" if active else "no longer controls",
		String(win3d.window_titles.get(wid, "window"))])

func _on_radial_action(action: String) -> void:
	match action:
		"control":
			_toggle_control()
		"annotate":
			_toggle_annotate()
		"clear_annotations":
			var at := _annotation_target()
			if not at.is_empty():
				lan.annotations.clear(at[0], at[1])
		"window_menu":
			_open_window_menu()
		"layer_interact":
			layers.toggle_layer_interact()
		"interact":
			# Le clavier virtuel suit le mode interaction (même règle que le
			# bind manette) : affiché à l'activation, refermé à la désactivation.
			# L'état cible est calculé AVANT le hide_menu : le signal
			# keyboard_closed coupe interact_mode dans la foulée (l'utilisateur
			# ne doit pas rester en mode interaction si le clavier se ferme).
			var new_interact := not interact_mode_active
			if new_interact:
				if not keyboard.visible:
					keyboard.show_menu(null, false)
			else:
				if keyboard.visible:
					keyboard.hide_menu()
				compositor.release_all_keys()
			interact_mode_active = new_interact
			player.interact_mode_active = new_interact
		"grab":
			var target := _raycast_window_target(_aim_pos())
			if target.has("local"):
				win3d.toggle_grab_window(target["local"])
		"grab_group":
			# Toute la chaîne de fenêtres collées est saisie d'un bloc. Le
			# radial est le seul moyen de LÂCHER ce grab : l'action Maj+G n'a
			# pas d'appui physique derrière elle une fois l'anneau validé,
			# c'est donc la seconde validation sur la même entrée qui termine
			# la saisie (et renomme l'entrée « DROP GROUP » entre-temps).
			var target := _raycast_window_target(_aim_pos())
			if target.has("local"):
				win3d.toggle_group_grab(target["local"])
		"focus":
			interact_mode_active = false
			player.interact_mode_active = false
			var target := _raycast_window_target(_aim_pos())
			if target.has("local"):
				layers.deactivate_layer_interact()
				focus.enter_focus(target["local"])
			elif target.has("remote_peer"):
				if lan.is_remote_window_shared(target["remote_peer"], target["remote_wid"]):
					layers.deactivate_layer_interact()
					focus.enter_remote_focus(target["remote_peer"], target["remote_wid"],
						lan.get_remote_window_texture(target["remote_peer"], target["remote_wid"]))
				else:
					chat_box.add_system("This window isn't shared")
		"kill":
			var target := _raycast_window_target(_aim_pos())
			if target.has("local"):
				WindowLayouts.request_close(compositor, target["local"])
		"pin":
			var target := _raycast_window_target(_aim_pos())
			if target.has("local"):
				_toggle_pin(target["local"])
			elif target.has("remote_peer"):
				_toggle_remote_pin(target["remote_peer"], target["remote_wid"])
		"pin_zoom":
			# Bascule la loupe sur le pin courant. Utilisable depuis le radial
			# ouvert PAR-DESSUS la loupe : c'est le seul moyen d'en sortir a la
			# manette, la loupe n'ecoutant que ui_cancel (ECHAP) et la molette.
			pins.toggle_zoom()
		"share":
			var target := _raycast_window_target(_aim_pos())
			if target.has("local") and lan.is_session_active():
				win3d.set_window_shared(target["local"], not win3d.is_window_shared(target["local"]))
		"hide":
			var target := _raycast_window_target(_aim_pos())
			if target.has("local"):
				win3d.toggle_hide(target["local"])
		"exit_focus":
			keyboard.hide_menu()
			focus.leave_focus()
			pins.set_zooming(false)
		"kill_focused":
			keyboard.hide_menu()
			if focus.is_active() and not focus.is_remote():
				WindowLayouts.request_close(compositor, focus.get_focus_window_id())
		"keyboard":
			keyboard.toggle_menu()
		"binds":
			var binds: Array = pause_menu.get_custom_binds()
			if binds.size() > 0:
				radial_menu.show_menu("binds", -1, binds)
		"waypoints":
			radial_menu.show_menu("waypoints", -1, $Waypoints.used_slots())
		"waypoint_add":
			$Waypoints.add_here()
		"chat":
			chat_box.open(true)
		"emotes":
			radial_menu.show_menu("emotes", -1, _emote_wheel_items())
		_:
			if action.begins_with("emote:"):
				lan.chat.send_emote(action.substr(6))
			elif action.begins_with("waypoint:"):
				radial_menu.show_menu("waypoint_slot", -1, [int(action.substr(9))])
			elif action.begins_with("waypoint_go:"):
				$Waypoints.goto_slot(int(action.substr(12)))
			elif action.begins_with("waypoint_set:"):
				$Waypoints.set_slot(int(action.substr(13)))
			elif action.begins_with("waypoint_del:"):
				$Waypoints.delete_slot(int(action.substr(13)))
			elif action.begins_with("bind:"):
				var cmd := action.substr(5)
				if not cmd.is_empty():
					compositor.launch_app(cmd)

# ── Sélecteur de capture OBS ─────────────────────────────────────────

# Supprime les fichiers du handshake de capture (pending + choice) laissés par
# une session précédente. Appelé au démarrage, avant launch_portals() : aucune
# source OBS ne peut être en cours de capture à ce moment, les fichiers sont
# donc forcément périmés.
func _cleanup_stale_capture_files() -> void:
	var rt := OS.get_environment("XDG_RUNTIME_DIR")
	if rt.is_empty():
		return
	for name: String in ["cyberrealm-capture-pending", "cyberrealm-capture-choice", "cyberrealm-capture-auto"]:
		var path := rt + "/" + name
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
	_selector_waiting = false

func _poll_capture_pending() -> void:
	var rt := OS.get_environment("XDG_RUNTIME_DIR")
	if rt.is_empty():
		return
	var pending := rt + "/cyberrealm-capture-pending"
	if _selector_waiting:
		# Un choix a été envoyé à portal-wlr : ne pas rouvrir le sélecteur
		# tant qu'il n'a pas consommé le fichier pending.
		if not FileAccess.file_exists(pending):
			_selector_waiting = false
		return
	if FileAccess.file_exists(pending) and not capture_selector.visible:
		# Cible fournie d'avance par une application (Ludodex, enregistrement de la
		# fenêtre de son jeu) : on répond à sa place, sans ouvrir le sélecteur.
		var auto := _take_capture_auto(rt)
		if not auto.is_empty():
			_write_capture_choice(auto)
			_selector_waiting = true
			return
		capture_selector.open_selector()

const CAPTURE_AUTO_MAX_AGE := 30 # s : au-delà, demande abandonnée (périmée)

# Consomme $XDG_RUNTIME_DIR/cyberrealm-capture-auto : une ligne, app_id ou titre
# de la fenêtre à capturer (même format que le choix du sélecteur). Fichier
# supprimé dans tous les cas ; "" s'il est absent, vide ou trop ancien.
func _take_capture_auto(rt: String) -> String:
	var path := rt + "/cyberrealm-capture-auto"
	if not FileAccess.file_exists(path):
		return ""
	var age := Time.get_unix_time_from_system() - FileAccess.get_modified_time(path)
	var choice := FileAccess.get_file_as_string(path).strip_edges()
	DirAccess.remove_absolute(path)
	if age > CAPTURE_AUTO_MAX_AGE or choice == "cancel":
		return ""
	return choice

# Fichiers de transfert LAN écrits dans user:// par LevelBaker/lan_manager :
# lan_bake.scn (hôte, niveau baké), lan_level.scn (client, niveau reçu),
# avatar_send.scn (hôte, avatar baké) et avatar_peer_<id>.scn (client, un
# avatar reçu par pair). Purge au démarrage : aucune session LAN n'est active,
# les IDs de pair (aléatoires) ne seront jamais réutilisés.
# S'y ajoutent les fichiers jetables d'une session : lan_asset_tmp.scn
# (LevelBaker, import d'un asset) et les captures de diagnostic du partage de
# fenêtre (share_sender.png, share_receiver_<pair>.png, une par pair).
func _cleanup_stale_user_files() -> void:
	var dir := DirAccess.open("user://")
	if dir == null:
		return
	for name: String in ["lan_bake.scn", "lan_level.scn", "avatar_send.scn",
			"lan_asset_tmp.scn", "share_sender.png"]:
		if dir.file_exists(name):
			dir.remove(name)
	for f in dir.get_files():
		if (f.begins_with("avatar_peer_") and f.ends_with(".scn")) \
				or (f.begins_with("share_receiver_") and f.ends_with(".png")):
			dir.remove(f)

## Confirmation d'une action (bind) dans le chat : « Fly mode on », « Window pinned »…
## Désactivable (General > Behaviour > Disable action messages in chat). Les refus et
## erreurs passent toujours par chat_box.add_system.
func _action_message(text: String) -> void:
	if pause_menu.are_action_messages_enabled():
		chat_box.add_system(text)

# Règle de session changée (ou session rejointe) : on atterrit si le vol n'est plus permis.
func _enforce_fly_rule() -> void:
	if player.fly_active and lan != null and not lan.fly_allowed():
		player.set_fly_active(false)
		chat_box.add_system("Fly mode is not allowed on this server")

# Loupe sur le PiP (pin_zoom) : rien sans fenêtre épinglée.
func _toggle_pin_zoom() -> void:
	var was: bool = pins.zooming
	pins.toggle_zoom()
	if pins.zooming != was:
		_action_message("Picture-in-picture zoom on" if pins.zooming else "Picture-in-picture zoom off")

# La souris peut-elle quitter l'écran du jeu (ou y rester ailleurs) : dès qu'elle est
# libre, menus du jeu compris ; pas en session verrouillée, ni quand un overlay ou
# le chat tient le clavier, ni pendant la loupe ou la vue libre.
func _pointer_can_leave() -> bool:
	return not (layers.is_locked() or layers.keyboard_busy() or chat_box.is_typing() or pins.zooming
		or player.freecam_active)

func _toggle_orbit(id: int, group := false) -> void:
	if group:
		var gon: bool = win3d.toggle_group_orbit(id)
		_action_message("Window group follows you" if gon else "Window group stays in place")
		return
	var on: bool = win3d.toggle_orbit(id)
	_action_message("Window follows you" if on else "Window stays in place")

# ── Envoi d'une fenêtre sur un écran secondaire (bind send_to_screen) ──

func _open_screen_picker(id: int) -> void:
	var screens: Array = secondary_screens.get_picker_screens()
	if screens.is_empty():
		chat_box.add_system("No secondary screen connected")
		return
	var info: Dictionary = secondary_screens.get_window_info(id)
	# Une case retrouve sa fenêtre par app_id : sans app_id, rien à enregistrer.
	if info.is_empty() or String(info.get("app_id", "")) == "":
		chat_box.add_system("This window has no app id: it can't be sent to a secondary screen")
		return
	_screen_picker_window = id
	screen_picker.open_picker(info, screens)

func _on_screen_picker_chosen(screen: String, slot: int) -> void:
	var info: Dictionary = secondary_screens.get_window_info(_screen_picker_window)
	if info.is_empty():
		chat_box.add_system("Window closed in the meantime")
		return
	var current: Dictionary = pause_menu.get_secondary_screens()
	var shown: Array = secondary_screens.get_window_slots(_screen_picker_window)
	var removing := ScreenConfig.is_assigned_at(current, screen, slot, info, shown)
	secondary_screens.unfloat(_screen_picker_window) # rangée dans une case (ou retirée)
	pause_menu.set_secondary_screens(ScreenConfig.assign_window(current, screen, slot, info, shown))
	_action_message("Window removed from %s" % screen if removing else "Window shown on %s" % screen)

func _on_capture_selector_chosen(choice: String) -> void:
	_write_capture_choice(choice)
	_selector_waiting = true
	capture_selector.close_selector()

func _on_capture_selector_cancelled() -> void:
	_write_capture_choice("cancel")
	_selector_waiting = true
	capture_selector.close_selector()

# Écrit le choix du joueur pour xdg-desktop-portal-wlr : "screen", un app_id
# ou un titre de fenêtre, ou "cancel" pour annuler (portal-wlr répond alors
# CANCELLED à l'application : aucune source n'est partagée).
func _write_capture_choice(choice: String) -> void:
	var rt := OS.get_environment("XDG_RUNTIME_DIR")
	if rt.is_empty():
		return
	var f := FileAccess.open(rt + "/cyberrealm-capture-choice", FileAccess.WRITE)
	if f:
		f.store_string(choice + "\n")
		f.close()

# ── Agent polkit ────────────────────────────────────────────────────

# Retourne le chemin de l'agent à lancer dans le jeu : réglage sauvegardé
# (menu pause) s'il existe, sinon détection automatique, sinon "" (agent
# système = dialogue sur le host).
func _find_polkit_agent() -> String:
	var configured: String = pause_menu.get_polkit_agent().strip_edges()
	if configured != "" and FileAccess.file_exists(configured):
		return configured
	for candidate in POLKIT_AGENT_CANDIDATES:
		if FileAccess.file_exists(candidate):
			return candidate
	return ""

# systemctl --user ciblant le bus D-Bus du host (le jeu a remplacé
# DBUS_SESSION_BUS_ADDRESS par son bus privé après launch_portals()).
func _host_systemctl(args: PackedStringArray) -> int:
	if _host_session_bus.is_empty():
		var full_args := PackedStringArray(["--user"])
		full_args.append_array(args)
		return OS.execute("systemctl", full_args, [], true)
	# Pas de shell : l'adresse du bus et les arguments restent des argv distincts.
	var full_args := PackedStringArray(["DBUS_SESSION_BUS_ADDRESS=" + _host_session_bus, "systemctl", "--user"])
	full_args.append_array(args)
	return OS.execute("env", full_args, [], true)

func _stop_host_polkit_agent() -> void:
	if _host_agent_stopped:
		return
	# systemctl --user stop est synchrone : à son retour l'agent KDE a quitté
	# et polkitd a libéré l'enregistrement d'agent de la session logind.
	if _host_systemctl(PackedStringArray(["stop", "plasma-polkit-agent.service"])) != 0:
		# Fallback si le service n'existe pas (GNOME, autre distribution) :
		# tue les deux agents hôte trouvables par pkill.
		# Motifs ancrés sur le nom de l'exécutable : un autre processus qui
		# mentionne simplement ce nom dans ses arguments n'est pas touché.
		OS.execute("pkill", ["-f", "^(\\S*/)?polkit-kde-authentication-agent-1(\\s|$)"], [], true) \
			&& OS.execute("pkill", ["-f", "^(\\S*/)?polkit-gnome-authentication-agent-1(\\s|$)"], [], true)
	_host_agent_stopped = true

func _restore_host_polkit_agent() -> void:
	if not _host_agent_stopped:
		return
	if _host_systemctl(PackedStringArray(["start", "plasma-polkit-agent.service"])) != 0:
		# Pas de service KDE (GNOME) : relance l'agent polkit-gnome en
		# arrière-plan sur le bus D-Bus et le display du host, pour que ses
		# dialogues s'affichent sur le DESKTOP (pas le bus privé du jeu).
		_restart_gnome_polkit_agent()
	_host_agent_stopped = false

# Relance l'agent polkit-gnome sur le bus D-Bus du host, en arrière-plan.
func _restart_gnome_polkit_agent() -> void:
	# Préfère le réglage utilisateur s'il pointe vers un binaire polkit-gnome,
	# sinon le candidat détecté (rien à faire si aucun n'existe).
	var agent_path: String = pause_menu.get_polkit_agent().strip_edges()
	if agent_path.find("polkit-gnome") == -1:
		agent_path = ""
	if agent_path == "":
		for candidate in POLKIT_AGENT_CANDIDATES:
			if candidate.find("polkit-gnome") != -1 and FileAccess.file_exists(candidate):
				agent_path = candidate
				break
	if agent_path == "":
		return
	# Bus D-Bus du host (capturé au boot) ; display Wayland hôte si le jeu l'a
	# pivoté. On préfixe la commande pour que l'agent s'inscrive au bon endroit.
	# Bus D-Bus du host (capturé au boot) ; display Wayland hôte si le jeu l'a
	# pivoté. L'agent est lancé via env(1), sans shell : aucune interpolation.
	var argv := PackedStringArray()
	if not _host_session_bus.is_empty():
		argv.append("DBUS_SESSION_BUS_ADDRESS=" + _host_session_bus)
	if not _host_wayland_display.is_empty():
		argv.append("WAYLAND_DISPLAY=" + _host_wayland_display)
	# Sinon : env actuel (Fallback X11, XDG_SESSION_TYPE, etc.).
	argv.append(agent_path)
	OS.create_process("env", argv)

func _sync_output_size() -> void:
	var sz := get_viewport().get_visible_rect().size
	compositor.set_output_size(int(sz.x), int(sz.y))

# Variables réglées par l'utilisateur, appliquées aux apps lancées ensuite : par
# le jeu (compositor.set_app_env) et depuis le bureau (cyberrealm-launch lit
# $XDG_RUNTIME_DIR/cyberrealm-app-env). Une variable retirée reprend la valeur
# du jeu s'il en pose une (GAME_APP_ENV), sinon disparaît.
var _user_app_env: Dictionary = {}

func _on_app_env_changed(vars: Dictionary) -> void:
	for k in _user_app_env:
		if vars.has(k):
			continue
		if GAME_APP_ENV.has(k):
			compositor.set_app_env(k, GAME_APP_ENV[k])
		elif k == "XDG_CONFIG_HOME" and _private_config != "":
			compositor.set_app_env(k, _private_config)
		else:
			compositor.unset_app_env(k)
	var expanded := {}
	for k in vars:
		expanded[k] = SystemConfig.expand_env(String(vars[k]))
		compositor.set_app_env(k, expanded[k])
	_user_app_env = vars.duplicate()
	var launch_vars := {}
	if _private_config != "":
		launch_vars["XDG_CONFIG_HOME"] = _private_config
	launch_vars.merge(expanded, true)
	var f := FileAccess.open(SystemConfig.launch_env_path(), FileAccess.WRITE)
	if f != null:
		f.store_string(SystemConfig.launch_env_text(launch_vars))

# Même flèche partout : fenêtres (compositeur), curseur logiciel KMS, fenêtres
# distantes en focus.
func _on_cursor_theme_changed(theme: String, size: int) -> void:
	XcursorTheme.set_current(theme, size)
	compositor.set_cursor_theme(theme, size)
	var kms_cursor := get_node_or_null("/root/KmsCursor")
	if kms_cursor != null and kms_cursor.has_method("refresh"):
		kms_cursor.refresh()
	focus.refresh_cursor_fallback()

func _on_polkit_agent_changed(path: String) -> void:
	if path.strip_edges() != "":
		_stop_host_polkit_agent()
	compositor.set_polkit_agent(path)

func _on_pins_layer_changed(above: bool) -> void:
	pins.set_pins_above_focus(above)

func _on_pins_opacity_changed(percent: int) -> void:
	pins.set_pins_opacity(percent)

func _on_pins_position_changed(position: String) -> void:
	pins.set_pins_position(position)

func _on_pins_size_divisor_changed(divisor: float) -> void:
	pins.set_pins_size_divisor(divisor)

# ── Cycle de vie ─────────────────────────────────────────────────────

func _on_quit_requested() -> void:
	# Ferme d'abord toutes les apps lancées dans le jeu (SIGTERM + grâce +
	# SIGKILL) puis quitte Godot ; le destructeur de WlrCompositor termine
	# xwayland-satellite et le bus D-Bus privé.
	# Avant : retenir les apps ouvertes (reprise de session au prochain démarrage).
	window_layouts.freeze_session()
	win3d.quitting = true
	compositor.shutdown_apps()
	# L'agent polkit du jeu vient d'être tué par shutdown_apps() : relancer
	# l'agent KDE hôte (dans le sens inverse, sa ré-inscription échouerait
	# tant que l'agent du jeu est encore enregistré).
	_restore_host_polkit_agent()
	get_tree().quit()

func _notification(what: int) -> void:
	# Fermeture de la fenêtre hors menu pause : même shutdown propre.
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		window_layouts.freeze_session()
		win3d.quitting = true
		compositor.shutdown_apps()
		_restore_host_polkit_agent()

func _on_pause_menu_visibility_changed() -> void:
	if pause_menu.visible:
		# Le menu pause reprend la souris : quitter le mode interaction layer.
		layers.deactivate_layer_interact()
		# Toujours libérer les touches enfoncées à l'ouverture du menu : le
		# relâchement réel serait ignoré par _input (retour tôt) et laisserait
		# une touche coincée côté xkbcommon. Inconditionnel : des touches
		# peuvent être enfoncées en mode focus ou via une layer surface aussi.
		compositor.release_all_keys()
		if interact_mode_active:
			interact_mode_active = false
			player.interact_mode_active = false
		if focus.is_active():
			focus.exit_focus()
			pins.set_zooming(false)

func _on_menu_visibility_changed() -> void:
	if not window_menu.visible and not pause_menu.visible:
		_menu_just_closed = true

# Fermeture du tutoriel (bouton Close ou Esc). Au premier lancement
# (déclenché automatiquement), on mémorise tutorial_seen pour ne plus
# le rejouer au démarrage.
func _on_tutorial_closed() -> void:
	if _tutorial_first_run:
		_tutorial_first_run = false
		pause_menu.set_tutorial_seen(true)
	_menu_just_closed = true

# Flash blanc bref (feedback croustillant d'une capture, sans texte).
func _flash_screenshot() -> void:
	if _flash_layer == null:
		_flash_layer = CanvasLayer.new()
		_flash_layer.layer = 100 # au-dessus de toute l'UI (layers <= 2)
		add_child(_flash_layer)
		_flash_rect = ColorRect.new()
		_flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_flash_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_flash_layer.add_child(_flash_rect)
	if _flash_tween != null and _flash_tween.is_valid():
		_flash_tween.kill()
	_flash_rect.color = Color(1, 1, 1, 0.45)
	_flash_tween = create_tween()
	_flash_tween.tween_property(_flash_rect, "color:a", 0.0, 0.12)

func _rebind_refs(n: Node, from: Object, to: Object) -> void:
	if n.get_script() != null:
		for p in n.get_property_list():
			if int(p.get("usage", 0)) & PROPERTY_USAGE_STORAGE == 0:
				continue
			var pname := String(p.get("name"))
			if pname != "script" and is_same(n.get(pname), from):
				n.set(pname, to)
	for c in n.get_children():
		_rebind_refs(c, from, to)

# ── Waypoints (SUPER+SHIFT+N / SUPER+N / SUPER+CTRL+N) ─────────────────────────────

func _setup_waypoints() -> void:
	var wp := Node.new()
	wp.set_script(load("res://scripts/main/waypoints.gd"))
	wp.name = "Waypoints"
	wp.set("player", player)
	wp.set("level_key", Callable(self, "_waypoint_level_key"))
	wp.set("can_handle", Callable(self, "_waypoints_allowed"))
	add_child(wp)

# Clé du niveau courant : uid de sa scène (sinon chemin). "" sur un niveau d'hôte LAN.
## Avatar d'un joueur pour le chat (bulles, emotes) : le sien (vue TPS / corps visible) ou celui d'un autre.
## Entrées de la roue d'emotes : [{id, emoji}] du catalogue (scripts/network/lan/chat.gd).
func _emote_wheel_items() -> Array:
	var list: Array = []
	for id in lan.chat.EMOTES:
		list.append({"id": id, "emoji": lan.chat.EMOTES[id][0]})
	return list

func _avatar_for_peer(peer_id: int) -> Node:
	# Sans pair réseau (solo), seul le joueur local peut émettre (emote jouée localement).
	if not lan.multiplayer.has_multiplayer_peer() or peer_id == lan.multiplayer.get_unique_id():
		return _body_avatar if _body_avatar != null and is_instance_valid(_body_avatar) else null
	return lan.get_remote_players().get(peer_id)

func _waypoint_level_key() -> String:
	if _level_swapped or _level_path == "":
		return ""
	var uid := ResourceLoader.get_resource_uid(_level_path)
	return ResourceUID.id_to_text(uid) if uid != ResourceUID.INVALID_ID else _level_path

func _waypoints_allowed() -> bool:
	return not (player.freecam_active or focus.is_active() or interact_mode_active or layers.keyboard_busy() or chat_box.is_typing()
			or window_menu.visible or capture_selector.visible or screen_picker.visible or pause_menu.visible)

extends Node
## Tests : le mode focus passe une fenêtre en plein ecran UNIQUEMENT
## si le client l'a demandee. Reaction en direct sur transition.

const Runner := preload("res://tests/runner.gd")
const FocusScript := preload("res://scripts/windows/focus_mode.gd")
const WindowsStub := preload("res://tests/fixtures/windows_stub.gd")
const CompStub := preload("res://tests/fixtures/focus_compositor_stub.gd")
const PlayerStub := preload("res://tests/fixtures/player_stub.gd")

var focus
var comp: Node
var winstub: Node3D
var ui: CanvasLayer
var player

func _setup() -> Variant:
	focus = Node3D.new()
	focus.set_script(FocusScript)
	get_tree().root.add_child(focus)
	comp = CompStub.new()
	winstub = WindowsStub.new()
	# setup() et enter_focus() ajoutent leurs TextureRect dans `ui` : un vrai
	# CanvasLayer est requis, `null` interromprait enter_focus avant la règle
	# fullscreen (et les tests passeraient pour la mauvaise raison).
	ui = CanvasLayer.new()
	get_tree().root.add_child(ui)
	# enter_focus écrit player.focus_mode_active à la première entrée : sans
	# player réel, la fonction s'interrompt AVANT _activate_window et les tests
	# passent pour la mauvaise raison.
	player = PlayerStub.new()
	get_tree().root.add_child(player)
	focus.setup(comp, player, ui, winstub, null)
	return true

func _teardown() -> void:
	if focus != null and is_instance_valid(focus):
		focus.free()
	focus = null
	if comp != null and is_instance_valid(comp):
		comp.free()
	comp = null
	if winstub != null and is_instance_valid(winstub):
		winstub.free()
	winstub = null
	if ui != null and is_instance_valid(ui):
		ui.free()
	ui = null
	if player != null and is_instance_valid(player):
		player.free()
	player = null

func _fail(r) -> bool:
	if r is String: return true
	if r != null and not bool(r): return true
	return false

## Entree en focus : fenêtre sans demande → focus_fullscreen_id reste -1
func test_entree_sans_demande_pas_de_fullscreen() -> Variant:
	if _setup() != true: return "setup"
	var id := 10
	winstub.ensure_quad(id, "App", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, false)
	focus.enter_focus(id)
	var r = Runner.assert_eq(focus.focus_fullscreen_id, -1,
		"sans demande, aucune fenêtre ne doit être forcee en fullscreen")
	if _fail(r): return r
	r = Runner.assert_eq(comp.fullscreen_calls.size(), 0,
		"aucun appel set_window_fullscreen a l'entree sans demande")
	_teardown()
	return true

## Entree en focus : fenêtre avec demande → fullscreen applique
func test_entree_avec_demande_fullscreen() -> Variant:
	if _setup() != true: return "setup"
	var id := 11
	winstub.ensure_quad(id, "Video", "app", Vector2(1280, 720))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, true)
	focus.enter_focus(id)
	var r = Runner.assert_eq(focus.focus_fullscreen_id, id,
		"avec demande, la fenêtre focusee devient fullscreen")
	if _fail(r): return r
	r = Runner.assert_true(comp.fullscreen_calls.size() >= 1,
		"set_window_fullscreen doit être appele a l'entree avec demande")
	if _fail(r): return r
	var first = comp.fullscreen_calls[0]
	r = Runner.assert_eq(first[0], id, "appel sur le bon id")
	if _fail(r): return r
	r = Runner.assert_eq(first[1], true, "appel avec true")
	if _fail(r): return r
	_teardown()
	return true

## Reaction en direct : demande survient PENDANT la session → bascule
func test_reaction_directe_demande_pendant_session() -> Variant:
	if _setup() != true: return "setup"
	var id := 20
	winstub.ensure_quad(id, "Player", "app", Vector2(640, 360))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, false)
	focus.enter_focus(id)
	var calls0 = comp.fullscreen_calls.size()
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, true)
	if focus.has_method("_process"):
		focus._process(0.016)
	var r = Runner.assert_eq(focus.focus_fullscreen_id, id,
		"la demande en direct doit activer le fullscreen")
	if _fail(r): return r
	r = Runner.assert_true(comp.fullscreen_calls.size() > calls0,
		"transition demande → true doit appeler set_window_fullscreen")
	if _fail(r): return r
	_teardown()
	return true

## Reaction en direct : annulation pendant session → retour taille naturelle
## L'annulation du fullscreen par la fenêtre ACTIVE ne doit PAS lui rendre une
## barre de titre : elle redevient une fenêtre de pile, pas la fenêtre active.
## Le bug : _apply_fullscreen_request(false) faisait _ensure_title_bar(id) sans
## vérifier si id est la fenêtre active.
## Chemin réel en jeu : clic sur une fenêtre de PILE. Elle est remontée et
## activée : elle perd sa barre, l'ancienne active la récupère. C'est le chemin
## le plus fréquent (l'utilisateur clique pour changer de fenêtre).
func test_activation_par_clic_preserve_invariant_pile() -> Variant:
	if _setup() != true: return "setup"
	var a := 40
	var b := 41
	var c := 42
	winstub.ensure_quad(a, "A", "app", Vector2(640, 360))
	winstub.ensure_quad(b, "B", "app", Vector2(640, 360))
	winstub.ensure_quad(c, "C", "app", Vector2(640, 360))
	_enter_initial_stack([a, b, c])
	# c active, a et b en pile avec barre
	var r = Runner.assert_true(not _has_bar(c), "c active sans barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(a), "a en pile avec barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(b), "b en pile avec barre")
	if _fail(r): return r
	# Clic sur a : a est remontée et devient active
	focus._raise_window(a)
	focus._activate_window(a)
	r = Runner.assert_true(not _has_bar(a), "a devient active : plus de barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(b), "b redevient pile : garde sa barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(c), "c redevient pile : garde sa barre")
	if _fail(r): return r
	# Réactivation de c : doit reprendre sa barre, a la perdre
	focus._raise_window(c)
	focus._activate_window(c)
	r = Runner.assert_true(not _has_bar(c), "c active : plus de barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(a), "a en pile : barre retrouvée")
	if _fail(r): return r
	_teardown()
	return true

func test_annulation_fullscreen_active_ne_rend_pas_de_barre() -> Variant:
	if _setup() != true: return "setup"
	var id := 22
	winstub.ensure_quad(id, "Player", "app", Vector2(640, 360))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, true)
	focus.enter_focus(id)
	# En fullscreen : pas de barre (déjà confirmé par test_entree_avec_demande)
	var r = Runner.assert_true(not _has_bar(id), "fullscreen = pas de barre")
	if _fail(r): return r
	# Annulation en cours de session
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, false)
	if focus.has_method("_process"):
		focus._process(0.016)
	r = Runner.assert_eq(focus.focus_fullscreen_id, -1,
		"le fullscreen doit être levé")
	if _fail(r): return r
	r = Runner.assert_true(not _has_bar(id),
		"après annulation, la fenêtre ACTIVE ne doit toujours pas avoir de barre")
	if _fail(r): return r
	_teardown()
	return true

## Le cycle complet : fenêtre de pile derrière, active sans barre, et chaque
## bascule de fullscreen préserve l'invariant (active sans barre, pile avec).
func test_invariant_barre_preserve_pendant_bascule_fullscreen() -> Variant:
	if _setup() != true: return "setup"
	var a := 30
	var b := 31
	winstub.ensure_quad(a, "Arriere", "app", Vector2(640, 360))
	winstub.ensure_quad(b, "Avant", "app", Vector2(640, 360))
	_enter_initial_stack([a, b])
	# b active sans barre, a en pile avec barre
	var r = Runner.assert_true(not _has_bar(b), "b active sans barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(a), "a en pile garde sa barre")
	if _fail(r): return r
	# b demande le fullscreen
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(b, true)
	if focus.has_method("_process"):
		focus._process(0.016)
	r = Runner.assert_eq(focus.focus_fullscreen_id, b, "b fullscreen")
	if _fail(r): return r
	r = Runner.assert_true(not _has_bar(b), "b fullscreen sans barre")
	if _fail(r): return r
	# b annule
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(b, false)
	if focus.has_method("_process"):
		focus._process(0.016)
	r = Runner.assert_eq(focus.focus_fullscreen_id, -1, "b plus fullscreen")
	if _fail(r): return r
	r = Runner.assert_true(not _has_bar(b), "b active toujours sans barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(a), "a en pile toujours avec barre")
	if _fail(r): return r
	_teardown()
	return true

func test_reaction_directe_annulation_pendant_session() -> Variant:
	if _setup() != true: return "setup"
	var id := 21
	winstub.ensure_quad(id, "Player", "app", Vector2(640, 360))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, true)
	focus.enter_focus(id)
	var calls0 = comp.fullscreen_calls.size()
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, false)
	if focus.has_method("_process"):
		focus._process(0.016)
	var r = Runner.assert_eq(focus.focus_fullscreen_id, -1,
		"l'annulation doit retirer le fullscreen")
	if _fail(r): return r
	r = Runner.assert_true(comp.fullscreen_calls.size() > calls0,
		"transition true→false doit appeler set_window_fullscreen(false)")
	if _fail(r): return r
	var last = comp.fullscreen_calls[comp.fullscreen_calls.size()-1]
	r = Runner.assert_eq(last[0], id)
	if _fail(r): return r
	r = Runner.assert_eq(last[1], false)
	if _fail(r): return r
	_teardown()
	return true

## Frame stable : aucun appel supplementaire sur frame stable
func test_zero_appel_sur_frame_stable() -> Variant:
	if _setup() != true: return "setup"
	var id := 30
	winstub.ensure_quad(id, "App", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, true)
	focus.enter_focus(id)
	var calls_after_enter = comp.fullscreen_calls.size()
	if focus.has_method("_process"):
		focus._process(0.016)
		focus._process(0.016)
		focus._process(0.016)
	var r = Runner.assert_eq(comp.fullscreen_calls.size(), calls_after_enter,
		"aucun appel sur frame stable")
	if _fail(r): return r
	_teardown()
	return true

## Le piège de la boucle : la demande arrive par le chemin live (_process),
## la bascule se fait UNE fois, puis les frames suivantes ne doivent plus
## rien envoyer. C'est le test qui protège du flood de configure par frame.
func test_idempotence_apres_bascale_live() -> Variant:
	if _setup() != true: return "setup"
	var id := 31
	winstub.ensure_quad(id, "App", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, false)
	focus.enter_focus(id)
	var calls_before = comp.fullscreen_calls.size()
	# La bascule live : une seule frame doit produire UN appel (true)
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, true)
	if focus.has_method("_process"):
		focus._process(0.016)
	var r = Runner.assert_eq(comp.fullscreen_calls.size(), calls_before + 1,
		"la bascule live doit produire exactement UN appel")
	if _fail(r): return r
	var calls_after_bascule = comp.fullscreen_calls.size()
	# Puis dix frames stables : plus rien
	if focus.has_method("_process"):
		for i in range(10):
			focus._process(0.016)
	r = Runner.assert_eq(comp.fullscreen_calls.size(), calls_after_bascule,
		"dix frames stables après bascule : aucun appel supplémentaire")
	if _fail(r): return r
	_teardown()
	return true

## Entre en focus avec des fenêtres de la PILE INITIALE : ni « ouvertes pendant
## le focus » ni la règle d'exception de la barre (focus_opened_during). La
## dernière est l'active (sans barre), les autres sont en pile (avec barre).
## Entrer plusieurs fenêtres de suite les rendrait toutes « ouvertes pendant »
## sauf la première, et l'active garderait alors sa barre (règle voulue, testée
## à part dans test_fenetre_ouverte_pendant_le_focus_garde_sa_barre).
func _enter_initial_stack(ids: Array) -> void:
	for id: int in ids:
		focus.enter_focus(id)
	focus.focus_opened_during.clear()
	for id: int in ids:
		if id != ids[-1]:
			focus.titlebar._ensure_title_bar(id)
	focus._activate_window(ids[-1])

func _has_bar(id: int) -> bool:
	return focus.focus_title_bars.has(id) \
		and is_instance_valid(focus.focus_title_bars[id])

## La fenêtre ACTIVE n'affiche aucune barre de titre : elle est au premier
## plan, l'utilisateur interagit avec elle, une barre serait un leurre. Les
## fenêtres DERRIÈRE elle dans la pile gardent la leur.
func test_fenetre_active_sans_barre() -> Variant:
	if _setup() != true: return "setup"
	var id := 60
	winstub.ensure_quad(id, "Active", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, false)
	focus.enter_focus(id)
	var r = Runner.assert_true(not _has_bar(id),
		"la fenêtre active ne doit avoir aucune barre de titre")
	if _fail(r): return r
	_teardown()
	return true

## Une fenêtre qui n'est PAS active conserve sa barre : elle fait partie de
## la pile et doit rester identifiable/déplaçable.
func test_fenetre_de_pile_garde_sa_barre() -> Variant:
	if _setup() != true: return "setup"
	var a := 61
	var b := 62
	winstub.ensure_quad(a, "Arriere", "app", Vector2(800, 600))
	winstub.ensure_quad(b, "Active", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(a, false)
		comp.request_fullscreen(b, false)
	_enter_initial_stack([a, b])
	var r = Runner.assert_true(not _has_bar(b),
		"la fenêtre active (b) n'a pas de barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(a),
		"la fenêtre de pile (a) doit garder sa barre")
	if _fail(r): return r
	_teardown()
	return true

## Quand la fenêtre active quitte la pile, la suivante devient active et perd
## sa barre à son tour : il ne doit pas rester une barre orpheline sur
## l'ancienne active-now-inactive.
func test_pile_reste_sans_barre_apres_fermeture_active() -> Variant:
	if _setup() != true: return "setup"
	var a := 63
	var b := 64
	winstub.ensure_quad(a, "Arriere", "app", Vector2(800, 600))
	winstub.ensure_quad(b, "Active", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(a, false)
		comp.request_fullscreen(b, false)
	focus.enter_focus(a)
	focus.enter_focus(b)
	await focus.on_window_unmapped(b)
	var r = Runner.assert_true(not _has_bar(a),
		"la nouvelle active (a) doit avoir perdu sa barre")
	if _fail(r): return r
	_teardown()
	return true

## Règle d'exception : une fenêtre OUVERTE PENDANT le focus n'est pas maximisée,
## c'est une vraie fenêtre déplaçable : elle garde sa barre même quand elle est
## active (focus_opened_during dans _activate_window).
func test_fenetre_ouverte_pendant_le_focus_garde_sa_barre() -> Variant:
	if _setup() != true: return "setup"
	var a := 66
	var b := 67
	winstub.ensure_quad(a, "Premiere", "app", Vector2(800, 600))
	winstub.ensure_quad(b, "Ouverte pendant", "app", Vector2(800, 600))
	focus.enter_focus(a)
	focus.enter_focus(b)
	var r = Runner.assert_true(focus.focus_opened_during.has(b),
		"b est ouverte pendant le focus")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(b),
		"b, active mais ouverte pendant le focus, garde sa barre")
	if _fail(r): return r
	r = Runner.assert_true(_has_bar(a),
		"a, redevenue fenêtre de pile, a sa barre")
	_teardown()
	return r

## Le centrage compense d'une demi-hauteur de barre pour centrer barre+contenu.
## Sans barre (fenêtre active), ce décalage LA RENDRAIT trop basse. On mesure
## l'écart réel de position AVEC puis SANS barre sur la même fenêtre : il doit
## valoir exactement une demi-hauteur de barre. Si la garde était absente,
## le « sans barre » serait identique au « avec barre ».
func test_centrage_compense_seulement_si_barre() -> Variant:
	if _setup() != true: return "setup"
	var id := 65
	winstub.ensure_quad(id, "Active", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(id, false)
	# La première fenêtre d'un focus est MAXIMISÉE (pas de centrage) : on entre
	# donc d'abord une autre fenêtre, et `id` est « ouverte pendant le focus » :
	# affichée à sa taille, centrée, donc soumise à la compensation de barre.
	var first := 64
	winstub.ensure_quad(first, "Premiere", "app", Vector2(800, 600))
	focus.enter_focus(first)
	focus.enter_focus(id)
	# Position de la fenêtre ACTIVE (sans barre, centrée sur son contenu seul).
	# Une fenêtre ouverte pendant le focus reçoit sa barre à l'activation : on
	# l'ôte pour mesurer la référence.
	focus.titlebar._remove_title_bar(id)
	focus._refresh_rect_layout(id)
	var y_sans_barre: float = focus.focus_rects[id].position.y
	# On lui donne une barre et on relayout : le compensation doit la remonter
	# d'exactement une demi-hauteur de barre.
	focus.titlebar._ensure_title_bar(id)
	focus._refresh_rect_layout(id)
	var y_avec_barre: float = focus.focus_rects[id].position.y
	# Le code ajoute la demi-hauteur (rect.position.y += titlebar_h * 0.5).
	var expected := y_sans_barre + FocusScript.titlebar_h() * 0.5
	var r = Runner.assert_approx(y_avec_barre, expected, 0.001,
		"avec barre, le contenu doit être remonté d'une demi-hauteur exacte")
	if _fail(r): return r
	# Et l'inverse : retirer la barre doit supprimer le décalage, pas le garder.
	focus.titlebar._remove_title_bar(id)
	focus._refresh_rect_layout(id)
	var y_retour: float = focus.focus_rects[id].position.y
	r = Runner.assert_approx(y_retour, y_sans_barre, 0.001,
		"sans barre, le décalage doit disparaître (pas de fenêtre trop basse)")
	if _fail(r): return r
	_teardown()
	return true

## Promotion : fenêtre fullscreen quitte pile → nouveau sommet promu SEULEMENT s'il a demande
func test_promotion_respecte_demande() -> Variant:
	if _setup() != true: return "setup"
	var top := 40
	var next := 41
	winstub.ensure_quad(top, "Top", "app", Vector2(800, 600))
	winstub.ensure_quad(next, "Next", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(top, true)
		comp.request_fullscreen(next, false)
	focus.enter_focus(top)
	focus.enter_focus(next)
	if focus.has_method("on_window_unmapped"):
		await focus.on_window_unmapped(top)
	var r = Runner.assert_eq(focus.focus_fullscreen_id, -1,
		"ne pas promouvoir un sommet qui n'a pas demande le fullscreen")
	if _fail(r): return r
	_teardown()
	return true

## Promotion inverse : nouveau sommet demande → promu
func test_promotion_si_sommet_demande() -> Variant:
	if _setup() != true: return "setup"
	var top := 50
	var next := 51
	winstub.ensure_quad(top, "Top", "app", Vector2(800, 600))
	winstub.ensure_quad(next, "Next", "app", Vector2(800, 600))
	if comp.has_method("request_fullscreen"):
		comp.request_fullscreen(top, true)
		comp.request_fullscreen(next, true)
	focus.enter_focus(top)
	focus.enter_focus(next)
	if focus.has_method("on_window_unmapped"):
		await focus.on_window_unmapped(top)
	var r = Runner.assert_eq(focus.focus_fullscreen_id, next,
		"promouvoir le sommet s'il a demande le fullscreen")
	if _fail(r): return r
	_teardown()
	return true

## Fenêtre ouverte pendant le focus à la taille de l'écran (Kate restaure sa
## dernière taille) : redimensionnée UNE fois pour tenir sous sa barre de titre.
func test_fenetre_ouverte_pendant_trop_grande_est_reduite() -> Variant:
	if _setup() != true: return "setup"
	var vp: Vector2 = focus.get_viewport().get_visible_rect().size
	var id := 70
	focus.focus_opened_during[id] = true
	comp.geometry_sizes[id] = vp
	focus._fit_opened_during(id)
	var r = Runner.assert_eq(comp.size_calls.size(), 1, "un redimensionnement demandé")
	if _fail(r): _teardown(); return r
	var call: Array = comp.size_calls[0]
	r = Runner.assert_true(call[1] < vp.x and call[2] < vp.y - focus.titlebar_h(),
		"la nouvelle taille tient dans le viewport sous la barre : %s" % [call])
	if _fail(r): _teardown(); return r
	focus._fit_opened_during(id)
	r = Runner.assert_eq(comp.size_calls.size(), 1, "pas de nouvelle demande ensuite")
	_teardown()
	return r

## Petite fenêtre ouverte pendant le focus, ou fenêtre déjà là avant : intacte.
func test_fenetre_qui_tient_ou_d_avant_le_focus_intacte() -> Variant:
	if _setup() != true: return "setup"
	var vp: Vector2 = focus.get_viewport().get_visible_rect().size
	focus.focus_opened_during[71] = true
	comp.geometry_sizes[71] = vp * 0.5
	focus._fit_opened_during(71)
	comp.geometry_sizes[72] = vp * 2.0
	focus._fit_opened_during(72)
	var r = Runner.assert_eq(comp.size_calls.size(), 0, "aucun redimensionnement")
	_teardown()
	return r

## Bouton maximiser : la pile de A (A + C) est mise de côté sans repartir en
## 3D ; fermer B la ramène à l'identique.
func test_chaque_principale_a_sa_pile() -> Variant:
	if _setup() != true: return "setup"
	var a := 60
	var b := 61
	var c := 63
	for id in [a, b, c]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	focus.enter_focus(a)
	focus.enter_focus(c)
	focus.enter_focus(b)
	focus.promote_to_focus(b)
	var r = Runner.assert_eq(focus.focus_stack, [b], "promotion : B démarre une pile vide")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(winstub.released_frozen.size(), 0, "la pile de A ne repart pas en 3D")
	if _fail(r): _teardown(); return r
	r = Runner.assert_true(winstub.focus_frozen.has(a) and winstub.focus_frozen.has(c),
		"A et C restent gelés (suspendus)")
	if _fail(r): _teardown(); return r
	winstub.quads.erase(b)
	await focus.on_window_unmapped(b)
	r = Runner.assert_true(focus.is_active(), "fermer B ne quitte pas le mode focus")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(focus.focus_stack, [a, c], "la pile de A revient à l'identique")
	if _fail(r): _teardown(); return r
	r = Runner.assert_true(not focus.focus_opened_during.has(a) and focus.focus_opened_during.has(c),
		"A reste principale, C reste flottante")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(focus.get_focus_window_id(), c, "la fenêtre du sommet redevient active")
	if _fail(r): _teardown(); return r
	r = Runner.assert_true(focus.focus_rects[a].visible and focus.focus_rects[c].visible,
		"overlays de nouveau visibles")
	_teardown()
	return r

## Sortie du focus pendant qu'une pile est suspendue : toutes ses fenêtres
## sont rendues à la 3D.
func test_sortie_rend_les_piles_suspendues() -> Variant:
	if _setup() != true: return "setup"
	var a := 64
	var b := 65
	for id in [a, b]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	focus.enter_focus(a)
	focus.enter_focus(b)
	focus.promote_to_focus(b)
	focus.exit_focus()
	var ids := []
	for rel in winstub.released_frozen:
		ids.append(rel["id"])
	ids.sort()
	var r = Runner.assert_eq(ids, [a, b], "A (suspendue) et B rendues à la 3D")
	if _fail(r): _teardown(); return r
	r = Runner.assert_true(focus.focus_suspended.is_empty() and not focus.is_active(), "plus rien de suspendu")
	_teardown()
	return r

## Fenêtre principale suspendue fermée : sa pile est oubliée, fermer B quitte.
func test_principale_suspendue_fermee() -> Variant:
	if _setup() != true: return "setup"
	var a := 66
	var b := 67
	for id in [a, b]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	focus.enter_focus(a)
	focus.enter_focus(b)
	focus.promote_to_focus(b)
	winstub.quads.erase(a)
	await focus.on_window_unmapped(a)
	var r = Runner.assert_true(focus.focus_suspended.is_empty(), "pile de A oubliée")
	if _fail(r): _teardown(); return r
	winstub.quads.erase(b)
	await focus.on_window_unmapped(b)
	r = Runner.assert_true(not focus.is_active(), "plus de pile : sortie du focus")
	_teardown()
	return r

## Sans changement de fenêtre principale, fermer la principale quitte le focus.
func test_fermer_la_principale_sans_historique_quitte() -> Variant:
	if _setup() != true: return "setup"
	var a := 62
	winstub.ensure_quad(a, "A", "app", Vector2(800, 600))
	focus.enter_focus(a)
	winstub.quads.erase(a)
	await focus.on_window_unmapped(a)
	var r = Runner.assert_true(not focus.is_active(), "plus de fenêtre : sortie du focus")
	_teardown()
	return r

## Super+F après un maximiser : la pile de A revient et B y retourne en
## fenêtre flottante ; un second Super+F quitte le focus.
func test_super_f_revient_au_focus_precedent() -> Variant:
	if _setup() != true: return "setup"
	var a := 68
	var b := 69
	for id in [a, b]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	focus.enter_focus(a)
	focus.enter_focus(b)
	focus.promote_to_focus(b)
	focus.leave_focus()
	var r = Runner.assert_true(focus.is_active(), "toujours en focus")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(focus.focus_stack, [a, b], "retour sur la pile de A, B au sommet")
	if _fail(r): _teardown(); return r
	r = Runner.assert_true(focus.focus_opened_during.has(b) and not focus.focus_maximized.has(b),
		"B redevient flottante, plus maximisée")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(winstub.released_frozen.size(), 0, "rien ne repart en 3D")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(focus.get_focus_window_id(), b, "B active")
	if _fail(r): _teardown(); return r
	focus.leave_focus()
	r = Runner.assert_true(not focus.is_active(), "second Super+F : sortie du focus")
	_teardown()
	return r

## Super+F après un maximiser : les fenêtres ouvertes par-dessus B suivent B
## dans la pile de A, dans leur ordre, la dernière reste active.
func test_super_f_ramene_aussi_les_fenetres_de_b() -> Variant:
	if _setup() != true: return "setup"
	var a := 70
	var b := 71
	var d := 72
	for id in [a, b, d]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	focus.enter_focus(a)
	focus.enter_focus(b)
	focus.promote_to_focus(b)
	focus.enter_focus(d)
	focus.leave_focus()
	var r = Runner.assert_eq(focus.focus_stack, [a, b, d], "B puis D au sommet de la pile de A")
	if _fail(r): _teardown(); return r
	r = Runner.assert_true(focus.focus_opened_during.has(b) and focus.focus_opened_during.has(d),
		"B et D flottantes")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(winstub.released_frozen.size(), 0, "rien ne repart en 3D")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(focus.get_focus_window_id(), d, "D reste active")
	_teardown()
	return r

## Une fenêtre remise dans la pile précédente a les boutons de sa barre, même
## si elle avait une barre sans boutons quand elle était principale inactive.
func test_fenetres_remises_ont_les_boutons() -> Variant:
	if _setup() != true: return "setup"
	var a := 73
	var b := 74
	var d := 75
	for id in [a, b, d]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	focus.enter_focus(a)
	focus.enter_focus(b)
	focus.promote_to_focus(b)
	focus.enter_focus(d)          # B inactive : barre de fenêtre principale, sans boutons
	focus.leave_focus()
	for id in [b, d]:
		var bar: Panel = focus.focus_title_bars.get(id)
		var r = Runner.assert_true(bar != null and bar.get_node_or_null("BtnClose") != null \
			and bar.get_node_or_null("BtnMaximize") != null, "fenêtre %d : boutons présents" % id)
		if _fail(r): _teardown(); return r
	_teardown()
	return true

## Bouton réduire : la fenêtre flottante quitte la pile (rendue à la 3D, pas
## fermée) et la principale redevient active.
func test_bouton_reduire_retire_de_la_pile() -> Variant:
	if _setup() != true: return "setup"
	var a := 76
	var b := 77
	for id in [a, b]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	focus.enter_focus(a)
	focus.enter_focus(b)
	var bar: Panel = focus.focus_title_bars.get(b)
	var r = Runner.assert_true(bar != null and bar.get_node_or_null("BtnMinimize") != null, "bouton réduire présent")
	if _fail(r): _teardown(); return r
	focus.remove_from_stack(b)
	r = Runner.assert_eq(focus.focus_stack, [a], "B retirée de la pile")
	if _fail(r): _teardown(); return r
	r = Runner.assert_true(winstub.quads.has(b) and winstub.released_frozen.size() == 1,
		"B rendue à la 3D, pas fermée")
	if _fail(r): _teardown(); return r
	r = Runner.assert_eq(focus.get_focus_window_id(), a, "A active")
	if _fail(r): _teardown(); return r
	focus.remove_from_stack(a)
	r = Runner.assert_eq(focus.focus_stack, [a], "la fenêtre principale n'a pas ce bouton")
	_teardown()
	return r

## Sortie du focus : une fenêtre déjà ouverte amenée dans la pile (lien
## ouvert dans Firefox depuis Obsidian) retrouve sa place ; une fenêtre
## ouverte pendant le focus s'empile devant la première.
func test_fenetre_amenee_retrouve_sa_place() -> Variant:
	if _setup() != true: return "setup"
	get_tree().root.add_child(winstub)
	var a := 78
	var f := 79
	var n := 80
	for id in [a, f, n]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	(winstub.quads[a] as Node3D).global_position = Vector3(0, 1, -2)
	(winstub.quads[f] as Node3D).global_position = Vector3(5, 1, 3)
	(winstub.quads[n] as Node3D).global_position = Vector3(-4, 1, 0)
	focus.enter_focus(a)
	focus.enter_focus(f)          # déjà ouverte, amenée par une activation
	focus.enter_focus(n, true)    # vient de s'ouvrir
	focus.exit_focus()
	var r = Runner.assert_eq((winstub.quads[f] as Node3D).global_position, Vector3(5, 1, 3),
		"Firefox retrouve sa place")
	if _fail(r): _teardown(); return r
	r = Runner.assert_true((winstub.quads[n] as Node3D).global_position.distance_to(Vector3(0, 1, -2)) < 0.5,
		"la nouvelle fenêtre est empilée devant la première")
	_teardown()
	return r

## Entrée en focus : la fenêtre est maximisée (état xdg, pas seulement la taille) ; à la sortie elle ne l'est plus,
## sauf si elle l'était déjà avant.
func test_entree_maximise_sortie_restaure() -> Variant:
	if _setup() != true: return "setup"
	var a := 81
	var b := 82
	for id in [a, b]:
		winstub.ensure_quad(id, "W%d" % id, "app", Vector2(800, 600))
	focus.enter_focus(a)
	var r = Runner.assert_eq(comp.maximized.get(a), true, "maximisée à l'entrée")
	if _fail(r): _teardown(); return r
	focus.exit_focus()
	await get_tree().process_frame
	r = Runner.assert_eq(comp.maximized.get(a), false, "plus maximisée à la sortie")
	if _fail(r): _teardown(); return r
	comp.maximized[b] = true
	focus.enter_focus(b)
	focus.exit_focus()
	await get_tree().process_frame
	r = Runner.assert_eq(comp.maximized.get(b), true, "déjà maximisée avant : le reste")
	_teardown()
	return r

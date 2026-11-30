# Godot DisplayServer `kms`

Patch : `kms-display-driver.patch` (sur Godot 4.7.2, `git apply`).
Build : `scons platform=linuxbsd kms=yes ...` (libseat, libdrm, libinput, libudev requis ; Vulkan obligatoire).
Lancement : `--display-driver kms` depuis un VT (session logind/seatd).

État (testé sur Radeon 780M + RX 7600M XT, RADV, 1920x1080@60, depuis un TTY) :
- libseat + surface Vulkan VK_EXT_acquire_drm_display / VK_KHR_display : OK, le jeu s'affiche et tourne.
- Entrées (kms_input) : libinput + xkbcommon, clavier/souris OK, tap-to-click, LED Verr. Maj/Num. Touches mortes/Compose via xkb_compose (table de la locale LC_ALL/LC_CTYPE/LANG), pas de tactile.
- Curseur : logiciel, côté jeu (Game/source/scripts/kms_cursor.gd), visible en MOUSE_MODE_VISIBLE. En mode focus, l'apparence posée par le client (wl_pointer.set_cursor) passe par l'overlay 2D de focus_mode.gd (pas de curseur matériel sous kms).
- Changement de VT : OK (Ctrl+Alt+Fn ; ~1 s d'écran noir au retour). Le GPU n'est pas rouvert, l'écran n'est jamais relâché côté Vulkan (vkReleaseDisplayEXT plante RADV), la swapchain est recréée (2 fois) au retour.
  Avec le clavier en K_OFF (libseat), Ctrl+C ne marche pas : sortir par le menu pause du jeu ou Ctrl+Alt+Fn.
- Multi-écran : voir « Écrans secondaires » plus bas. Branché dans install.sh (activé par défaut, --without-kms pour s'en passer ; build avec
  `kms=yes disable_path_overrides=no` pour lancer depuis les sources).

Choix de la sortie : par défaut la dalle interne (eDP/LVDS/DSI, supposée écran principal), sinon le premier connecteur connecté. Variable
`CYBERREALM_KMS_OUTPUT` (ex. `DP-1`, `eDP-2`) pour forcer une sortie ; en session, la mettre dans
`~/.config/cyberrealm/kms.env`. Le GPU est imposé par `device_supports_present` : seul le GPU
propriétaire de l'écran est éligible (machine hybride : sinon Godot choisit le dGPU et la swapchain
échoue en VK_ERROR_INITIALIZATION_FAILED, écran figé).

Fin de session : le wrapper `cyberrealm-kms-session` (généré par install.sh) ne fait plus `exec` : à la
sortie du jeu il appelle `loginctl terminate-session $XDG_SESSION_ID` pour ramener au gestionnaire de connexion.

Mode d'affichage : par défaut le plus grand mode de l'écran. `CYBERREALM_KMS_MODE=1920x1080` (ou `@60`)
le force ; si le mode n'existe pas, repli sur le meilleur (avertissement). Les fenêtres clientes du
compositeur embarqué ne sont pas rééchelonnées : sur un écran plus dense (ex. eDP 2560x1440 au lieu de
1920x1080 sous KDE) leur texte paraît plus flou.

Changement de mode à chaud : si le processus modifie `CYBERREALM_KMS_MODE` pendant la partie
(`OS.set_environment`, menu pause > Graphics > Display), `process_events` crée une nouvelle surface
display-plane pour ce mode sur le même écran, recrée la swapchain (le premier present fait le modeset),
prévient la fenêtre racine (rect_changed_callback) et recadre le pointeur. L'ancienne surface est libérée
2 s plus tard. Mode absent : rien ne change.
Garde-fou : de 1 s à 2,5 s après le changement, les presents en échec de l'écran sont comptés
(`surface_set_needs_resize`) ; au-delà de 30 (mode que l'écran n'affiche pas : il clignote à chaque frame),
retour au mode précédent (`revert_mode`), `CYBERREALM_KMS_MODE` remis à ce mode. Journal :
« KMS: N presents en échec après le changement de mode ».

Changement d'écran : seulement au démarrage (`CYBERREALM_KMS_OUTPUT`). Le changement à chaud a été tenté
(2026-11-29) puis retiré, car Mesa (wsi_display, 26.3) ne permet pas de revenir sur un écran déjà utilisé :
- aller vers un écran neuf pour Mesa marche (vkGetDrmDisplayEXT + nouvelle surface + nouvelle swapchain ;
  le refus de vkAcquireDrmDisplayEXT est bénin, Mesa n'accepte qu'une acquisition par fd) ;
- revenir sur un écran déjà utilisé fait échouer le commit atomique « test » de création de swapchain
  (VK_ERROR_INITIALIZATION_FAILED) : Mesa le garde « actif » (pas de modeset ; il ne le remet inactif que
  sur un present en échec) et, à la destruction de la swapchain, remet son CRTC à zéro mais garde son plan.
  Éteindre l'écran avant de le quitter puis le rallumer sur son ancien CRTC n'a pas suffi ; la cause exacte
  du refus n'a pas été trouvée (piste : trace noyau `echo 0x16 > /sys/module/drm/parameters/debug`). Après
  l'échec, l'état de Mesa reste faussé (même le retour de VT échoue) et le jeu finit par planter.
- ne jamais appeler vkReleaseDisplayEXT : Mesa y ferme le fd DRM passé à l'acquisition (celui de logind,
  partagé avec le DisplayServer) et libère le VkDisplayKHR importé.
L'écran affiché est publié dans `CYBERREALM_KMS_CURRENT_OUTPUT` pour le jeu.

Changement d'écran principal à chaud, 2e approche (2026-11-30, testée OK sur matériel : eDP-1 <-> DP-1) :
aucune swapchain n'est créée ni détruite. Si le jeu change `CYBERREALM_KMS_OUTPUT` (menu Display) vers un
écran secondaire branché du même GPU, `_switch_main_screen` échange la fenêtre principale et la fenêtre
secondaire de cet écran (créée parquée s'il n'en a pas) : `RenderingDevice::screen_swap` (swapchains) et
`RenderingContextDriver::window_swap_surfaces` (surfaces) — deux ajouts au moteur, dans le patch. Puis :
acquisition bloquante pour la fenêtre principale / non bloquante pour l'autre, écrans 0 et k échangés
(la fenêtre secondaire garde l'index k, qui désigne l'ancien écran du jeu), `CYBERREALM_KMS_MODE` réécrit
au mode déjà affiché (pas de modeset), pointeur recentré, rect_changed pour toutes les fenêtres. Côté jeu,
secondary_screens.gd renomme la fenêtre secondaire (réglages et output de capture de l'autre écran ;
outputs de capture gardés par nom). Autre GPU ou écran débranché : prochain démarrage, comme avant.
Hypothèse derrière cet essai : les échecs de la 1re tentative venaient de la destruction de swapchain
(et peut-être du « ping-pong » SURFACE_LOST corrigé ensuite), absentes ici.

Retour au greeter plasmalogin : le kwin_wayland du greeter (kwin 6.8.3) peut segfaulter au démarrage si la
souris bouge (InputRedirection::syncTabletWithMouse) — bug KDE, pas du driver. Le wrapper attend
`CYBERREALM_KMS_LOGOUT_DELAY` secondes (3 par défaut) avant `loginctl terminate-session`.

Disposition clavier : variables XKB_DEFAULT_* si présentes, sinon /etc/vconsole.conf (XKBLAYOUT, XKBVARIANT,
XKBMODEL, XKBOPTIONS, écrits par localectl), sinon "us". IMPORTANT : le jeu remappe unicode '<'/'>' vers la
touche ISO (KEY_LESS) ; avec un keymap Godot en "us" au lieu de "fr", Shift+';' et Shift+':' (AZERTY) donnent
'<'/'>' et la touche reste coincée côté client. Le keymap du driver doit donc suivre celui du système.

## Watchdog et changement de VT (opt-in)

- `kms_watchdog` : thread dédié qui surveille le battement de `process_events()`. S'il s'arrête plus de
  5 s (CYBERREALM_KMS_WATCHDOG_TIMEOUT) dans les 30 s qui suivent un retour de VT, il journalise
  (stderr + `~/.local/state/cyberrealm/kms-session.log`) puis `_exit(70)` : le noyau ferme les fds
  DRM et rend l'écran. `CYBERREALM_KMS_WATCHDOG=always` l'arme en permanence (10 s), `off` le désactive.
- Ctrl+Alt+F1..F12 : actif par défaut (`libseat_switch_session`) ; `CYBERREALM_KMS_VT_SWITCH=0` le désactive.
  Jamais transmis au jeu. À tester avec un accès ssh de secours : la libération effective de l'écran par
  `_exit` n'est PAS encore vérifiée sur matériel.

## Écrans secondaires

Les autres connecteurs connectés du GPU du jeu deviennent les écrans 1..N du DisplayServer (rangés par
nom, placés à droite de l'écran du jeu dans l'espace des écrans, mode : le plus grand puis la plus haute
fréquence, pas de changement à chaud). Liste publiée dans `CYBERREALM_KMS_SCREENS` (« eDP-1,DP-1 »,
dans l'ordre des index) ; `CYBERREALM_KMS_SECONDARY_SCREENS=0` les ignore (écrans d'un autre GPU compris).

Écrans d'un autre GPU (machine hybride : jeu sur l'iGPU qui porte l'eDP, DP-1 sur le dGPU ; 2026-11-30, testé OK
sur matériel : affichage, pointeur, mode, rotation, VT, rebranchement ; dGPU à ~4 W) : pas d'écran du DisplayServer ni de swapchain (une surface VK_KHR_display n'existe que
sur le GPU propriétaire de l'écran). Le driver garde ouvertes par libseat les autres cartes à connecteurs
(`_open_foreign_cards`, plan curseur coupé) et publie `CYBERREALM_KMS_FOREIGN_SCREENS`
(« DP-1=card1:37 » : connecteur branché, carte, fd — même processus) ; republiée sur HOTPLUG de ces cartes
et 1 s après un retour de VT. Le compositeur (compositors/ingame/kms_foreign_output.cpp) pilote l'écran en
DRM legacy sur ce fd : mode (`CYBERREALM_KMS_SCREEN_MODES` sinon plus grand / plus haute fréquence), deux
dumb buffers XRGB8888, SetCrtc puis page flips, sur un thread ; sans DRM master (VT inactif) les images
sont jetées et le premier envoi au retour refait le modeset. Côté jeu, secondary_screens.gd rend le même
contenu dans un SubViewport seul, relu à la fréquence de l'écran (`kms_foreign_present`), rotation faite
par le compositeur. Pas de changement d'écran du jeu vers un écran d'un autre GPU à chaud.

Branchement à chaud (2026-11-30) : moniteur udev (sous-système drm, `HOTPLUG=1` du GPU du jeu) ; 300 ms
après le dernier événement, `_rescan_screens` relit les connecteurs (`drmModeGetConnector`, sondage complet
puisque DRM master ; reporté hors session ou pendant un changement de mode, et refait 1 s après un retour
de VT).
- Écran nouveau : ajouté à la FIN de la liste (les index existants ne bougent pas), `probe_connector`
  (vkGetDrmDisplayEXT : Mesa relit ses modes), même chemin qu'au démarrage ensuite (« écran neuf pour Mesa »).
- Écran débranché (ou connecteur MST disparu) : il garde son index, `connected = false`, nom ajouté à
  `CYBERREALM_KMS_SCREENS_OFF`. Sa surface est mise en pause (`surface_is_paused`, drivers/vulkan) : ni
  acquisition ni present ni recréation de swapchain, l'écran saute ses frames. La fenêtre n'est pas détruite.
- Écran rebranché : `probe_connector` puis `refresh_mode` ; si le meilleur mode n'est plus celui de la surface
  (autre moniteur), nouvelle surface comme un changement de mode (retired_surface). Swapchain recréée, puis
  une 2e fois 700 ms plus tard (comme au retour de VT), rect_changed envoyé à la fenêtre.
- L'écran du jeu débranché : seulement un avertissement.
Le jeu relit `CYBERREALM_KMS_SCREENS`/`_OFF` chaque seconde (secondary_screens.gd). Testé sur matériel
(2026-11-30, DP-1 branché/débranché/rebranché en partie) : OK. Son output de capture « SCREEN-<nom> » est
alors créé avec des clients déjà connectés : le filtre de globals (screen_output_global_filter) doit le
reconnaître par wl_global_get_user_data (le wlr_output), car wl_global_create annonce le global aux clients
AVANT que wlroots remplisse output->global ; sinon global annoncé à tous puis bind refusé (« global wl_output
is unavailable », erreur fatale pour tous les clients : DMS, Firefox, Xwayland… et fin de session).

- `FEATURE_SUBWINDOWS` est annoncé ; le projet garde `embed_subwindows` (popups intégrés). Une `Window`
  avec `force_native = true`, `current_screen = n` (n >= 1) et une position centrée sur cet écran devient une
  fenêtre native plein écran sur l'écran n (une par écran ; l'écran 0 est refusé). Taille et position
  viennent de l'écran (rect_changed au show_window). Aucune entrée n'y est envoyée.
- Callbacks (entrées, événements, rect) par fenêtre : avant, un seul jeu de callbacks, qu'une 2e fenêtre
  aurait volé à la principale.
- Mesa n'accepte qu'un `vkAcquireDrmDisplayEXT` par fd : seul le premier écran est acquis, les suivants
  utilisent le même fd sans nouvelle acquisition (même mécanisme que « aller vers un écran neuf »).
- wsi_display n'offre que FIFO : un écran à 60 Hz freinerait un jeu à 165 Hz. Les surfaces secondaires
  acquièrent leurs images sans attendre (timeout 0, `surface_get_acquire_nonblocking`, drivers/vulkan) :
  sans image libre l'écran saute la frame (sémaphore rendu, `screen_prepare_for_drawing` échoue en silence).
- Une fenêtre secondaire supprimée par Godot est parquée (surface + swapchain gardées) et resservira au
  même écran : détruire sa swapchain remettrait le CRTC à zéro, et revenir ensuite sur l'écran échoue
  (voir « Changement d'écran »). Le jeu garde donc ses fenêtres secondaires ouvertes toute la partie.
- Retour de VT : toutes les swapchains sont recréées (2 fois, comme l'écran principal).
- Clignotement de l'eDP après un changement de mode avec DP-1 actif (2026-11-29, trace drm.debug=0x16) :
  Godot présente toutes les swapchains en un seul vkQueuePresentKHR. Le patch « retour de VT » marquait
  TOUTES les swapchains à recréer quand le résultat global valait VK_ERROR_SURFACE_LOST_KHR. Recréer une
  swapchain qui allait bien retire son framebuffer affiché (`Disabling [CRTC] because [FB] is removed`), son
  present suivant échoue (`requesting event but off`) ... et les deux écrans se relançaient l'un l'autre sans
  fin (modesets alternés eDP/DP-1, eDP sous tension/coupé en boucle). Seules les swapchains dont le résultat
  propre a échoué sont recréées ; « toutes » ne reste que si aucun écran n'a signalé d'échec. Écartés en
  chemin : pause des autres écrans, extinction du CRTC avant le changement, PSR, capture d'écran.

Résolution des écrans secondaires (2026-11-30) : `CYBERREALM_KMS_SCREEN_MODES`
(« DP-1=1920x1080@60.00,HDMI-A-1=2560x1440 » ; écran absent = plus grand mode), posée par le jeu
(secondary_screens.gd, réglage "mode" par écran, menu pause > Display) avant la création des fenêtres. Lue à
la création de la surface et au rebranchement (`set_mode`, repli sur le meilleur mode si absent), appliquée
à chaud quand elle change (`_check_screen_modes`) : nouvelle surface comme pour l'écran du jeu, swapchain
recréée 2 fois, rect_changed pour toutes les fenêtres secondaires (positions décalées). Même garde-fou que
l'écran du jeu (`_watch_screen_modes` : >= 30 presents en échec en 1,5 s -> `revert_mode`, la variable
n'est pas réécrite).

Côté jeu : `Game/source/scripts/windows/secondary_screens.gd` (fond d'écran = layer wlr background du
compositeur, + 1 à 4 fenêtres en miroir), réglé dans menu pause > Graphics > Display.
Orientation (paysage, portrait tourné à droite/gauche, retourné) : gérée côté jeu, wsi_display n'offrant que
la transformation identité. Le contenu est rendu droit dans un SubViewport à la taille logique puis affiché
tourné dans la fenêtre native ; dispositions, taille des fenêtres et capture restent dans le sens de lecture.
Partage d'écran : chaque écran secondaire a un output headless « SCREEN-<nom> » dans le compositeur,
annoncé au seul xdg-desktop-portal-wlr (filtre de globals) ; le sélecteur de capture propose
« SCREEN <nom> » (choix `screen:SCREEN-<nom>`), alimenté par relecture du viewport de sa fenêtre.

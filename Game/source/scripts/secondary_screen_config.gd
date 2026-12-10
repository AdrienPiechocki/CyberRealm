extends RefCounted
## Écrans secondaires de la session KMS : dispositions et choix des fenêtres
## affichées. Fonctions pures (testées dans tests/test_secondary_screen_config.gd) ;
## l'affichage est dans windows/secondary_screens.gd, l'interface dans
## ui/pause/page_system.gd.
##
## Réglage (settings.json, clé "secondary_screens"), par nom d'écran DRM :
##   {"DP-1": {"layout": "columns_2", "windows": [{"app_id": "mpv", "title": "…"}, …]}}
## Disposition libre ("custom") : en plus "rects": [[x, y, w, h], …], fractions de l'écran
## ([] : aucune fenêtre, fond d'écran seul). Le menu n'édite plus que celle-ci : un
## réglage prédéfini (anciennes versions) y est converti à l'ouverture (as_custom).
## Espacement : "gap": 4 (px de l'écran entre les fenêtres et au bord ; absent = MARGIN).
## Résolution : "mode": "1920x1080@60.00" (ou "1920x1080" ; absent = la plus grande),
## transmise au driver par CYBERREALM_KMS_SCREEN_MODES (modes_env).
## Une fenêtre est retrouvée par son app_id (et son titre s'il correspond
## encore) : elle revient d'elle-même quand l'app est relancée. Une fois trouvée,
## elle garde sa case tant qu'elle est ouverte, même si son titre change (rematch).

const SETTINGS_KEY := "secondary_screens"
const MARGIN := 4.0
## Bornes de l'espacement réglable dans le menu (px de l'écran).
const GAP_MIN := 0
const GAP_MAX := 64
## Disposition libre : nombre maximal de fenêtres, et pas de la grille
## d'aimantation (fraction de l'écran).
const MAX_CUSTOM_WINDOWS := 6
const GRID_STEP := 0.05

## Dispositions, dans l'ordre du menu. count = nombre de fenêtres (-1 : libre,
## autant que de rectangles dans le réglage).
const LAYOUTS := [
	{"id": "wallpaper", "label": "Wallpaper only", "count": 0},
	{"id": "single", "label": "1 window", "count": 1},
	{"id": "columns_2", "label": "2 windows side by side", "count": 2},
	{"id": "rows_2", "label": "2 windows stacked", "count": 2},
	{"id": "pip_2", "label": "2 windows: 1 full + 1 small corner", "count": 2},
	{"id": "main_left_3", "label": "3 windows: 1 large left + 2", "count": 3},
	{"id": "main_right_3", "label": "3 windows: 2 + 1 large right", "count": 3},
	{"id": "main_top_3", "label": "3 windows: 1 large top + 2", "count": 3},
	{"id": "columns_3", "label": "3 windows side by side", "count": 3},
	{"id": "rows_3", "label": "3 windows stacked", "count": 3},
	{"id": "main_left_4", "label": "4 windows: 1 large left + 3", "count": 4},
	{"id": "grid_4", "label": "4 windows (2x2 grid)", "count": 4},
	{"id": "custom", "label": "Custom (place the windows yourself)", "count": -1},
]
const DEFAULT_LAYOUT := "wallpaper"

## Orientation de l'écran : rotation physique de l'écran, en degrés dans le sens
## horaire (comme l'écran qu'on tourne de la main). Le contenu est tourné en sens
## inverse pour rester droit.
const ORIENTATIONS := [
	{"degrees": 0, "label": "Landscape"},
	{"degrees": 90, "label": "Portrait (screen turned right)"},
	{"degrees": 270, "label": "Portrait (screen turned left)"},
	{"degrees": 180, "label": "Landscape (upside down)"},
]

static func is_orientation(degrees: int) -> bool:
	for o in ORIENTATIONS:
		if o["degrees"] == degrees:
			return true
	return false

# ── Disposition des écrans ─────────────────────────────────────────────
# Espace commun en pixels logiques (contenu droit, orientation comprise) : l'écran
# du jeu en (0, 0), chaque écran secondaire à sa « position ». Le pointeur passe
# d'un écran à l'autre par les bords qui se touchent (secondary_pointer.gd).

## Distance (px) sous laquelle un écran glissé s'aimante au bord d'un autre.
const ARRANGE_SNAP := 48.0
## Grille de la disposition (px logiques) : 1920×1080 = 16×9 cases, 2560×1440 = 64×36 demi-cases.
const ARRANGE_GRID := 120.0

## Rectangles des écrans : {nom: Rect2}, "" pour l'écran du jeu. `sizes` : {nom:
## taille logique} des écrans secondaires, dans l'ordre. Sans position enregistrée,
## un écran est posé à droite du précédent, en haut. Les écrans sont toujours collés :
## un écran qui ne touche aucun de ceux déjà placés (réglage ancien, voisin déplacé,
## résolution changée) ou en chevauche un est recollé au plus près (attach_screen).
static func screen_rects(game_size: Vector2, sizes: Dictionary, all: Dictionary) -> Dictionary:
	var out := {"": Rect2(Vector2.ZERO, game_size)}
	var right := game_size.x
	for name in sizes:
		var pos = position_of(all.get(name, {}) if all.get(name) is Dictionary else {})
		if pos == null:
			pos = Vector2(right, 0)
		var r := Rect2(pos, sizes[name])
		var placed: Array = out.values()
		if not _touches_any(r, placed) or _overlaps_any(r, placed):
			r.position = attach_screen(r, placed)
		out[name] = r
		right = maxf(right, r.end.x)
	return out

## Longueur minimale (px) du bord partagé entre deux écrans collés : de quoi y
## faire passer la souris sans viser au pixel.
const MIN_SHARED_EDGE := 120.0

## Les deux écrans se touchent-ils par un bord (sur une longueur > 0) ?
static func touching(a: Rect2, b: Rect2) -> bool:
	var vshare := minf(a.end.y, b.end.y) - maxf(a.position.y, b.position.y)
	var hshare := minf(a.end.x, b.end.x) - maxf(a.position.x, b.position.x)
	if vshare > 0.5 and (absf(a.end.x - b.position.x) < 0.5 or absf(b.end.x - a.position.x) < 0.5):
		return true
	return hshare > 0.5 and (absf(a.end.y - b.position.y) < 0.5 or absf(b.end.y - a.position.y) < 0.5)

static func _touches_any(r: Rect2, others: Array) -> bool:
	for o: Rect2 in others:
		if touching(r, o):
			return true
	return false

static func _overlaps_any(r: Rect2, others: Array) -> bool:
	for o: Rect2 in others:
		if r.intersection(o).get_area() > 0.5:
			return true
	return false

## Position la plus proche de `r` où il est collé à l'un des écrans `others` (bord
## partagé d'au moins MIN_SHARED_EDGE, ou toute la longueur du plus court) sans en
## chevaucher aucun. Le long du bord choisi : aligné sur un bord du voisin s'il est
## à moins de `snap` px, sinon sur la grille. Aucune place libre : position inchangée.
static func attach_screen(r: Rect2, others: Array, snap: float = ARRANGE_SNAP, grid: float = ARRANGE_GRID) -> Vector2:
	var best := r.position
	var best_d := INF
	for o: Rect2 in others:
		for side in 4:
			var horizontal := side < 2 # 0 : à droite de o, 1 : à gauche ; 2 : dessous, 3 : dessus
			var fixed: float
			if side == 0:
				fixed = o.end.x
			elif side == 1:
				fixed = o.position.x - r.size.x
			elif side == 2:
				fixed = o.end.y
			else:
				fixed = o.position.y - r.size.y
			# Coordonnée libre, le long du bord de o.
			var want := r.position.y if horizontal else r.position.x
			var o_lo := o.position.y if horizontal else o.position.x
			var o_len := o.size.y if horizontal else o.size.x
			var r_len := r.size.y if horizontal else r.size.x
			var shared := minf(MIN_SHARED_EDGE, minf(o_len, r_len))
			var lo := o_lo - r_len + shared
			var hi := o_lo + o_len - shared
			var free := snappedf(want, grid) if grid > 0.0 else want
			for edge in [o_lo, o_lo + o_len - r_len]: # alignés en haut / en bas (à gauche / à droite)
				if absf(edge - want) < snap:
					free = edge
			free = clampf(free, lo, hi)
			var cand := Vector2(fixed, free) if horizontal else Vector2(free, fixed)
			var cr := Rect2(cand, r.size)
			if _overlaps_any(cr, others):
				continue
			var d := cand.distance_squared_to(r.position)
			if d < best_d:
				best_d = d
				best = cand
	return Vector2(roundf(best.x), roundf(best.y))

## Écrans reliés à celui du jeu ("") de proche en proche par des bords partagés,
## sans `exclude` : ceux contre lesquels un écran déplacé peut se coller.
static func connected_screens(rects: Dictionary, exclude: String = "") -> Array:
	var seen := {"": true}
	var todo := [""]
	while not todo.is_empty():
		var cur: String = todo.pop_back()
		for n in rects:
			if n == exclude or seen.has(n):
				continue
			if touching(rects[cur], rects[n]):
				seen[n] = true
				todo.append(n)
	return seen.keys()

## Écran qui contient le point `p` (espace commun) : son nom, "" pour celui du
## jeu, null pour aucun.
static func screen_at(rects: Dictionary, p: Vector2):
	for name in rects:
		if (rects[name] as Rect2).has_point(p):
			return name
	return null

## Zone où l'image d'une fenêtre est affichée dans sa case : `img` (taille de
## l'image) réduite au ratio, centrée (TextureRect STRETCH_KEEP_ASPECT_CENTERED).
static func displayed_rect(cell: Rect2, img: Vector2) -> Rect2:
	if img.x <= 0.0 or img.y <= 0.0:
		return cell
	var k := minf(cell.size.x / img.x, cell.size.y / img.y)
	var sz := img * k
	return Rect2(cell.position + (cell.size - sz) / 2.0, sz)

## Rectangle normalisé (contenu droit) après une rotation physique de l'écran de
## `degrees` (sens horaire, multiple de 90) : il reste au même endroit de la dalle.
## Écran tourné à droite : ce qui était à gauche passe en haut.
static func rotate_rect(r: Rect2, degrees: int) -> Rect2:
	match posmod(degrees, 360):
		90:
			return Rect2(1.0 - r.end.y, r.position.x, r.size.y, r.size.x)
		180:
			return Rect2(1.0 - r.end.x, 1.0 - r.end.y, r.size.x, r.size.y)
		270:
			return Rect2(r.position.y, 1.0 - r.end.x, r.size.y, r.size.x)
	return r

## Rectangles d'une disposition quand l'orientation passe de `from` à `to` degrés.
static func reorient_rects(rects: Array, from: int, to: int) -> Array:
	var out := []
	for r: Rect2 in rects:
		out.append(clamp_rect(rotate_rect(r, to - from)))
	return out

## Côté où se trouve le bas d'origine de la dalle (pied, logo) une fois l'écran
## tourné : SIDE_BOTTOM, SIDE_LEFT (tourné à droite), SIDE_TOP, SIDE_RIGHT.
static func native_bottom_side(degrees: int) -> Side:
	match posmod(degrees, 360):
		90:
			return SIDE_LEFT
		180:
			return SIDE_TOP
		270:
			return SIDE_RIGHT
	return SIDE_BOTTOM

## Taille logique (contenu droit) d'un écran de taille physique `size`.
static func oriented_size(size: Vector2i, degrees: int) -> Vector2i:
	return Vector2i(size.y, size.x) if degrees == 90 or degrees == 270 else size

## Placement du contenu (taille logique) dans l'écran physique : {rotation
## (radians, pour CanvasItem.rotation), position (coin haut-gauche du contenu,
## en pixels physiques)}. Écran tourné à droite : son ancien bord gauche est en
## haut, le haut du contenu va donc sur le bord gauche physique.
static func orientation_transform(physical: Vector2, degrees: int) -> Dictionary:
	match degrees:
		90:
			return {"rotation": -PI / 2.0, "position": Vector2(0, physical.y)}
		270:
			return {"rotation": PI / 2.0, "position": Vector2(physical.x, 0)}
		180:
			return {"rotation": PI, "position": physical}
	return {"rotation": 0.0, "position": Vector2.ZERO}

static func layout_count(layout: String) -> int:
	for l in LAYOUTS:
		if l["id"] == layout:
			return l["count"]
	return 0

static func is_layout(layout: String) -> bool:
	for l in LAYOUTS:
		if l["id"] == layout:
			return true
	return false

## Réglage d'un écran, normalisé : {layout, windows, rects} ; windows a autant
## d'entrées que de cases ({} = case vide) ; rects (disposition libre seulement) :
## [Rect2 normalisés 0..1], dans l'ordre d'empilement (le dernier dessus).
static func screen_setting(all: Dictionary, screen: String) -> Dictionary:
	var raw = all.get(screen, {})
	if not raw is Dictionary:
		raw = {}
	var layout := String(raw.get("layout", DEFAULT_LAYOUT))
	if not is_layout(layout):
		layout = DEFAULT_LAYOUT
	var rects := []
	if layout == "custom":
		var src_rects = raw.get("rects", null)
		if src_rects is Array:
			for r in src_rects:
				if rects.size() >= MAX_CUSTOM_WINDOWS:
					break
				if r is Array and r.size() == 4:
					rects.append(clamp_rect(Rect2(float(r[0]), float(r[1]), float(r[2]), float(r[3]))))
		else:
			# Sans rectangles (ni liste vide explicite) : plein écran.
			rects = [Rect2(0, 0, 1, 1)]
	var count := rects.size() if layout == "custom" else layout_count(layout)
	var src = raw.get("windows", [])
	if not src is Array:
		src = []
	var wins := []
	for i in count:
		var w = src[i] if i < src.size() else {}
		if w is Dictionary and String(w.get("app_id", "")) != "":
			wins.append({"app_id": String(w["app_id"]), "title": String(w.get("title", ""))})
		else:
			wins.append({})
	var orientation := int(raw.get("orientation", 0))
	if not is_orientation(orientation):
		orientation = 0
	var mode := String(raw.get("mode", "")).strip_edges()
	if not is_mode(mode):
		mode = ""
	return {"layout": layout, "windows": wins, "rects": rects, "orientation": orientation, "mode": mode,
		"gap": gap_of(raw), "position": position_of(raw)}

## Position de l'écran dans la disposition des écrans (px logiques, l'écran du jeu
## en haut à gauche à (0, 0)) ; null si jamais placé (placement par défaut).
static func position_of(raw: Dictionary):
	var v = raw.get("position", null)
	if v is Array and v.size() == 2 and (v[0] is int or v[0] is float) and (v[1] is int or v[1] is float):
		return Vector2(roundf(float(v[0])), roundf(float(v[1])))
	return null

## Espacement d'un réglage brut, borné ; MARGIN si absent ou illisible.
static func gap_of(raw: Dictionary) -> int:
	var v = raw.get("gap", MARGIN)
	if not (v is int or v is float):
		return int(MARGIN)
	return clampi(int(round(float(v))), GAP_MIN, GAP_MAX)

## Vrai pour "WxH" ou "WxH@Hz" (mode d'écran).
static func is_mode(mode: String) -> bool:
	var parts := mode.split("@")
	var wh := parts[0].split("x")
	if parts.size() > 2 or wh.size() != 2 or not wh[0].is_valid_int() or not wh[1].is_valid_int():
		return false
	if int(wh[0]) <= 0 or int(wh[1]) <= 0:
		return false
	return parts.size() == 1 or (parts[1].is_valid_float() and float(parts[1]) > 0.0)

## Valeur de CYBERREALM_KMS_SCREEN_MODES : « DP-1=1920x1080@60.00,HDMI-A-1=2560x1440 »,
## écrans à résolution choisie seulement, triés par nom.
static func modes_env(all: Dictionary) -> String:
	var names: Array = all.keys()
	names.sort()
	var out := PackedStringArray()
	for screen in names:
		var mode: String = screen_setting(all, screen)["mode"]
		if mode != "":
			out.append("%s=%s" % [screen, mode])
	return ",".join(out)

## Rectangles normalisés (0..1) pour settings.json : [[x, y, w, h], …].
static func rects_to_json(rects: Array) -> Array:
	var out := []
	for r: Rect2 in rects:
		out.append([snappedf(r.position.x, 0.0001), snappedf(r.position.y, 0.0001),
			snappedf(r.size.x, 0.0001), snappedf(r.size.y, 0.0001)])
	return out

## Cases d'un réglage dans un écran de taille `size`, en pixels. `margin` < 0 :
## l'espacement du réglage ("gap").
static func setting_cells(setting: Dictionary, size: Vector2, margin: float = -1.0) -> Array:
	if margin < 0.0:
		margin = float(setting.get("gap", MARGIN))
	if setting.get("layout", "") != "custom":
		return layout_cells(String(setting.get("layout", DEFAULT_LAYOUT)), size, margin)
	var cells := []
	for r: Rect2 in setting.get("rects", []):
		var px := Rect2(r.position * size, r.size * size).grow(-margin / 2.0)
		cells.append(Rect2(px.position.round(), px.size.round()))
	return cells

## Rectangles normalisés d'une disposition prédéfinie (point de départ de la
## disposition libre).
static func preset_rects(layout: String) -> Array:
	var out := []
	for c: Rect2 in layout_cells(layout, Vector2.ONE, 0.0):
		out.append(c)
	return out

## Réglage normalisé en disposition libre : une disposition prédéfinie devient
## ses rectangles (fond d'écran seul : aucun), fenêtres gardées case par case.
static func as_custom(setting: Dictionary) -> Dictionary:
	var out := setting.duplicate(true)
	if out["layout"] != "custom":
		out["rects"] = preset_rects(out["layout"])
		out["layout"] = "custom"
	return out

## Coins d'un rectangle, pour resize_corner : haut-gauche, haut-droit, bas-droit, bas-gauche.
enum Corner { TOP_LEFT, TOP_RIGHT, BOTTOM_RIGHT, BOTTOM_LEFT }

## Rectangle normalisé dont le coin `corner` est amené en `p` (aimanté sur la
## grille, dans l'écran), le coin opposé restant fixe ; au moins une case de grille.
static func resize_corner(r: Rect2, corner: int, p: Vector2, step: float = GRID_STEP) -> Rect2:
	var x := snappedf(clampf(p.x, 0.0, 1.0), step)
	var y := snappedf(clampf(p.y, 0.0, 1.0), step)
	var left := r.position.x
	var top := r.position.y
	var right := r.end.x
	var bottom := r.end.y
	if corner == Corner.TOP_LEFT or corner == Corner.BOTTOM_LEFT:
		left = minf(x, right - step)
	else:
		right = maxf(x, left + step)
	if corner == Corner.TOP_LEFT or corner == Corner.TOP_RIGHT:
		top = minf(y, bottom - step)
	else:
		bottom = maxf(y, top + step)
	return Rect2(left, top, right - left, bottom - top)

## Rectangle normalisé aimanté sur la grille, dans l'écran, au moins une case de grille.
static func snap_rect(r: Rect2, step: float = GRID_STEP) -> Rect2:
	var pos := Vector2(snappedf(r.position.x, step), snappedf(r.position.y, step))
	var size := Vector2(maxf(snappedf(r.size.x, step), step), maxf(snappedf(r.size.y, step), step))
	return clamp_rect(Rect2(pos, size), step)

## Rectangle normalisé ramené dans l'écran (taille d'abord, puis position).
static func clamp_rect(r: Rect2, min_size: float = GRID_STEP) -> Rect2:
	var size := Vector2(clampf(r.size.x, min_size, 1.0), clampf(r.size.y, min_size, 1.0))
	var pos := Vector2(clampf(r.position.x, 0.0, 1.0 - size.x), clampf(r.position.y, 0.0, 1.0 - size.y))
	return Rect2(pos, size)

## Cases de la disposition dans un écran de taille `size`, en pixels.
static func layout_cells(layout: String, size: Vector2, margin: float = MARGIN) -> Array:
	var inner := Rect2(Vector2(margin, margin), size - Vector2(margin, margin) * 2.0)
	var cells := []
	match layout:
		"single":
			cells = [inner]
		"columns_2":
			cells = _split(inner, 2, 1, margin)
		"rows_2":
			cells = _split(inner, 1, 2, margin)
		"columns_3":
			cells = _split(inner, 3, 1, margin)
		"rows_3":
			cells = _split(inner, 1, 3, margin)
		"grid_4":
			cells = _split(inner, 2, 2, margin)
		"pip_2":
			# Plein écran + une vignette d'un quart en bas à droite, par-dessus.
			var small := inner.size / 3.0
			cells = [inner, Rect2(inner.end - small, small)]
		"main_left_3", "main_left_4":
			# Grande case à gauche (2/3 de la largeur), les autres empilées à droite.
			var parts := _main_split(inner, margin, true)
			cells = [parts[0]] + _split(parts[1], 1, 2 if layout == "main_left_3" else 3, margin)
		"main_right_3":
			var parts := _main_split(inner, margin, false)
			cells = [parts[0]] + _split(parts[1], 1, 2, margin)
		"main_top_3":
			# Grande case en haut (2/3 de la hauteur), deux côte à côte en bas.
			var big_h := (inner.size.y - margin) * 2.0 / 3.0
			var big := Rect2(inner.position, Vector2(inner.size.x, big_h))
			var bottom := Rect2(Vector2(inner.position.x, inner.position.y + big_h + margin),
				Vector2(inner.size.x, inner.size.y - big_h - margin))
			cells = [big] + _split(bottom, 2, 1, margin)
	return cells

# [grande case (2/3 de la largeur), reste], la grande à gauche ou à droite.
static func _main_split(inner: Rect2, margin: float, big_left: bool) -> Array:
	var big_w := (inner.size.x - margin) * 2.0 / 3.0
	var rest_w := inner.size.x - big_w - margin
	if big_left:
		return [Rect2(inner.position, Vector2(big_w, inner.size.y)),
			Rect2(Vector2(inner.position.x + big_w + margin, inner.position.y), Vector2(rest_w, inner.size.y))]
	return [Rect2(Vector2(inner.position.x + rest_w + margin, inner.position.y), Vector2(big_w, inner.size.y)),
		Rect2(inner.position, Vector2(rest_w, inner.size.y))]

static func _split(area: Rect2, cols: int, rows: int, margin: float) -> Array:
	var w := (area.size.x - margin * (cols - 1)) / cols
	var h := (area.size.y - margin * (rows - 1)) / rows
	var out := []
	for r in rows:
		for c in cols:
			out.append(Rect2(area.position + Vector2(c * (w + margin), r * (h + margin)), Vector2(w, h)))
	return out

## Fenêtre ouverte de chaque case : id, -1 si aucune. `open` : [{id, app_id, title}],
## dans l'ordre d'ouverture. Par priorité : la fenêtre verrouillée sur la case
## (`locked`, un id par case), les correspondances exactes (app_id + titre), la
## fenêtre qui y était déjà (`previous`), puis app_id seul ; une fenêtre ne sert
## qu'une fois.
static func match_windows(slots: Array, open: Array, locked: Array = [], previous: Array = []) -> Array:
	var result := []
	result.resize(slots.size())
	result.fill(-1)
	var used := {}
	for step in ["locked", "exact", "previous", "app_id"]:
		for i in slots.size():
			var s = slots[i]
			if result[i] != -1 or not s is Dictionary or String(s.get("app_id", "")) == "":
				continue
			for w in open:
				if used.has(w["id"]) or w["app_id"] != s["app_id"]:
					continue
				if step == "exact" and w["title"] != s.get("title", ""):
					continue
				if step == "locked" and (i >= locked.size() or locked[i] != w["id"]):
					continue
				if step == "previous" and (i >= previous.size() or previous[i] != w["id"]):
					continue
				result[i] = w["id"]
				used[w["id"]] = true
				break
	return result

## Nouvelle correspondance d'un écran, à partir de la précédente (`state`, {} au
## départ). Renvoie {slots, ids (comme match_windows), locked}. Une case est
## verrouillée sur sa fenêtre dès que le titre a correspondu : changer d'onglet,
## dans elle ou dans une autre fenêtre de la même app, ne change plus rien. Une
## fenêtre prise faute de mieux (même app, autre titre) laisse la place quand la
## bonne apparaît. Une case dont le réglage a changé repart de zéro.
static func rematch(state: Dictionary, slots: Array, open: Array) -> Dictionary:
	var old_slots: Array = state.get("slots", [])
	var locked := _unchanged_slots(state.get("locked", []), old_slots, slots)
	var ids := match_windows(slots, open, locked,
		_unchanged_slots(state.get("ids", []), old_slots, slots))
	var titles := {}
	for w in open:
		titles[w["id"]] = w["title"]
	var new_locked := []
	for i in slots.size():
		var id: int = ids[i]
		var keep: bool = id != -1 and (locked[i] == id or titles[id] == slots[i].get("title", ""))
		new_locked.append(id if keep else -1)
	return {"slots": slots.duplicate(true), "ids": ids, "locked": new_locked}

# Les ids des cases dont le réglage n'a pas changé, -1 pour les autres.
static func _unchanged_slots(ids: Array, old_slots: Array, slots: Array) -> Array:
	var out := []
	for i in slots.size():
		var same: bool = i < ids.size() and i < old_slots.size() and old_slots[i] == slots[i]
		out.append(ids[i] if same else -1)
	return out

## Réglages après « mettre cette fenêtre sur un écran secondaire » (bind
## send_to_screen) : `win` ({app_id, title}) dans la case `slot` de `screen`.
## Elle quitte les cases où elle est affichée ailleurs (`shown_at` : [[écran,
## case], …], résolu par secondary_screens.gd) et celles qui la désignent
## exactement (même app_id et titre) : une fenêtre est déplacée, pas dupliquée.
## Si la fenêtre occupe déjà la case visée, on bascule : elle est retirée de
## l'écran secondaire et rien n'est réassigné (voir is_assigned_at).
## Un écran sans case (fond d'écran seul) reçoit une case plein écran. Le reste du réglage
## (disposition, cases au-delà de la disposition, rectangles) est gardé.
static func assign_window(all: Dictionary, screen: String, slot: int, win: Dictionary, shown_at: Array = []) -> Dictionary:
	var out := all.duplicate(true)
	var entry := {"app_id": String(win.get("app_id", "")), "title": String(win.get("title", ""))}
	var toggle_off := is_assigned_at(all, screen, slot, win, shown_at)
	for scr_name in out.keys():
		var raw = out[scr_name]
		if not raw is Dictionary or not raw.get("windows") is Array:
			continue
		var wins: Array = raw["windows"]
		for i in wins.size():
			var w = wins[i]
			var exact: bool = w is Dictionary and String(w.get("app_id", "")) == entry["app_id"] \
				and String(w.get("title", "")) == entry["title"]
			if exact or [scr_name, i] in shown_at:
				wins[i] = {}
	if toggle_off:
		return out
	var raw = out.get(screen, {})
	if not raw is Dictionary:
		raw = {}
	var setting := screen_setting(out, screen)
	if setting["windows"].is_empty():
		raw["layout"] = "custom"
		raw["rects"] = [[0.0, 0.0, 1.0, 1.0]]
		setting = screen_setting({screen: raw}, screen)
	slot = clampi(slot, 0, maxi(setting["windows"].size() - 1, 0))
	var wins: Array = raw.get("windows", []) if raw.get("windows") is Array else []
	while wins.size() <= slot:
		wins.append({})
	wins[slot] = entry
	raw["windows"] = wins
	out[screen] = raw
	return out

## Vrai si `win` est déjà affichée dans la case `slot` de `screen`.
static func is_assigned_at(all: Dictionary, screen: String, slot: int, win: Dictionary, shown_at: Array = []) -> bool:
	if [screen, slot] in shown_at:
		return true
	var raw = all.get(screen)
	if not raw is Dictionary or not raw.get("windows") is Array:
		return false
	var wins: Array = raw["windows"]
	if slot < 0 or slot >= wins.size() or not wins[slot] is Dictionary:
		return false
	return String(wins[slot].get("app_id", "")) == String(win.get("app_id", "")) \
		and String(wins[slot].get("title", "")) == String(win.get("title", ""))

## Taille à demander à une fenêtre pour une case : la case elle-même, ou, si le
## client a une taille minimale plus grande (Discord : ~940 px de large), la case
## agrandie au même ratio jusqu'à respecter ce minimum ; l'image est alors réduite
## et remplit toujours exactement la case.
static func request_size(cell: Vector2i, min_size: Vector2i) -> Vector2i:
	if cell.x <= 0 or cell.y <= 0:
		return cell
	var k := maxf(1.0, maxf(float(min_size.x) / cell.x, float(min_size.y) / cell.y))
	return Vector2i(ceili(cell.x * k), ceili(cell.y * k))

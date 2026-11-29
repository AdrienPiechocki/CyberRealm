extends RefCounted
## Écrans secondaires de la session KMS : dispositions et choix des fenêtres
## affichées. Fonctions pures (testées dans tests/test_secondary_screen_config.gd) ;
## l'affichage est dans windows/secondary_screens.gd, l'interface dans
## ui/pause/page_system.gd.
##
## Réglage (settings.json, clé "secondary_screens"), par nom d'écran DRM :
##   {"DP-1": {"layout": "columns_2", "windows": [{"app_id": "mpv", "title": "…"}, …]}}
## Une fenêtre est retrouvée par son app_id (et son titre s'il correspond
## encore) : elle revient d'elle-même quand l'app est relancée.

const SETTINGS_KEY := "secondary_screens"
const MARGIN := 4.0

## Dispositions, dans l'ordre du menu. count = nombre de fenêtres.
const LAYOUTS := [
	{"id": "wallpaper", "label": "Wallpaper only", "count": 0},
	{"id": "single", "label": "1 window", "count": 1},
	{"id": "columns_2", "label": "2 windows side by side", "count": 2},
	{"id": "rows_2", "label": "2 windows stacked", "count": 2},
	{"id": "main_left_3", "label": "3 windows: 1 large + 2", "count": 3},
	{"id": "columns_3", "label": "3 windows side by side", "count": 3},
	{"id": "grid_4", "label": "4 windows (2x2 grid)", "count": 4},
]
const DEFAULT_LAYOUT := "wallpaper"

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

## Réglage d'un écran, normalisé : {layout, windows} avec exactement
## layout_count(layout) entrées ({} = case vide).
static func screen_setting(all: Dictionary, screen: String) -> Dictionary:
	var raw = all.get(screen, {})
	if not raw is Dictionary:
		raw = {}
	var layout := String(raw.get("layout", DEFAULT_LAYOUT))
	if not is_layout(layout):
		layout = DEFAULT_LAYOUT
	var src = raw.get("windows", [])
	if not src is Array:
		src = []
	var wins := []
	for i in layout_count(layout):
		var w = src[i] if i < src.size() else {}
		if w is Dictionary and String(w.get("app_id", "")) != "":
			wins.append({"app_id": String(w["app_id"]), "title": String(w.get("title", ""))})
		else:
			wins.append({})
	return {"layout": layout, "windows": wins}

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
		"grid_4":
			cells = _split(inner, 2, 2, margin)
		"main_left_3":
			# Grande case à gauche (2/3 de la largeur), deux empilées à droite.
			var big_w := (inner.size.x - margin) * 2.0 / 3.0
			var big := Rect2(inner.position, Vector2(big_w, inner.size.y))
			var right := Rect2(Vector2(inner.position.x + big_w + margin, inner.position.y),
				Vector2(inner.size.x - big_w - margin, inner.size.y))
			cells = [big] + _split(right, 1, 2, margin)
	return cells

static func _split(area: Rect2, cols: int, rows: int, margin: float) -> Array:
	var w := (area.size.x - margin * (cols - 1)) / cols
	var h := (area.size.y - margin * (rows - 1)) / rows
	var out := []
	for r in rows:
		for c in cols:
			out.append(Rect2(area.position + Vector2(c * (w + margin), r * (h + margin)), Vector2(w, h)))
	return out

## Fenêtre ouverte de chaque case : id, -1 si aucune. `open` : [{id, app_id, title}],
## dans l'ordre d'ouverture. D'abord les correspondances exactes (app_id + titre),
## puis par app_id seul ; une fenêtre ne sert qu'une fois.
static func match_windows(slots: Array, open: Array) -> Array:
	var result := []
	result.resize(slots.size())
	result.fill(-1)
	var used := {}
	for exact in [true, false]:
		for i in slots.size():
			var s = slots[i]
			if result[i] != -1 or not s is Dictionary or String(s.get("app_id", "")) == "":
				continue
			for w in open:
				if used.has(w["id"]) or w["app_id"] != s["app_id"]:
					continue
				if exact and w["title"] != s.get("title", ""):
					continue
				result[i] = w["id"]
				used[w["id"]] = true
				break
	return result

## Taille à demander à une fenêtre pour une case : la case elle-même, ou, si le
## client a une taille minimale plus grande (Discord : ~940 px de large), la case
## agrandie au même ratio jusqu'à respecter ce minimum ; l'image est alors réduite
## et remplit toujours exactement la case.
static func request_size(cell: Vector2i, min_size: Vector2i) -> Vector2i:
	if cell.x <= 0 or cell.y <= 0:
		return cell
	var k := maxf(1.0, maxf(float(min_size.x) / cell.x, float(min_size.y) / cell.y))
	return Vector2i(ceili(cell.x * k), ceili(cell.y * k))

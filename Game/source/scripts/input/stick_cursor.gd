## Stick gauche de la manette en curseur (mode focus, mode Tab, annotation).
##
## Zone morte : get_joy_axis renvoie la valeur brute, et un stick au repos (ou la
## manette virtuelle de Steam) ne retombe pas toujours pile à zéro. Sans elle, le
## curseur était recalé chaque frame (warp) à 1 px du bord, et la souris ne pouvait
## plus toucher le bord de l'écran pour passer sur un écran secondaire.

const DEADZONE := 0.2

## Direction du stick gauche (longueur 0..1, zone morte retranchée), ZERO au repos.
static func vector() -> Vector2:
	var raw := Vector2(Input.get_joy_axis(0, JOY_AXIS_LEFT_X), Input.get_joy_axis(0, JOY_AXIS_LEFT_Y))
	var mag := raw.length()
	if mag <= DEADZONE:
		return Vector2.ZERO
	return raw / mag * clampf((mag - DEADZONE) / (1.0 - DEADZONE), 0.0, 1.0)

## Position bornée à la zone visible du viewport, bords compris (le pointeur doit
## pouvoir les toucher : passage vers les écrans secondaires).
static func clamp_to_view(p: Vector2, view_size: Vector2) -> Vector2:
	return p.clamp(Vector2.ZERO, view_size - Vector2.ONE)

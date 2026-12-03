extends Node
## Classification opaque / translucide des fenêtres (windows_3d/alpha.gd).

const Runner = preload("res://tests/runner.gd")
const Alpha = preload("res://scripts/windows/windows_3d/alpha.gd")
const Windows3D = preload("res://scripts/windows/windows_3d.gd")

func _img(a: float) -> Image:
	var img := Image.create(200, 100, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.2, 0.2, 0.2, a))
	return img

func test_image_verdict_ignores_blank_frames():
	var r: Variant = Runner.assert_eq(Alpha.image_verdict(_img(0.0)), -1, "image vide : pas de verdict")
	if r is String: return r
	r = Runner.assert_eq(Alpha.image_verdict(_img(0.7)), 1, "translucide")
	if r is String: return r
	return Runner.assert_eq(Alpha.image_verdict(_img(1.0)), 0, "opaque")

func test_translucent_verdict_is_rechecked():
	var win: Node3D = Windows3D.new()
	var alpha: Node = Alpha.new()
	alpha.w3d = win
	alpha.set_window_translucent(5, true)
	alpha._update_rechecks(Alpha.ALPHA_RECHECK_DELAYS[0] + 0.1)
	var queued: bool = win._alpha_probes.has(5)
	alpha.set_window_translucent(5, false)
	var left: bool = alpha._rechecks.has(5)
	alpha.free()
	win.free()
	if not queued:
		return "une fenêtre translucide doit être sondée de nouveau"
	return Runner.assert_true(not left, "verdict opaque : plus de revérification")

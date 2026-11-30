extends Node
## Écrans secondaires et lockscreen (secondary_screens.gd) : le calque de
## verrouillage couvre l'écran pendant le verrouillage, reprend l'image du
## lockscreen recadrée sur sa taille utile, et disparaît au déverrouillage.
## Les vraies fenêtres d'écran exigent le driver kms : on teste sur un écran
## factice qui n'a que les nœuds du calque.

const Runner := preload("res://tests/runner.gd")
const SecondaryScreens := preload("res://scripts/windows/secondary_screens.gd")

func _fake_screen() -> Dictionary:
	var lock := ColorRect.new()
	var image := TextureRect.new()
	lock.add_child(image)
	return {"lock": lock, "lock_image": image, "ids": [], "rects": []}

func test_lock_overlay_follows_the_session() -> Variant:
	var ss := SecondaryScreens.new()
	var scr := _fake_screen()
	ss._screens.append(scr)
	var lock: ColorRect = scr["lock"]
	var image: TextureRect = scr["lock_image"]

	ss._update_lock(scr)
	var r: Variant = Runner.assert_true(not lock.visible, "caché hors verrouillage")
	if r is String: return _done(ss, scr, r)

	ss._on_session_lock_locked()
	r = Runner.assert_true(lock.visible and image.texture == null, "verrouillé sans image : écran noir")
	if r is String: return _done(ss, scr, r)

	var img := Image.create(256, 128, false, Image.FORMAT_RGBA8)
	var tex := ImageTexture.create_from_image(img)
	ss._on_session_lock_texture_updated(1, tex, 200, 100)
	var atlas := image.texture as AtlasTexture
	r = Runner.assert_true(atlas != null and atlas.atlas == tex, "image du lockscreen reprise")
	if r is String: return _done(ss, scr, r)
	r = Runner.assert_eq(atlas.region, Rect2(0, 0, 200, 100), "recadrée sur la taille utile")
	if r is String: return _done(ss, scr, r)

	ss._on_session_lock_unlocked()
	r = Runner.assert_true(not lock.visible and image.texture == null, "déverrouillé : calque caché et vidé")
	return _done(ss, scr, r)

func test_no_privacy_masks_while_locked() -> Variant:
	var ss := SecondaryScreens.new()
	ss.privacy = Node.new()
	ss._locked = true
	var masks: Array = ss._private_masks({"ids": [], "rects": []}, Vector2(100, 100))
	ss.privacy.free()
	ss.free()
	return Runner.assert_true(masks.is_empty(), "aucun masque pendant le verrouillage")

func _done(ss: Node, scr: Dictionary, r: Variant) -> Variant:
	(scr["lock"] as Node).free()
	ss.free()
	return r

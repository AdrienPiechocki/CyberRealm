extends Node
## Tests pour la validation de fichiers du partage LAN.

const Runner = preload("res://tests/runner.gd")
const FileShare = preload("res://scripts/network/file_share_manager.gd")

func _sample_path(filename: String) -> String:
	return OS.get_cache_dir().path_join(filename)

func test_readable_file_size():
	var path := _sample_path("cyberrealm_fs_sample.bin")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string("0123456789")
	f.close()
	var r = Runner.assert_eq(FileShare.readable_file_size(path), 10, "Fichier lisible -> taille exacte")
	DirAccess.remove_absolute(path)
	return r

func test_readable_file_size_missing():
	var path := _sample_path("cyberrealm_fs_missing.bin")
	DirAccess.remove_absolute(path) # s'assurer qu'il n'existe pas
	var r = Runner.assert_eq(FileShare.readable_file_size(path), 0, "Fichier absent -> 0")
	if r != true: return r
	return true

const KEY := "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGfhmCXFK5rY0SL4quaGivQrg3LqCAnpTeumCLGCj7Bs"

func test_public_key_injection_is_stripped():
	var evil := KEY + " x\nssh-ed25519 AAAAintrus y"
	var r = Runner.assert_eq(FileShare.sanitize_public_key(evil), KEY, "seule la première clé, sans commentaire")
	if r is String: return r
	r = Runner.assert_eq(FileShare.sanitize_public_key("ssh-ed25519\n" + KEY), "", "type piégé : refusé")
	if r is String: return r
	var line := FileShare.ak_line(evil, "cr_1", "/usr/bin/rrsync", "/home/u/Téléchargements")
	return Runner.assert_true(not line.contains("\n") and not line.contains("intrus"), "une seule ligne")

func test_authorized_keys_line_is_confined():
	var line := FileShare.ak_line(KEY, "cr_1", "/usr/bin/rrsync", "/home/u/Téléchargements")
	var r = Runner.assert_eq(line,
		"restrict,command=\"'/usr/bin/rrsync' -wo -no-del -munge '/home/u/Téléchargements'\" " + KEY + " #cr_1",
		"commande imposée")
	if r is String: return r
	r = Runner.assert_eq(FileShare.tag_of(line), "cr_1", "tag de purge retrouvé")
	if r is String: return r
	for bad in ["/home/u/l'été", "/home/u/a\"b", "/home/u/a\nb", "relatif"]:
		r = Runner.assert_eq(FileShare.ak_line(KEY, "cr_1", "/usr/bin/rrsync", bad), "", "chemin refusé : " + bad)
		if r is String: return r
	return true

func test_receive_dir_never_exposes_home():
	var r = Runner.assert_true(FileShare.receive_dir_ok("/home/u/Downloads", "/home/u"), "Téléchargements")
	if r is String: return r
	r = Runner.assert_true(FileShare.receive_dir_ok("/mnt/data", "/home/u"), "hors du HOME")
	if r is String: return r
	for bad in ["/home/u", "/home/u/", "/home", "/", "/home/u/.ssh", "/home/u/Downloads/.."]:
		r = Runner.assert_true(not FileShare.receive_dir_ok(bad, "/home/u"), "refusé : " + bad)
		if r is String: return r
	return true

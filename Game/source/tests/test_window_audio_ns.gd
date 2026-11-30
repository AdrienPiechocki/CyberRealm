extends Node
## Tests : son des fenêtres d'apps Flatpak (scripts/main/window_audio.gd) — PipeWire reçoit le PID de l'espace
## de noms de l'app, le jeu le ramène au PID de la machine pour trouver sa fenêtre.

const Runner := preload("res://tests/runner.gd")
const WindowAudio := preload("res://scripts/main/window_audio.gd")

# Processus de la machine : parents lus dans /proc (comme WlrCompositor.get_process_info).
class ProcComp:
	func get_process_info(pid: int) -> Dictionary:
		var f := FileAccess.open("/proc/%d/status" % pid, FileAccess.READ)
		if f == null:
			return {}
		while not f.eof_reached():
			var l := f.get_line()
			if l.begins_with("PPid:"):
				return {"ppid": int(l.substr(5).strip_edges())}
		return {}

func test_nspid_hors_bac_a_sable() -> Variant:
	var r = Runner.assert_eq(WindowAudio.nspid_of(OS.get_process_id()), -1, "processus de la machine : pas d'autre PID")
	if r is String: return r
	return Runner.assert_eq(WindowAudio.nspid_of(999999999), -1, "processus inexistant")

func test_pid_sans_bac_a_sable_inchange() -> Variant:
	var wa = WindowAudio.new()
	wa.compositor = ProcComp.new()
	var me := OS.get_process_id()
	wa._pid_wids = {me: [5]}
	var r = Runner.assert_eq(wa._window_ancestor(me), me, "PID de la machine : sa fenêtre directement")
	if r is String: return r
	# Aucun processus ne porte ce PID dans un espace de noms : pas de correspondance.
	r = Runner.assert_eq(wa._host_pid_of_ns(999999999), -1, "PID inconnu")
	wa.free()
	return r

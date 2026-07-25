extends Node2D
## Jeu de rythme à une touche. Les notes viennent des fichiers songs/*.json
## produits par tools/analyze.py.

enum State { MENU, PLAYING, RESULTS }

const SONGS_DIR := "res://songs"
const SETTINGS := "user://settings.cfg"
const PERFECT := 0.05  # tolérance en secondes
const GOOD := 0.10
const LEAD_IN := 2.0  # silence avant la musique, le temps de voir arriver les notes
const TRAVEL := 1.5  # temps de trajet d'une note jusqu'à la ligne
const COLOR_PERFECT := Color("ffd54a")
const COLOR_GOOD := Color("6fdc8c")
const COLOR_MISS := Color("ff6b6b")

var state := State.MENU
var songs: Array[String] = []
var selected := 0
var error_text := ""

var notes: Array = []  # { t, force, done }
var next_note := 0  # première note pas encore jugée
var song_time := 0.0
var music_started := false
var offset := 0.0  # calibration : positif si le joueur tape en retard

var perfects := 0
var goods := 0
var misses := 0
var combo := 0
var best_combo := 0
var errors: Array[float] = []

var feedback := ""
var feedback_color := Color.WHITE
var feedback_age := 1.0

@onready var player: AudioStreamPlayer = $Player


func _ready() -> void:
	for file in DirAccess.get_files_at(SONGS_DIR):
		if file.ends_with(".json"):
			songs.append(file.get_basename())
	var config := ConfigFile.new()
	if config.load(SETTINGS) == OK:
		offset = config.get_value("input", "offset", 0.0)
	player.finished.connect(func() -> void: state = State.RESULTS)


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	if state == State.PLAYING:
		match event.keycode:
			KEY_SPACE:
				hit()
			KEY_ESCAPE:
				player.stop()
				state = State.MENU
		return
	match event.keycode:
		KEY_SPACE:
			if state == State.RESULTS:
				state = State.MENU
			elif not songs.is_empty():
				start(songs[selected])
		KEY_UP:
			selected = posmod(selected - 1, maxi(songs.size(), 1))
		KEY_DOWN:
			selected = posmod(selected + 1, maxi(songs.size(), 1))
		KEY_LEFT:
			set_offset(offset - 0.005)
		KEY_RIGHT:
			set_offset(offset + 0.005)


func set_offset(value: float) -> void:
	offset = clampf(snappedf(value, 0.005), -0.3, 0.3)
	var config := ConfigFile.new()
	config.set_value("input", "offset", offset)
	config.save(SETTINGS)


func start(song: String) -> void:
	var chart: Variant = JSON.parse_string(FileAccess.get_file_as_string(SONGS_DIR.path_join(song + ".json")))
	if not (chart is Dictionary and chart.has("notes") and chart.has("audio")):
		error_text = "Fichier de notes illisible : %s.json" % song
		return
	var stream := AudioStreamOggVorbis.load_from_file(SONGS_DIR.path_join(chart.audio))
	if stream == null:
		error_text = "Musique illisible : %s" % chart.audio
		return
	error_text = ""
	player.stream = stream
	notes = chart.notes
	for note in notes:
		note.done = false
	next_note = 0
	song_time = -LEAD_IN
	music_started = false
	perfects = 0
	goods = 0
	misses = 0
	combo = 0
	best_combo = 0
	errors.clear()
	feedback_age = 1.0
	state = State.PLAYING


func _process(delta: float) -> void:
	feedback_age += delta
	if state == State.PLAYING:
		update_time(delta)
		while next_note < notes.size() and (notes[next_note].done or judged_time() > notes[next_note].t + GOOD):
			if not notes[next_note].done:
				miss()
			next_note += 1
	queue_redraw()


## Suit la position réelle de l'audio : additionner les delta finirait par dériver.
func update_time(delta: float) -> void:
	if player.playing:
		var t := player.get_playback_position() + AudioServer.get_time_since_last_mix() - AudioServer.get_output_latency()
		song_time = maxf(song_time, t)  # le calcul peut reculer de quelques ms
	elif not music_started:
		song_time += delta
		if song_time >= 0.0:
			song_time = 0.0
			music_started = true
			player.play()


func judged_time() -> float:
	return song_time - offset


func hit() -> void:
	var best := -1
	for i in range(next_note, notes.size()):
		if notes[i].t > judged_time() + GOOD:
			break
		if not notes[i].done and (best < 0 or absf(notes[i].t - judged_time()) < absf(notes[best].t - judged_time())):
			best = i
	if best < 0 or absf(notes[best].t - judged_time()) > GOOD:
		combo = 0
		show_feedback("Raté", COLOR_MISS)
		return
	var error: float = judged_time() - notes[best].t
	notes[best].done = true
	errors.append(error)
	combo += 1
	best_combo = maxi(best_combo, combo)
	if absf(error) <= PERFECT:
		perfects += 1
		show_feedback("Parfait", COLOR_PERFECT)
	else:
		goods += 1
		show_feedback("Bien", COLOR_GOOD)


func miss() -> void:
	misses += 1
	combo = 0
	show_feedback("Raté", COLOR_MISS)


func show_feedback(text: String, color: Color) -> void:
	feedback = text
	feedback_color = color
	feedback_age = 0.0


func mean_error() -> float:
	var total := 0.0
	for e in errors:
		total += e
	return total / maxi(errors.size(), 1)


func _draw() -> void:
	var size := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, size), Color("14161f"))
	match state:
		State.MENU:
			draw_menu(size)
		State.PLAYING:
			draw_game(size)
		State.RESULTS:
			draw_results(size)


func draw_menu(size: Vector2) -> void:
	text_line("RhythmDancer", size.y * 0.2, 56, COLOR_PERFECT)
	if songs.is_empty():
		text_line("Aucune musique : lance tools/analyze.py sur un fichier audio", size.y * 0.45, 24)
		return
	text_line("↑  %s  ↓" % songs[selected], size.y * 0.42, 34)
	text_line("Espace : jouer", size.y * 0.55, 24)
	text_line("← →  calibration : %+d ms" % roundi(offset * 1000), size.y * 0.72, 20, Color.GRAY)
	text_line(error_text, size.y * 0.85, 20, COLOR_MISS)


func draw_game(size: Vector2) -> void:
	var line_x := size.x * 0.2
	var y := size.y * 0.5
	var pulse := maxf(0.0, 1.0 - feedback_age * 5.0)
	draw_line(Vector2(0, y), Vector2(size.x, y), Color("2b3044"), 4)
	draw_circle(Vector2(line_x, y), 40 + 10 * pulse, Color("2b3044").lerp(feedback_color, pulse))
	draw_arc(Vector2(line_x, y), 40, 0, TAU, 48, Color.WHITE, 3, true)
	for i in range(next_note, notes.size()):
		var x: float = line_x + (notes[i].t - song_time) / TRAVEL * (size.x - line_x)
		if x > size.x + 40:
			break
		if not notes[i].done:
			draw_circle(Vector2(x, y), 16 + 14 * notes[i].force, Color("5aa9ff"))
	if feedback_age < 0.5:
		text_line(feedback, size.y * 0.3, 40, Color(feedback_color, 1.0 - feedback_age * 2.0))
	text_line("Combo %d" % combo, size.y * 0.75, 30)
	text_line("Espace : taper    Échap : quitter", size.y * 0.93, 18, Color.GRAY)


func draw_results(size: Vector2) -> void:
	text_line("Résultat", size.y * 0.2, 48, COLOR_PERFECT)
	text_line("Parfait %d    Bien %d    Raté %d" % [perfects, goods, misses], size.y * 0.4, 30)
	text_line("Meilleur combo : %d / %d" % [best_combo, notes.size()], size.y * 0.5, 26)
	if not errors.is_empty():
		var ms := roundi(mean_error() * 1000)
		text_line("Écart moyen : %+d ms (%s)" % [ms, "en retard" if ms > 0 else "en avance"], size.y * 0.62, 22)
		text_line("Calibration conseillée : %+d ms" % roundi((offset + mean_error()) * 1000), size.y * 0.69, 22, Color.GRAY)
	text_line("Espace : menu", size.y * 0.85, 22)


func text_line(text: String, y: float, font_size: int, color := Color.WHITE) -> void:
	draw_string(ThemeDB.fallback_font, Vector2(0, y), text, HORIZONTAL_ALIGNMENT_CENTER, get_viewport_rect().size.x, font_size, color)

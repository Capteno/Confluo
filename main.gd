extends Node2D
## Jeu de rythme à une touche. Les notes viennent des fichiers songs/*.json
## produits par tools/analyze.py.

enum State { MENU, PLAYING, RESULTS, CALIBRATING, CALIBRATED }

const SONGS_DIR := "res://songs"
const SETTINGS := "user://settings.cfg"
const PERFECT := 0.07  # tolérance en secondes
const GOOD := 0.15
const LEAD_IN := 2.0  # silence avant la musique, le temps de voir arriver les notes
const TRAVEL := 1.5  # temps de trajet d'une note jusqu'à la ligne
const CLICK_PERIOD := 0.6  # métronome de calibration : 100 BPM
const COUNT_IN := 4  # clics à écouter avant de taper
const CALIBRATION_TAPS := 16
const MIN_TAPS := 10  # en dessous, la mesure n'est pas fiable
const MAX_SPREAD := 0.04  # irrégularité maximale acceptée, en secondes
const COLOR_PERFECT := Color("ffd54a")
const COLOR_GOOD := Color("6fdc8c")
const COLOR_MISS := Color("ff6b6b")

var state := State.MENU
var songs: Array[String] = []
var selected := 0
var error_text := ""

var notes: Array = []  # { t, force, done, missed }
var next_note := 0  # première note pas encore jugée
var song_time := 0.0
var music_started := false
var offset := 0.0  # calibration : délai entre le son envoyé et l'appui du joueur

var perfects := 0
var goods := 0
var misses := 0
var combo := 0
var best_combo := 0
var errors: Array[float] = []

var result_age := 0.0  # temps depuis l'affichage d'un résultat

var calibration_taps := {}  # numéro du clic -> écart en secondes
var calibration_ok := false
var calibration_message := ""

var feedback := ""
var feedback_color := Color.WHITE
var feedback_age := 1.0

@onready var player: AudioStreamPlayer = $Player
@onready var calibrate_button: Button = $CalibrateButton


func _ready() -> void:
	for file in DirAccess.get_files_at(SONGS_DIR):
		if file.ends_with(".json"):
			songs.append(file.get_basename())
	var config := ConfigFile.new()
	if config.load(SETTINGS) == OK:
		offset = config.get_value("input", "offset", 0.0)
	player.finished.connect(_on_music_finished)
	calibrate_button.pressed.connect(start_calibration)


func _on_music_finished() -> void:
	result_age = 0.0
	if state == State.CALIBRATING:
		finish_calibration()


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	if state == State.PLAYING or state == State.CALIBRATING:
		match event.keycode:
			KEY_SPACE:
				if state == State.PLAYING:
					hit()
				else:
					calibration_tap()
			KEY_ESCAPE:
				player.stop()
				state = State.MENU
		return
	if state != State.MENU:
		if result_age < 1.0:  # un appui de trop ne doit pas fermer le résultat
			return
		if event.keycode == KEY_SPACE:
			state = State.MENU
		elif event.keycode == KEY_C and state == State.CALIBRATED:
			start_calibration()
		return
	match event.keycode:
		KEY_SPACE:
			if not songs.is_empty():
				start(songs[selected])
		KEY_C:
			start_calibration()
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


## Calibration : le joueur tape au rythme d'un métronome. Aucun repère visuel ne suit
## les clics, sinon il taperait avec les yeux et la mesure serait faussée.
func start_calibration() -> void:
	player.stream = make_metronome()
	calibration_taps.clear()
	song_time = -0.5
	music_started = false
	feedback_age = 1.0
	state = State.CALIBRATING


## Le clic numéro n (à partir de 1) sonne à n * CLICK_PERIOD.
func make_metronome() -> AudioStreamWAV:
	var rate := 44100
	var clicks := COUNT_IN + CALIBRATION_TAPS
	var data := PackedByteArray()
	data.resize(int((clicks + 1) * CLICK_PERIOD * rate) * 2)
	for n in range(1, clicks + 1):
		var first := roundi(n * CLICK_PERIOD * rate)
		var pitch := 1000.0 if n <= COUNT_IN else 1500.0
		for i in int(0.04 * rate):
			var t := float(i) / rate
			data.encode_s16((first + i) * 2, int(20000 * cos(TAU * pitch * t) * exp(-t / 0.008)))
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = rate
	stream.data = data
	return stream


func calibration_tap() -> void:
	var click := roundi(song_time / CLICK_PERIOD)
	if click <= COUNT_IN or click > COUNT_IN + CALIBRATION_TAPS or calibration_taps.has(click):
		return
	calibration_taps[click] = song_time - click * CLICK_PERIOD
	feedback_age = 0.0


func finish_calibration() -> void:
	state = State.CALIBRATED
	calibration_ok = false
	if calibration_taps.size() < MIN_TAPS:
		calibration_message = "Pas assez d'appuis : %d sur %d" % [calibration_taps.size(), CALIBRATION_TAPS]
		return
	# La médiane ignore les quelques appuis ratés, contrairement à la moyenne.
	var center := median(calibration_taps.values())
	var spread := median(calibration_taps.values().map(func(e: float) -> float: return absf(e - center)))
	if spread > MAX_SPREAD:
		calibration_message = "Appuis trop irréguliers pour une mesure fiable"
		return
	set_offset(center)
	calibration_ok = true
	calibration_message = "Calibration enregistrée : %+d ms" % roundi(offset * 1000)


func median(values: Array) -> float:
	var sorted := values.duplicate()
	sorted.sort()
	var middle := sorted.size() / 2
	return sorted[middle] if sorted.size() % 2 == 1 else (sorted[middle - 1] + sorted[middle]) / 2.0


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
		note.missed = false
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
	result_age += delta
	if state == State.CALIBRATING:
		update_time(delta)
	elif state == State.PLAYING:
		update_time(delta)
		while next_note < notes.size() and (notes[next_note].done or heard_time() > notes[next_note].t + GOOD):
			if not notes[next_note].done:
				miss(notes[next_note])
			next_note += 1
		# Le joueur entend la fin avec un délai : on attend que tout soit jugé.
		if music_started and not player.playing and next_note >= notes.size():
			result_age = 0.0
			state = State.RESULTS
	calibrate_button.visible = state == State.MENU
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
	else:
		song_time += delta


## Instant du morceau que le joueur entend réellement. Sert au jugement ET à l'affichage :
## sans cela, les notes passent la ligne avant le son.
func heard_time() -> float:
	return song_time - offset


func hit() -> void:
	var best := -1
	for i in range(next_note, notes.size()):
		if notes[i].t > heard_time() + GOOD:
			break
		if not notes[i].done and (best < 0 or absf(notes[i].t - heard_time()) < absf(notes[best].t - heard_time())):
			best = i
	if best < 0 or absf(notes[best].t - heard_time()) > GOOD:
		combo = 0
		return
	var error: float = heard_time() - notes[best].t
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


## Une note ratée devient grise, sans flash : un signal à cet instant ressemblerait
## à un moment où il faut taper.
func miss(note: Dictionary) -> void:
	note.missed = true
	misses += 1
	combo = 0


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
		State.CALIBRATING:
			draw_calibration(size)
		State.CALIBRATED:
			draw_calibrated(size)


func draw_menu(size: Vector2) -> void:
	calibrate_button.position = Vector2((size.x - calibrate_button.size.x) / 2, size.y * 0.76)
	text_line("RhythmDancer", size.y * 0.2, 56, COLOR_PERFECT)
	if songs.is_empty():
		text_line("Aucune musique : lance tools/analyze.py sur un fichier audio", size.y * 0.45, 24)
		return
	text_line("↑  %s  ↓" % songs[selected], size.y * 0.42, 34)
	text_line("Espace : jouer", size.y * 0.55, 24)
	text_line("← →  calibration : %+d ms" % roundi(offset * 1000), size.y * 0.71, 20, Color.GRAY)
	text_line(error_text, size.y * 0.93, 20, COLOR_MISS)


func draw_game(size: Vector2) -> void:
	var line_x := note_x(heard_time(), size)
	var y := size.y * 0.5
	var pulse := maxf(0.0, 1.0 - feedback_age * 5.0)
	draw_line(Vector2(0, y), Vector2(size.x, y), Color("2b3044"), 4)
	draw_circle(Vector2(line_x, y), 40 + 10 * pulse, Color("2b3044").lerp(feedback_color, pulse))
	draw_arc(Vector2(line_x, y), 40, 0, TAU, 48, Color.WHITE, 3, true)
	for i in range(maxi(next_note - 10, 0), notes.size()):
		var x := note_x(notes[i].t, size)
		if x > size.x + 40:
			break
		if not notes[i].done:
			draw_circle(Vector2(x, y), 16 + 14 * notes[i].force, Color("3a4056") if notes[i].missed else Color("5aa9ff"))
	if feedback_age < 0.5:
		text_line(feedback, size.y * 0.3, 40, Color(feedback_color, 1.0 - feedback_age * 2.0))
	text_line("Combo %d" % combo, size.y * 0.75, 30)
	text_line("Espace : taper    Échap : quitter", size.y * 0.93, 18, Color.GRAY)


func draw_calibration(size: Vector2) -> void:
	var pulse := maxf(0.0, 1.0 - feedback_age * 5.0)
	text_line("Calibration", size.y * 0.2, 48, COLOR_PERFECT)
	text_line("Écoute les %d premiers clics, puis tape Espace sur chaque clic aigu" % COUNT_IN, size.y * 0.33, 24)
	text_line("Fie-toi au son, pas à l'écran", size.y * 0.4, 20, Color.GRAY)
	draw_circle(size * Vector2(0.5, 0.57), 40 + 10 * pulse, Color("2b3044").lerp(COLOR_PERFECT, pulse))
	text_line("%d / %d" % [calibration_taps.size(), CALIBRATION_TAPS], size.y * 0.76, 30)
	text_line("Échap : annuler", size.y * 0.93, 18, Color.GRAY)


func draw_calibrated(size: Vector2) -> void:
	text_line("Calibration", size.y * 0.2, 48, COLOR_PERFECT)
	text_line(calibration_message, size.y * 0.45, 30, COLOR_GOOD if calibration_ok else COLOR_MISS)
	if not calibration_ok:
		text_line("Le réglage précédent est conservé : %+d ms" % roundi(offset * 1000), size.y * 0.55, 22, Color.GRAY)
	text_line("Espace : menu    C : recommencer", size.y * 0.85, 22)


func note_x(t: float, size: Vector2) -> float:
	var line_x := size.x * 0.2
	return line_x + (t - heard_time()) / TRAVEL * (size.x - line_x)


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

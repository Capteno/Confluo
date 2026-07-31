extends Node2D
## Jeu de rythme à quatre flèches. Les notes convergent vers le cercle du joueur ; il faut
## appuyer sur la flèche du côté d'où elles arrivent. SongAnalyzer crée les notes à partir
## de n'importe quelle musique.

enum State { MENU, PLAYING, RESULTS, CALIBRATING, CALIBRATED, ANALYZING, PAUSED }

const Menu := preload("res://menu.gd")
const Pad := preload("res://pad.gd")
const Scores := preload("res://scores.gd")

const BUILTIN_SONGS := "res://songs"
const USER_SONGS := "user://songs"
const SETTINGS := "user://settings.cfg"
const PERFECT := 0.07  # tolérance en secondes
const GOOD := 0.15
const LEAD_IN := 2.0  # silence avant la musique, le temps de voir arriver les notes
const RESUME_LEAD := 1.5  # élan avant que la musique reparte après une pause
const LEVELS := ["easy", "normal", "hard"]
const LEVEL_NAMES := ["Facile", "Normal", "Difficile"]
const LEVEL_TRAVEL := [1.6, 1.3, 1.1]  # temps de trajet d'une note jusqu'au cercle
const RING := 78.0  # distance entre le centre et les cibles
const NOTE_RADIUS := 21.0  # taille des notes et des cibles : elles se superposent à l'instant parfait
# Dans l'ordre de SongAnalyzer.Dir : gauche, droite, haut, bas.
const DIRECTIONS: Array[Vector2] = [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]
const KEYS := [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN]
const COLORS: Array[Color] = [Color("5aa9ff"), Color("b48cff"), Color("4de0d0"), Color("ff9f5a")]
const CLICK_PERIOD := 0.6  # métronome de calibration : 100 BPM
const COUNT_IN := 4  # clics à écouter avant de taper
const CALIBRATION_TAPS := 12
const MIN_TAPS := 8  # en dessous, la mesure n'est pas fiable
const MAX_SPREAD := 0.04  # irrégularité maximale acceptée, en secondes
const COLOR_PERFECT := Color("ffd54a")
const COLOR_GOOD := Color("6fdc8c")
const COLOR_MISS := Color("ff6b6b")

var state := State.MENU
var songs: Array[String] = []  # chemins des fichiers de notes
var selected := 0
var error_text := ""
var removed_songs: Array = []  # morceaux fournis avec le jeu que le joueur a supprimés
var scores := Scores.new()
var ratings := {}  # chemin du morceau -> étoiles de chaque difficulté
var pad := Pad.new()
var fullscreen := false
var focused := true  # la fenêtre du jeu est au premier plan
var silent_menu := false  # pas d'extrait pendant les réglages de calibrage

var notes: Array = []  # { t, force, dir, done, missed }
var next_note := 0  # première note pas encore jugée
var level := 1
var travel := 1.3
var beat := 0.0  # durée d'un temps, 0 si inconnue
var first_beat := 0.0  # début d'une mesure
var song_time := 0.0
var music_started := false
var music_from := 0.0  # position d'où la musique démarre ou reprend
var ending := false  # le morceau est fini, le centre disparaît
var stage := 0.0  # présence du terrain de jeu : 0 absent, 1 en place
var stage_speed := 1.0
var paused_time := 0.0
var paused_stream: AudioStream
var offset := 0.0  # délai entre le son envoyé et la réception de l'appui (son + clavier)
var sound_delay := 0.0  # délai du son seul : décale l'affichage
var needs_calibration := true

var perfects := 0
var goods := 0
var misses := 0
var combo := 0
var best_combo := 0
var errors: Array[float] = []

var calibration_taps := {}  # numéro du clic -> écart en secondes
var calibration_visual := false  # deuxième étape, à l'image
var calibration_sound_tap := 0.0  # résultat de la première étape, au son
var calibration_playing := false
var calibration_ok := false
var calibration_in_game := false  # ouverte depuis la pause
var calibration_message := ""

var volume := 0.5  # position du réglage, de 0 à 1
var volume_age := 10.0  # temps depuis le dernier changement de volume

var analyzer: SongAnalyzer
var analysis: Thread
var analyzed_path := ""

var feedback := ""
var feedback_color := Color.WHITE
var feedback_age := 1.0

@onready var player: AudioStreamPlayer = $Player
@onready var menu: Menu = $Menu
@onready var preview := $Preview
@onready var background := $Background
@onready var effects := $Effects
@onready var core := $Core
@onready var file_dialog: FileDialog = $FileDialog


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(USER_SONGS)
	var config := ConfigFile.new()
	if config.load(SETTINGS) == OK:
		offset = config.get_value("input", "offset", 0.0)
		sound_delay = config.get_value("audio", "delay", 0.0)
		needs_calibration = not config.has_section_key("audio", "delay")
		level = clampi(config.get_value("game", "level", 1), 0, 2)
		volume = clampf(config.get_value("audio", "volume", volume), 0, 1)
		removed_songs = config.get_value("songs", "removed", [])
		fullscreen = config.get_value("display", "fullscreen", false)
	list_songs()
	if fullscreen:
		apply_fullscreen()
	apply_volume()
	player.finished.connect(_on_music_finished)
	file_dialog.file_selected.connect(analyze_file)
	get_window().files_dropped.connect(func(files: PackedStringArray) -> void: analyze_file(files[0]))
	open_main_menu()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN:
		focused = true
	elif what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		focused = false
		if state == State.PLAYING:
			pause()


func _exit_tree() -> void:
	if analysis:
		analyzer.cancelled = true
		analysis.wait_to_finish()


## Les musiques du joueur passent en premier et remplacent celles du jeu si le nom est le même.
func list_songs() -> void:
	songs.clear()
	ratings.clear()
	var names := []
	for dir: String in [USER_SONGS, BUILTIN_SONGS]:
		for file in DirAccess.get_files_at(dir):
			if file.ends_with(".json") and not names.has(file) and not (dir == BUILTIN_SONGS and removed_songs.has(file)):
				names.append(file)
				songs.append(dir.path_join(file))
	selected = clampi(selected, 0, maxi(songs.size() - 1, 0))


## Analyse une musique du joueur sur un fil séparé, pour ne pas figer le jeu.
func analyze_file(path: String) -> void:
	if state != State.MENU:
		return
	var stream := load_stream(path)
	if stream == null:
		error_text = "Format non reconnu : choisis un fichier MP3, OGG ou WAV"
		return
	error_text = ""
	analyzed_path = path
	analyzer = SongAnalyzer.new()
	analysis = Thread.new()
	analysis.start(analyzer.analyze.bind(stream))
	state = State.ANALYZING
	var stop := func() -> void: analyzer.cancelled = true
	menu.open("", [], [Menu.button("Annuler", stop)], {"top": 0.72, "cancel": stop})


func finish_analysis() -> void:
	var chart: Dictionary = analysis.wait_to_finish()
	analysis = null
	save_analysis(chart)
	open_main_menu()


func save_analysis(chart: Dictionary) -> void:
	if chart.is_empty():
		error_text = analyzer.error  # vide si le joueur a annulé
		return
	var audio := USER_SONGS.path_join(analyzed_path.get_file())
	if analyzed_path != ProjectSettings.globalize_path(audio) and DirAccess.copy_absolute(analyzed_path, audio) != OK:
		error_text = "Impossible de copier la musique"
		return
	chart.audio = audio.get_file()
	var chart_path := audio.get_basename() + ".json"
	var file := FileAccess.open(chart_path, FileAccess.WRITE)
	if file == null:
		error_text = "Impossible d'enregistrer les notes"
		return
	file.store_string(JSON.stringify(chart))
	file.close()
	list_songs()
	selected = songs.find(chart_path)
	if chart.on_grid < 0.7:
		error_text = "Rythme difficile à suivre : les notes peuvent être approximatives"


func load_stream(path: String) -> AudioStream:
	match path.get_extension().to_lower():
		"mp3":
			return AudioStreamMP3.load_from_file(path)
		"ogg":
			return AudioStreamOggVorbis.load_from_file(path)
		"wav":
			return AudioStreamWAV.load_from_file(path)
	return null


func _on_music_finished() -> void:
	if state == State.CALIBRATING:
		finish_calibration()


func _input(event: InputEvent) -> void:
	# Le volume se règle à tout moment, même en jouant.
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			set_volume(volume + 0.05)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			set_volume(volume - 0.05)
		return
	var code := pad.key(event, Pad.Use.CALIBRATION if state == State.CALIBRATING else Pad.Use.GAME)
	if event is InputEventKey and event.pressed:
		code = event.keycode
	if code in [KEY_PAGEUP, KEY_PAGEDOWN]:
		set_volume(volume + (0.05 if code == KEY_PAGEUP else -0.05))
	elif code == KEY_NONE or event.is_echo():
		return
	elif code == KEY_F11:
		toggle_fullscreen()
	elif state == State.CALIBRATING and code == KEY_SPACE:
		calibration_tap()
	elif state == State.PLAYING and code == KEY_ESCAPE:
		pause()
	elif state == State.PLAYING and KEYS.has(code):
		hit(KEYS.find(code))


func open_main_menu(focus := "Jouer") -> void:
	state = State.MENU
	silent_menu = false
	var items := [
		Menu.button("Analyser une musique", file_dialog.popup_centered_ratio),
		Menu.button("Options", open_options),
		Menu.button("Quitter", get_tree().quit),
	]
	if not songs.is_empty():
		items = [
			Menu.choice(func() -> String: return songs[selected].get_file().get_basename(), change_song,
					func(_way: int) -> bool: return songs.size() > 1, play_selected),
			Menu.choice(func() -> String: return LEVEL_NAMES[level], change_level,
					func(way: int) -> bool: return level + way in [0, 1, 2], play_selected, song_rating),
			Menu.button("Jouer", play_selected),
		] + items
		items.insert(4, Menu.button("Supprimer ce morceau", confirm_deletion))
	menu.open("RhythmDancer", [], items, {"focus": focus, "subtitle": best_score_text})


## Étoiles du morceau et de la difficulté choisis. Elles sont tirées des notes elles-mêmes : chaque
## nouvelle analyse a donc sa note, et les anciens morceaux aussi. 0 si le fichier est illisible.
func song_rating() -> float:
	var path := songs[selected]
	if not ratings.has(path):
		ratings[path] = {}
		var chart: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if chart is Dictionary and chart.get("notes") is Dictionary:
			for key: String in LEVELS:
				ratings[path][key] = SongAnalyzer.rate(chart.notes.get(key, []))
	return ratings[path].get(LEVELS[level], 0.0)


func best_score_text() -> String:
	if songs.is_empty():
		return "Analyse une musique pour commencer"
	var best := scores.get_best(songs[selected].get_file(), LEVELS[level])
	return "Meilleur score :  " + Scores.text(best) if best >= 0 else "Pas encore terminé"


func open_options(focus := "Volume") -> void:
	state = State.MENU
	silent_menu = false
	menu.open("Options", [], [
		volume_item(),
		Menu.choice(func() -> String: return "Plein écran : %s" % ("oui" if fullscreen else "non"),
				func(_way: int) -> void: toggle_fullscreen(), func(_way: int) -> bool: return true, toggle_fullscreen),
		Menu.button("Calibrage", open_calibration_menu.bind(false)),
		Menu.button("Retour", open_main_menu.bind("Options")),
	], {"cancel": open_main_menu.bind("Options"), "focus": focus})


func toggle_fullscreen() -> void:
	fullscreen = not fullscreen
	apply_fullscreen()
	save_settings()


func apply_fullscreen() -> void:
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN if fullscreen else DisplayServer.WINDOW_MODE_WINDOWED)


func confirm_deletion() -> void:
	var mine := songs[selected].begins_with(USER_SONGS)
	var back := open_main_menu.bind("Supprimer ce morceau")
	menu.open("Supprimer ?", [
		{"text": songs[selected].get_file().get_basename(), "color": Color.WHITE, "size": 21},
		{"text": "La copie du jeu va à la corbeille, ton fichier d'origine reste en place" if mine else "Ce morceau fourni avec le jeu sera retiré de la liste", "color": Color.GRAY},
		{"text": "Ses meilleurs scores seront effacés", "color": Color.GRAY},
	], [Menu.button("Annuler", back), Menu.button("Supprimer", delete_song)], {"top": 0.62, "cancel": back})


func delete_song() -> void:
	var path := songs[selected]
	var file := path.get_file()
	error_text = ""
	if path.begins_with(USER_SONGS):
		var chart: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		var targets := [path]
		if chart is Dictionary and chart.has("audio"):
			targets.append(USER_SONGS.path_join(str(chart.audio).get_file()))
		for target: String in targets:
			if FileAccess.file_exists(target) and OS.move_to_trash(ProjectSettings.globalize_path(target)) != OK:
				error_text = "Impossible de supprimer %s" % target.get_file()
	if error_text.is_empty():
		if FileAccess.file_exists(BUILTIN_SONGS.path_join(file)) and not removed_songs.has(file):
			removed_songs.append(file)
			save_settings()
		scores.forget(file)
	list_songs()
	open_main_menu()


func volume_item() -> Dictionary:
	return Menu.slider("Volume", func() -> float: return volume, set_volume)


func change_song(way: int) -> void:
	selected = posmod(selected + way, songs.size())


func change_level(way: int) -> void:
	level += way
	save_settings()


func play_selected() -> void:
	start(songs[selected])


func pause() -> void:
	if ending:
		return
	if music_started:
		music_from = maxf(song_time, 0)
	paused_time = song_time
	paused_stream = player.stream
	player.stop()
	stage_speed = 5.0
	open_pause_menu()


func open_pause_menu(focus := "Reprendre") -> void:
	state = State.PAUSED
	menu.open("Pause", [], [
		Menu.button("Reprendre", resume),
		Menu.button("Recommencer", play_selected),
		volume_item(),
		Menu.button("Calibrage", open_calibration_menu.bind(true)),
		Menu.button("Quitter le morceau", open_main_menu),
	], {"cancel": resume, "focus": focus})


## Le même réglage depuis les options et depuis la pause.
func open_calibration_menu(in_game: bool) -> void:
	calibration_in_game = in_game
	silent_menu = true
	state = State.PAUSED if in_game else State.MENU
	var free := func(_way: int) -> bool: return true
	var back := open_pause_menu.bind("Calibrage") if in_game else open_options.bind("Calibrage")
	menu.open("Calibrage", [], [
		Menu.button("Calibrer", start_calibration),
		Menu.choice(func() -> String: return "Délai du son : %+d ms" % roundi(sound_delay * 1000),
				func(way: int) -> void: set_delays(offset + 0.005 * way, sound_delay + 0.005 * way), free),
		Menu.choice(func() -> String: return "Délai du clavier : %+d ms" % roundi((offset - sound_delay) * 1000),
				func(way: int) -> void: set_delays(offset + 0.005 * way, sound_delay), free),
		Menu.button("Retour", back),
	], {"cancel": back})


## Reprend un peu avant la pause, sans musique : le joueur revoit arriver les notes, puis la
## musique repart exactement où elle s'était arrêtée.
func resume() -> void:
	menu.close()
	player.stream = paused_stream
	if music_started:
		song_time = music_from - RESUME_LEAD
		music_started = false
	else:
		song_time = paused_time
	for note in notes:  # les notes déjà ratées ne repassent pas
		if note.missed:
			note.done = true
	feedback_age = 1.0
	stage_speed = 2.0
	state = State.PLAYING


func open_results() -> void:
	state = State.RESULTS
	var file := songs[selected].get_file()
	var value := Scores.percent(perfects, goods, notes.size())
	var before := scores.get_best(file, LEVELS[level])
	var record := scores.submit(file, LEVELS[level], value)
	var history := "Meilleur score :  " + Scores.text(before)
	if record:
		history = "Nouveau record !" if before >= 0 else "Premier score enregistré"
	var lines := [
		{"text": Scores.text(value), "color": COLOR_PERFECT, "size": 32},
		{"text": history, "color": COLOR_GOOD if record else Color.GRAY},
		{"text": "Parfait %d    Bien %d    Raté %d" % [perfects, goods, misses], "color": Color.WHITE},
		{"text": "Meilleur combo : %d / %d" % [best_combo, notes.size()], "color": Color.WHITE},
	]
	if not errors.is_empty():
		var ms := roundi(mean_error() * 1000)
		var text := "Écart moyen : %+d ms (%s)" % [ms, "en retard" if ms > 0 else "en avance"]
		if absi(ms) > 30:
			text += ". Une calibration peut aider"
		lines.append({"text": text, "color": Color.GRAY})
	menu.open("Résultat", lines, [Menu.button("Rejouer", play_selected), Menu.button("Menu principal", open_main_menu)],
			{"top": 0.7, "lock": 0.7, "cancel": open_main_menu})


func set_delays(tap: float, sound: float) -> void:
	offset = clampf(snappedf(tap, 0.005), -0.3, 0.3)
	sound_delay = clampf(snappedf(sound, 0.005), -0.3, 0.3)
	needs_calibration = false
	save_settings()


func save_settings() -> void:
	var config := ConfigFile.new()
	config.set_value("input", "offset", offset)
	if not needs_calibration:
		config.set_value("audio", "delay", sound_delay)
	config.set_value("game", "level", level)
	config.set_value("audio", "volume", volume)
	config.set_value("songs", "removed", removed_songs)
	config.set_value("display", "fullscreen", fullscreen)
	config.save(SETTINGS)


func set_volume(value: float) -> void:
	volume = clampf(snappedf(value, 0.05), 0, 1)
	volume_age = 0.0
	apply_volume()
	save_settings()


func apply_volume() -> void:
	# Au carré : l'oreille perçoit alors des pas réguliers. 50 % correspond à -12 dB.
	AudioServer.set_bus_volume_db(0, linear_to_db(maxf(volume * volume, 0.00001)))


## Calibration en deux étapes : taper sur un son sans image, puis sur une image sans son.
## La première mesure le délai du son plus celui du clavier, la seconde celui du clavier.
## La différence donne le délai du son seul, qui décale l'affichage.
func start_calibration() -> void:
	stage = 0.0
	menu.open("", [], [Menu.button("Annuler", leave_calibration)], {"top": 0.9, "keyboard": false, "cancel": leave_calibration})
	start_calibration_step(false)


func leave_calibration() -> void:
	player.stop()
	open_calibration_menu(calibration_in_game)


func start_calibration_step(visual: bool) -> void:
	calibration_visual = visual
	player.stream = make_metronome(not visual)
	calibration_taps.clear()
	calibration_playing = false
	song_time = -2.0 if visual else -0.5  # le temps de lire la nouvelle consigne
	feedback_age = 1.0
	state = State.CALIBRATING


## Le clic numéro n (à partir de 1) sonne à n * CLICK_PERIOD.
func make_metronome(audible: bool) -> AudioStreamWAV:
	var rate := 44100
	var clicks := COUNT_IN + CALIBRATION_TAPS
	var data := PackedByteArray()
	data.resize(int((clicks + 1) * CLICK_PERIOD * rate) * 2)
	for n in range(1, clicks + 1 if audible else 0):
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
	calibration_ok = false
	measure_calibration()
	if calibration_ok or not calibration_message.is_empty():
		open_calibration_result()


func measure_calibration() -> void:
	calibration_message = ""
	if calibration_taps.size() < MIN_TAPS:
		calibration_message = "Pas assez d'appuis : %d sur %d" % [calibration_taps.size(), CALIBRATION_TAPS]
		return
	# La médiane ignore les quelques appuis ratés, contrairement à la moyenne.
	var center := median(calibration_taps.values())
	var spread := median(calibration_taps.values().map(func(e: float) -> float: return absf(e - center)))
	if spread > MAX_SPREAD:
		calibration_message = "Appuis trop irréguliers pour une mesure fiable"
		return
	if not calibration_visual:
		calibration_sound_tap = center
		start_calibration_step(true)
		return
	set_delays(calibration_sound_tap, calibration_sound_tap - center)
	calibration_ok = true
	calibration_message = "Calibration enregistrée"


func open_calibration_result() -> void:
	state = State.CALIBRATED
	var lines := [{"text": calibration_message, "color": COLOR_GOOD if calibration_ok else COLOR_MISS, "size": 21}]
	if calibration_ok:
		lines.append({"text": "Délai du son : %+d ms" % roundi(sound_delay * 1000), "color": Color.WHITE})
		lines.append({"text": "Délai du clavier : %+d ms" % roundi((offset - sound_delay) * 1000), "color": Color.WHITE})
	else:
		lines.append({"text": "Le réglage précédent est conservé", "color": Color.GRAY})
	menu.open("Calibration", lines, [Menu.button("Continuer", leave_calibration), Menu.button("Recommencer", start_calibration)],
			{"top": 0.62, "lock": 1.0, "cancel": leave_calibration, "selected": 0 if calibration_ok else 1})


func median(values: Array) -> float:
	var sorted := values.duplicate()
	sorted.sort()
	var middle := sorted.size() / 2
	return sorted[middle] if sorted.size() % 2 == 1 else (sorted[middle - 1] + sorted[middle]) / 2.0


func start(chart_path: String) -> void:
	var chart: Variant = JSON.parse_string(FileAccess.get_file_as_string(chart_path))
	if not (chart is Dictionary and chart.has("notes") and chart.has("audio")):
		error_text = "Fichier de notes illisible : %s" % chart_path.get_file()
		return
	if not chart.notes is Dictionary:  # analysé avant l'ajout des difficultés
		analyze_file(ProjectSettings.globalize_path(chart_path.get_base_dir().path_join(chart.audio)))
		return
	var stream := load_stream(chart_path.get_base_dir().path_join(chart.audio))
	if stream == null:
		error_text = "Musique illisible : %s" % chart.audio
		return
	error_text = ""
	player.stream = stream
	notes = chart.notes[LEVELS[level]]
	travel = LEVEL_TRAVEL[level]
	beat = 60.0 / chart.bpm
	first_beat = chart.start
	for i in notes.size():
		notes[i].dir = int(notes[i].dir)
		notes[i].done = false
		notes[i].missed = false
	next_note = 0
	song_time = -LEAD_IN
	music_started = false
	music_from = 0.0
	ending = false
	stage = 0.0
	stage_speed = 0.8
	perfects = 0
	goods = 0
	misses = 0
	combo = 0
	best_combo = 0
	errors.clear()
	effects.clear()
	core.clear()
	feedback_age = 1.0
	state = State.PLAYING
	menu.close()


func _process(delta: float) -> void:
	feedback_age += delta
	volume_age += delta
	background.delay = sound_delay
	background.combo = combo if state in [State.PLAYING, State.PAUSED] else 0
	stage = move_toward(stage, 1.0 if state == State.PLAYING and not ending else 0.0, stage_speed * delta)
	preview.want(songs[selected] if state == State.MENU and focused and not silent_menu and not songs.is_empty() else "")
	menu.note = ""
	if state == State.MENU:
		var advice := "Une calibration est conseillée" if needs_calibration else ""
		menu.note = error_text if error_text else advice
		menu.note_color = COLOR_MISS if error_text else COLOR_PERFECT
	if state == State.ANALYZING and not analysis.is_alive():
		finish_analysis()
	if state == State.CALIBRATING:
		calibration_playing = update_time(delta, calibration_playing, 0.0)
	elif state == State.PLAYING:
		music_started = update_time(delta, music_started, music_from)
		while next_note < notes.size() and (notes[next_note].done or judged_time() > notes[next_note].t + GOOD):
			if not notes[next_note].done:
				miss(notes[next_note])
			next_note += 1
		# Le joueur entend la fin avec un délai : on attend que tout soit jugé.
		if music_started and not player.playing and next_note >= notes.size():
			ending = true
			stage_speed = 1.0
			if stage <= 0:
				open_results()
	queue_redraw()


## Présence du terrain de jeu, adoucie pour les fondus.
func stage_fade() -> float:
	return smoothstep(0, 1, stage)


## Suit la position réelle de l'audio : additionner les delta finirait par dériver.
## Lance la musique à la position `from` ; renvoie si elle a été lancée.
func update_time(delta: float, started: bool, from: float) -> bool:
	if player.playing:
		var t := player.get_playback_position() + AudioServer.get_time_since_last_mix() - AudioServer.get_output_latency()
		song_time = maxf(song_time, t)  # le calcul peut reculer de quelques ms
		return started
	song_time += delta
	if started or song_time < from:
		return started
	song_time = from
	if from < player.stream.get_length():
		player.play(from)
	return true


## Instant du morceau que le joueur entend. Sert à l'affichage : les notes touchent le cercle
## au moment où le son arrive aux oreilles.
func heard_time() -> float:
	return song_time - sound_delay


## Instant du morceau auquel correspond un appui reçu maintenant.
func judged_time() -> float:
	return song_time - offset


func hit(dir: int) -> void:
	core.push(dir)
	var best := -1
	for i in range(next_note, notes.size()):
		if notes[i].t > judged_time() + GOOD:
			break
		if not notes[i].done and notes[i].dir == dir and (best < 0 or absf(notes[i].t - judged_time()) < absf(notes[best].t - judged_time())):
			best = i
	if best < 0 or absf(notes[best].t - judged_time()) > GOOD:
		combo = 0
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
	core.absorb(dir, 1.0 if absf(error) <= PERFECT else 0.55)
	effects.burst(get_viewport_rect().size / 2 + DIRECTIONS[dir] * RING, DIRECTIONS[dir], COLORS[dir], 16 if absf(error) <= PERFECT else 7)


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
	self_modulate.a = 1.0
	if state in [State.PLAYING, State.PAUSED]:
		if stage > 0:
			self_modulate.a = stage_fade()
			draw_game(size)
	elif state == State.CALIBRATING:
		draw_calibration(size)
	elif state == State.ANALYZING:
		draw_analysis(size)
	if state in [State.PLAYING, State.CALIBRATING] and volume_age < 1.5:
		draw_string(ThemeDB.fallback_font, Vector2(0, size.y - 24), "Volume : %d %%" % roundi(volume * 100), HORIZONTAL_ALIGNMENT_RIGHT, size.x - 24, 14, Color.GRAY)


func draw_analysis(size: Vector2) -> void:
	text_line("Analyse en cours", size.y * 0.35, 32, COLOR_PERFECT)
	text_line(analyzed_path.get_file(), size.y * 0.45, 18)
	var bar := Rect2(size.x * 0.3, size.y * 0.55, size.x * 0.4, 14)
	draw_rect(bar, Color("2b3044"))
	draw_rect(Rect2(bar.position, Vector2(bar.size.x * analyzer.progress, bar.size.y)), COLOR_PERFECT)


func draw_game(size: Vector2) -> void:
	var center := size / 2
	for dir in 4:
		var edge := center + DIRECTIONS[dir] * (RING + NOTE_RADIUS)
		draw_line(edge, center + DIRECTIONS[dir] * note_distance(heard_time() + travel, size), Color(COLORS[dir], 0.12), 4)
	# Progression du morceau : une ligne fine tout en bas, loin des notes.
	var done := clampf(song_time / player.stream.get_length(), 0, 1)
	draw_line(Vector2(0, size.y - 1.5), Vector2(size.x, size.y - 1.5), Color(1, 1, 1, 0.06), 3)
	draw_line(Vector2(0, size.y - 1.5), Vector2(size.x * done, size.y - 1.5), Color(0.7, 0.76, 1.0, 0.45), 3)
	draw_beats(center, size)
	for i in range(maxi(next_note - 10, 0), notes.size()):
		var note: Dictionary = notes[i]
		var ahead: float = note.t - heard_time()
		if ahead > travel:
			break
		if note.done or ahead < -0.3:
			continue
		var place: Vector2 = center + DIRECTIONS[note.dir] * note_distance(note.t, size)
		var fade := clampf((travel - ahead) * 6, 0, 1) * clampf(1 + ahead / 0.3, 0, 1)
		var color := Color("3a4056") if note.missed else COLORS[note.dir]
		if not note.missed:  # traînée derrière la note
			var tail: Vector2 = DIRECTIONS[note.dir] * NOTE_RADIUS
			var side := tail.orthogonal() * 0.8
			draw_polygon(PackedVector2Array([place + side, place + tail * 2.6, place - side]),
					PackedColorArray([Color(color, 0.35 * fade), Color(color, 0), Color(color, 0.35 * fade)]))
		draw_circle(place, NOTE_RADIUS, Color(color, fade), true, -1, true)
		draw_arrow(place, note.dir, 9, Color(Color("14161f"), fade))
	var pulse := pow(maxf(0.0, 1.0 - feedback_age * 4.0), 2)
	draw_string(ThemeDB.fallback_font, center + Vector2(-RING, 9 + 3 * pulse), str(combo), HORIZONTAL_ALIGNMENT_CENTER, RING * 2, roundi((27 + 10 * pulse) * (1.0 if combo < 100 else 0.75)))
	if feedback_age < 0.4:
		draw_string(ThemeDB.fallback_font, center + Vector2(-RING, 28), feedback, HORIZONTAL_ALIGNMENT_CENTER, RING * 2, 12, feedback_color)


## Un cercle se referme sur celui du joueur à chaque temps, à la vitesse des notes. Il relie les
## quatre directions : la note la plus proche du centre par rapport à lui est la prochaine.
func draw_beats(center: Vector2, size: Vector2) -> void:
	var number := ceili((heard_time() - first_beat) / beat)
	while first_beat + number * beat < heard_time() + travel:
		var t := first_beat + number * beat
		var near := 1 - (t - heard_time()) / travel
		var radius := note_distance(t, size)
		var color := Color("aab4d8")
		# Cercle à peine visible, pour ne pas hypnotiser ; repère plus net au croisement des axes.
		draw_arc(center, radius, 0, TAU, 96, Color(color, 0.06 * minf(near * 3, 1)), 1.5, true)
		# Le repère s'efface avant les cibles, pour laisser leur contour net.
		var clear_of_target := clampf((radius - RING - NOTE_RADIUS) / 20, 0, 1)
		for direction in DIRECTIONS:
			var angle := direction.angle()
			var reach := minf(26 / radius, PI / 4)
			draw_arc(center, radius, angle - reach, angle + reach, 12, Color(color, 0.3 * minf(near * 3, 1) * clear_of_target), 2, true)
		number += 1


## Triangle qui pointe vers le côté `dir`, comme la flèche du clavier.
func draw_arrow(place: Vector2, dir: int, radius: float, color: Color) -> void:
	var forward := DIRECTIONS[dir] * radius
	var side := forward.orthogonal() * 0.9
	draw_colored_polygon(PackedVector2Array([place + forward, place - forward * 0.6 + side, place - forward * 0.6 - side]), color)


func draw_calibration(size: Vector2) -> void:
	var pulse := maxf(0.0, 1.0 - feedback_age * 5.0)
	var center := size * Vector2(0.5, 0.63)
	text_line("Calibration %d / 2" % (2 if calibration_visual else 1), size.y * 0.13, 34, COLOR_PERFECT)
	if calibration_visual:
		text_line("Sans son : tape Espace quand le cercle blanc touche celui du centre", size.y * 0.22, 19)
		text_line("Regarde les %d premiers passages, puis tape" % COUNT_IN, size.y * 0.28, 16, Color.GRAY)
		for n in range(1, COUNT_IN + CALIBRATION_TAPS + 1):
			var ahead := n * CLICK_PERIOD - song_time
			if ahead >= 0 and ahead < 1.5 * CLICK_PERIOD:
				var color := Color.GRAY if n <= COUNT_IN else Color.WHITE
				draw_arc(center, 40 + 140 * ahead / CLICK_PERIOD, 0, TAU, 96, Color(color, 1 - ahead / CLICK_PERIOD / 1.5), 4, true)
	else:
		text_line("Écoute les %d premiers clics, puis tape Espace sur chaque clic aigu" % COUNT_IN, size.y * 0.22, 19)
		text_line("Fie-toi au son, pas à l'écran", size.y * 0.28, 16, Color.GRAY)
	draw_circle(center, 40, Color("2b3044").lerp(COLOR_PERFECT, pulse))
	draw_string(ThemeDB.fallback_font, center + Vector2(-40, 8), "%d / %d" % [calibration_taps.size(), CALIBRATION_TAPS], HORIZONTAL_ALIGNMENT_CENTER, 80, 15)


## Distance au centre : la note touche le cercle à l'instant exact où il faut appuyer.
## Même distance dans les quatre directions, donc même vitesse partout.
func note_distance(t: float, size: Vector2) -> float:
	return RING + (t - heard_time()) / travel * (size.y / 2 - RING)


func text_line(text: String, y: float, font_size: int, color := Color.WHITE) -> void:
	var font := ThemeDB.fallback_font
	var width := get_viewport_rect().size.x
	# Un texte trop long, comme certains titres, rétrécit pour tenir dans l'écran.
	var needed := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	if needed > width - 80:
		font_size = maxi(12, floori(font_size * (width - 80) / needed))
	draw_string(font, Vector2(0, y), text, HORIZONTAL_ALIGNMENT_CENTER, width, font_size, color)

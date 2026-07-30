extends AudioStreamPlayer
## Extrait du morceau choisi, joué en boucle dans le menu. Il commence au passage le plus dense,
## au début d'une mesure, et apparaît et disparaît en fondu.

const LENGTH := 15.0
const WAIT := 0.45  # on ne charge rien tant que le joueur fait défiler les titres
const LOUDNESS := 0.6

var song := ""  # fichier de notes voulu, vide pour le silence
var loaded := false
var wait := 0.0
var gain := 0.0
var from := 0.0


func want(path: String) -> void:
	if path != song:
		song = path
		loaded = false
		wait = WAIT


func _process(delta: float) -> void:
	if loaded and (not playing or get_playback_position() > from + LENGTH):
		loaded = false
		wait = WAIT
	gain = move_toward(gain, 1.0 if loaded else 0.0, delta * (1.5 if loaded else 4.0))
	volume_db = linear_to_db(maxf(gain * gain * LOUDNESS, 0.00001))
	if loaded:
		return
	wait -= delta
	if gain <= 0:
		if playing:
			stop()
		if song and wait <= 0:
			launch()


func launch() -> void:
	var chart: Variant = JSON.parse_string(FileAccess.get_file_as_string(song))
	stream = null
	if chart is Dictionary and chart.has("audio"):
		stream = get_parent().load_stream(song.get_base_dir().path_join(chart.audio))
	if stream == null:
		song = ""
		return
	from = busiest(chart)
	play(from)
	loaded = true


func busiest(chart: Dictionary) -> float:
	if not chart.notes is Dictionary:
		return 0.3 * stream.get_length()
	var notes: Array = chart.notes.normal
	var best := 0
	var start := 0.0
	var last := 0
	for first in notes.size():
		while last < notes.size() and notes[last].t < notes[first].t + LENGTH:
			last += 1
		if last - first > best:
			best = last - first
			start = notes[first].t
	var bar: float = 4 * 60.0 / chart.bpm
	return maxf(chart.start + floorf((start - chart.start) / bar) * bar, 0)

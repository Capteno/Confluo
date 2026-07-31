class_name SongAnalyzer
extends RefCounted
## Transforme une musique en notes à jouer, directement dans le jeu.
##
## 1. Décoder la musique et calculer son spectre au fil du temps.
## 2. Mesurer les attaques (SuperFlux) : partout, dans le grave, le médium et l'aigu.
## 3. En déduire une grille régulière en doubles croches.
## 4. Composer des phrases de 4 mesures : motif A, motif B plus syncopé, motif A, variation.
## 5. Donner une direction à chaque note selon le registre qui domine.
##
## On suppose un tempo constant et des mesures à 4 temps.
## analyze() est long : l'appeler depuis un Thread et suivre `progress`.

enum Dir { LEFT, RIGHT, UP, DOWN }
enum { ALL, LOW, MID, HIGH }

const WINDOW := 1024
const HOP := 256
const BANDS := 64
const CHUNK := 128  # fenêtres calculées par tâche, nombre pair
const ATTACK_POSITION := 0.55  # où se trouve l'attaque dans la fenêtre qui la détecte
const LOW_LIMIT := 150.0  # Hz
const HIGH_LIMIT := 2500.0

const BAR := 16  # doubles croches par mesure
const PHRASE := 4  # mesures par phrase
# density : notes par seconde, en moyenne. gap : secondes entre deux notes.
# syncopation : bonus aux notes hors des temps. grid : cases utilisables (4 = que les temps,
# 2 = croches, 1 = doubles croches). together : des notes plus proches que cela, en secondes,
# arrivent du même côté ; à un quart de temps d'écart, c'est toujours le cas. figures : directions composées en
# figures variées, voir la partie 6.
const DIFFICULTIES := {
	"easy": {"density": 1.2, "gap": 0.4, "syncopation": 0.0, "grid": 2, "together": 0.3, "figures": false},
	"normal": {"density": 2.3, "gap": 0.2, "syncopation": 0.15, "grid": 1, "together": 0.3, "figures": false},
	"hard": {"density": 3.8, "gap": 0.13, "syncopation": 0.25, "grid": 1, "together": 0.2, "figures": true},
}
const SILENCE := 0.12  # en dessous de cette force, il n'y a pas de son à taper
const REGISTER_SHARES := [0.28, 0.46, 0.26]  # part visée des notes graves, médium, aiguës
# Une figure est une suite de groupes ; chaque groupe est joué du même côté.
const FIGURES := [[1, 1, 1, 1], [1, 1, 2], [2, 2, 4], [4, 2, 2], [3, 3, 2], [4, 4], [2, 2], [3, 2], [2, 3], [4], [3], [2]]
const QUICK := 0.3  # secondes : des notes plus proches que cela s'enchaînent dans une même figure
const SINGLES_BONUS := 0.3  # plus c'est grand, plus il y a de 1-1-1-1
const SINGLES_EVERY := 2  # mesures entre deux figures 1-1-1-1 ou 1-1-2, au moins
const LONGEST := 4  # notes de suite du même côté, au plus
# Durée dans la note de difficulté, en secondes.
const USUAL_LENGTH := 180.0
const LONGEST_REST := 2.0  # une pause ne compte pas pour plus que cela
const LENGTH_WEIGHT := 0.15  # doubler la durée ajoute 11 % ; 0 pour l'ignorer
const SAME_PHRASE := 0.95  # ressemblance à partir de laquelle deux phrases partagent leurs motifs

var progress := 0.0
var cancelled := false
var error := ""

var _samples: PackedVector2Array
var _rate := 0.0  # fréquence après réduction de moitié
var _frames := 0
var _window: PackedFloat64Array
var _reverse: PackedInt32Array
var _cos: PackedFloat64Array
var _sin: PackedFloat64Array
var _band_edges: PackedInt32Array
var _band_group: PackedInt32Array
var _levels: PackedFloat32Array  # _frames x BANDS
var _peak := 0.0
var _chunks: Array = []
var _mutex := Mutex.new()
var _side := Dir.LEFT  # prochaine direction d'une note médium
var _flux: Array[PackedFloat32Array] = []  # indexé par ALL, LOW, MID, HIGH


## Note de difficulté d'une liste de notes, en étoiles : notes par seconde, plus changements de côté
## par seconde, plus changements rapides (à QUICK ou moins), qui comptent donc deux fois. Un morceau
## plus long que USUAL_LENGTH vaut un peu plus, un plus court un peu moins ; les pauses comptent peu.
static func rate(notes: Array) -> float:
	if notes.size() < 2:
		return 0.0
	var effort := float(notes.size())
	var played := 0.0
	for i in range(1, notes.size()):
		var gap: float = notes[i].t - notes[i - 1].t
		played += minf(gap, LONGEST_REST)
		if notes[i].dir != notes[i - 1].dir:
			effort += 2.0 if gap <= QUICK else 1.0
	return effort / maxf(notes[-1].t - notes[0].t, 1) * pow(played / USUAL_LENGTH, LENGTH_WEIGHT)


## Renvoie { bpm, start, on_grid, notes: { easy, normal, hard } } où chaque niveau est une
## liste de { t, force, dir }, ou un dictionnaire vide et `error`.
func analyze(stream: AudioStream) -> Dictionary:
	if not _decode(stream):
		return {}
	_prepare_tables()
	_run_tasks(_spectrum_task, 0.15, 0.8)
	if cancelled:
		return {}
	_levels = PackedFloat32Array()
	for chunk: PackedFloat32Array in _chunks:
		_levels.append_array(chunk)
	_samples = PackedVector2Array()
	_run_tasks(_flux_task, 0.8, 0.9)
	if cancelled:
		return {}
	_flux = []
	for group in 4:
		var line := PackedFloat32Array()
		for chunk: Array in _chunks:
			line.append_array(chunk[group])
		_flux.append(line)
	_chunks = []
	var chart := _make_chart()
	progress = 1.0
	return chart


# --- 1. Décodage et spectre ---


func _decode(stream: AudioStream) -> bool:
	var playback := stream.instantiate_playback()
	var mix_rate := AudioServer.get_mix_rate()
	var total := int(stream.get_length() * mix_rate)
	_samples = PackedVector2Array()
	playback.start()
	while _samples.size() < total and not cancelled:
		var part := playback.mix_audio(1.0, mini(1 << 16, total - _samples.size()))
		if part.is_empty():
			break
		_samples.append_array(part)
		progress = 0.15 * _samples.size() / total
	playback.stop()
	_rate = mix_rate / 2
	_frames = (_samples.size() / 2 - WINDOW) / HOP
	_frames -= _frames % 2
	if _samples.size() < 10 * mix_rate and not cancelled:
		error = "Musique trop courte ou illisible (10 s minimum)"
	return error.is_empty() and not cancelled


func _prepare_tables() -> void:
	var bits := roundi(log(WINDOW) / log(2))
	_window.resize(WINDOW)
	_reverse.resize(WINDOW)
	for i in WINDOW:
		_window[i] = 0.5 - 0.5 * cos(TAU * i / WINDOW)
		var r := 0
		for b in bits:
			r |= ((i >> b) & 1) << (bits - 1 - b)
		_reverse[i] = r
	_cos.resize(WINDOW / 2)
	_sin.resize(WINDOW / 2)
	for i in WINDOW / 2:
		_cos[i] = cos(TAU * i / WINDOW)
		_sin[i] = -sin(TAU * i / WINDOW)

	# Bandes espacées comme l'oreille (échelle mel).
	var bin_width := _rate / WINDOW
	var top := 2595 * log(1 + minf(_rate / 2, 11000) / 700) / log(10)
	_band_edges.append(1)
	for b in range(1, BANDS + 1):
		var hz := 700 * (pow(10, top * b / BANDS / 2595) - 1)
		_band_edges.append(maxi(roundi(hz / bin_width), _band_edges[-1] + 1))
		var center := (_band_edges[b - 1] + _band_edges[b] - 1) * bin_width / 2
		_band_group.append(LOW if center < LOW_LIMIT else (MID if center < HIGH_LIMIT else HIGH))


## Répartit les fenêtres sur tous les cœurs du processeur.
func _run_tasks(task: Callable, from: float, to: float) -> void:
	var count := ceili(float(_frames) / CHUNK)
	_chunks = []
	_chunks.resize(count)
	var group := WorkerThreadPool.add_group_task(task, count)
	while not WorkerThreadPool.is_group_task_completed(group):
		progress = lerpf(from, to, float(WorkerThreadPool.get_group_processed_element_count(group)) / count)
		OS.delay_msec(20)
	WorkerThreadPool.wait_for_group_task_completion(group)


func _store(chunk: int, value: Variant) -> void:
	_mutex.lock()
	_chunks[chunk] = value
	_mutex.unlock()


## Transformée de Fourier, deux fenêtres à la fois : l'une en partie réelle, l'autre en
## partie imaginaire.
func _spectrum_task(chunk: int) -> void:
	var samples := _samples
	var window := _window
	var reverse := _reverse
	var cosines := _cos
	var sines := _sin
	var edges := _band_edges
	var re := PackedFloat64Array()
	var im := PackedFloat64Array()
	re.resize(WINDOW)
	im.resize(WINDOW)
	var first := chunk * CHUNK
	var last := mini(first + CHUNK, _frames)
	var out := PackedFloat32Array()
	out.resize((last - first) * BANDS)
	var peak := 0.0
	for frame in range(first, last, 2):
		if cancelled:
			return
		var a := frame * HOP * 2
		var b := a + HOP * 2
		for n in WINDOW:
			var w := window[n]
			var j := reverse[n]
			var v := samples[a] + samples[a + 1]
			re[j] = (v.x + v.y) * w
			v = samples[b] + samples[b + 1]
			im[j] = (v.x + v.y) * w
			a += 2
			b += 2
		var half := 1
		while half < WINDOW:
			var stride := WINDOW / (2 * half)
			for k in half:
				var c := cosines[k * stride]
				var s := sines[k * stride]
				for p in range(k, WINDOW, 2 * half):
					var q := p + half
					var xr := re[q] * c - im[q] * s
					var xi := re[q] * s + im[q] * c
					re[q] = re[p] - xr
					im[q] = im[p] - xi
					re[p] += xr
					im[p] += xi
			half *= 2
		var row := (frame - first) * BANDS
		for band in BANDS:
			var sum_a := 0.0
			var sum_b := 0.0
			for k in range(edges[band], edges[band + 1]):
				var m := WINDOW - k
				var p1 := re[k] + re[m]
				var p2 := im[k] - im[m]
				var p3 := re[k] - re[m]
				var p4 := im[k] + im[m]
				sum_a += p1 * p1 + p2 * p2
				sum_b += p3 * p3 + p4 * p4
			var width := edges[band + 1] - edges[band]
			var level_a := sqrt(sum_a / width)
			var level_b := sqrt(sum_b / width)
			out[row + band] = level_a
			out[row + BANDS + band] = level_b
			peak = maxf(peak, maxf(level_a, level_b))
	_mutex.lock()
	_chunks[chunk] = out
	_peak = maxf(_peak, peak)
	_mutex.unlock()


# --- 2. Attaques ---


## SuperFlux : hausse de chaque bande par rapport au maximum de ses voisines juste avant,
## ce qui évite de prendre un vibrato pour une nouvelle note.
func _flux_task(chunk: int) -> void:
	var levels := _levels
	var groups := _band_group
	var scale := 10.0 / maxf(_peak, 1e-9)
	var first := chunk * CHUNK
	var last := mini(first + CHUNK, _frames)
	var out: Array[PackedFloat32Array] = []
	for group in 4:
		var line := PackedFloat32Array()
		line.resize(last - first)
		out.append(line)
	for frame in range(maxi(first, 1), last):
		var row := frame * BANDS
		var before := row - BANDS
		var sums := [0.0, 0.0, 0.0, 0.0]
		for band in BANDS:
			var reference := maxf(levels[before + band], maxf(
					levels[before + maxi(band - 1, 0)], levels[before + mini(band + 1, BANDS - 1)]))
			var level := levels[row + band]
			if level > reference:
				# Compression modérée : en décibels, les charlestons masqueraient tout.
				var rise := log((1 + scale * level) / (1 + scale * reference))
				sums[groups[band]] += rise
				sums[ALL] += rise
		for group in 4:
			out[group][frame - first] = sums[group]
	_store(chunk, out)


func _frame_to_time(frame: float) -> float:
	return (frame * HOP + ATTACK_POSITION * WINDOW) / _rate


func _time_to_frame(time: float) -> float:
	return (time * _rate - ATTACK_POSITION * WINDOW) / HOP


## Pics nets de la courbe d'attaques : [temps, forces entre 0 et 1].
func _detect_onsets(flux: PackedFloat32Array) -> Array[PackedFloat64Array]:
	var near := ceili(0.03 * _rate / HOP)
	var around := ceili(0.1 * _rate / HOP)
	var threshold := 0.07 * _percentile(flux, 0.999)
	var times := PackedFloat64Array()
	var forces := PackedFloat64Array()
	var sum := 0.0
	for i in mini(around, flux.size()):
		sum += flux[i]
	for i in range(1, flux.size() - 1):
		if i + around < flux.size():
			sum += flux[i + around]
		if i - around - 1 >= 0:
			sum -= flux[i - around - 1]
		var value := flux[i]
		if value < sum / (2 * around + 1) + threshold:
			continue
		var is_peak := true
		for j in range(maxi(i - near, 0), mini(i + near + 1, flux.size())):
			if flux[j] > value or (flux[j] == value and j < i):
				is_peak = false
				break
		if is_peak:
			# Une parabole sur trois points donne l'instant entre deux fenêtres.
			var curve := flux[i - 1] - 2 * value + flux[i + 1]
			var shift := 0.5 * (flux[i - 1] - flux[i + 1]) / curve if curve < 0 else 0.0
			times.append(_frame_to_time(i + shift))
			forces.append(value)
	var strong := maxf(_percentile(forces, 0.95), 1e-9)
	for i in forces.size():
		forces[i] = minf(forces[i] / strong, 1)
	return [times, forces]


# --- 3. Grille ---


## Durée approximative d'un temps, par autocorrélation de la courbe d'attaques.
func _rough_beat(flux: PackedFloat32Array) -> float:
	var second := _rate / HOP
	var longest := int(4 * second)
	var size := flux.size()
	var mean := 0.0
	for value in flux:
		mean += value / size
	var correlation := PackedFloat64Array()
	for lag in longest + 2:
		var total := 0.0
		for i in range(0, size - lag, 2):
			total += (flux[i] - mean) * (flux[i + lag] - mean)
		correlation.append(total / maxi(size - lag, 1))
	var best := 0.5
	var best_score := -INF
	for bpm in range(60, 200):
		var beat := 60.0 / bpm
		var score := 0.0
		for multiple in [1, 2, 3, 4]:
			var lag: float = beat * multiple * second
			var low := int(lag)
			score += lerpf(correlation[low], correlation[low + 1], lag - low)
		# Préférence douce pour les tempos courants, autour de 120.
		score *= exp(-0.5 * pow(log(bpm / 120.0) / log(2) / 0.9, 2))
		if score > best_score:
			best_score = score
			best = beat
	return best


## Les attaques tombent-elles toujours à la même phase de cette période ?
func _alignment(times: PackedFloat64Array, forces: PackedFloat64Array, period: float) -> Vector2:
	var x := 0.0
	var y := 0.0
	var speed := TAU / period
	for i in times.size():
		x += forces[i] * cos(speed * times[i])
		y += forces[i] * sin(speed * times[i])
	return Vector2(x, y)


func _best_period(times: PackedFloat64Array, forces: PackedFloat64Array, rough: float) -> float:
	var span := maxf(times[-1] - times[0], 1)
	var step := 0.03 * rough * rough / span
	var best := _search_period(times, forces, 0.96 * rough, 1.04 * rough, step)
	return _search_period(times, forces, best - step, best + step, step / 10)


func _search_period(times: PackedFloat64Array, forces: PackedFloat64Array, from: float, to: float, step: float) -> float:
	var best := from
	var best_score := -1.0
	var period := from
	while period < to and not cancelled:
		var score := 0.0
		for harmonic in [1, 2, 4]:
			score += _alignment(times, forces, period / harmonic).length()
		if score > best_score:
			best_score = score
			best = period
		period += step
	return best


## Renvoie [durée d'un temps, instant d'un temps].
func _fit_grid(times: PackedFloat64Array, forces: PackedFloat64Array) -> Array[float]:
	var beat := _best_period(times, forces, _rough_beat(_flux[ALL]))
	# Tempo lu deux fois trop lent : une grille deux fois plus fine colle alors bien mieux.
	if beat > 0.6 and _alignment(times, forces, beat / 8).length() > 1.3 * _alignment(times, forces, beat / 4).length():
		beat = _best_period(times, forces, beat / 2)
	var step := beat / 4
	var origin := _alignment(times, forces, step).angle() / TAU * step
	# Parmi les 4 doubles croches, le temps est la plus appuyée, surtout dans le grave.
	var count := int((times[-1] - origin) / beat) * 4
	var score := [0.0, 0.0, 0.0, 0.0]
	for group in [ALL, LOW]:
		var strength := _step_strength(_flux[group], origin, step, count)
		var total := 1e-9
		for value in strength:
			total += value
		for i in count:
			score[i % 4] += strength[i] / total
	return [beat, origin + score.find(score.max()) * step]


## Premier temps de la mesure : basse appuyée et changement d'harmonie.
func _find_downbeat(beat: float, origin: float) -> int:
	var count := int((_frame_to_time(_frames) - origin) / beat)
	var bass := [1e-9, 1e-9, 1e-9, 1e-9]
	var change := [1e-9, 1e-9, 1e-9, 1e-9]
	var strength := _step_strength(_flux[LOW], origin, beat, count)
	var previous := PackedFloat64Array()
	for b in count:
		var spectrum := PackedFloat64Array()
		spectrum.resize(BANDS)
		var from := clampi(roundi(_time_to_frame(origin + b * beat)), 0, _frames)
		var to := clampi(roundi(_time_to_frame(origin + (b + 1) * beat)), 0, _frames)
		for frame in range(from, to):
			for band in BANDS:
				spectrum[band] += _levels[frame * BANDS + band] / (to - from) / _peak
		if b > 0:
			var distance := 0.0
			for band in BANDS:
				distance += pow(spectrum[band] - previous[band], 2)
			change[b % 4] += sqrt(distance)
			bass[b % 4] += strength[b]
		previous = spectrum
	var best := 0
	for i in 4:
		if bass[i] / bass.max() + change[i] / change.max() > bass[best] / bass.max() + change[best] / change.max():
			best = i
	return best


## Force de l'attaque la plus proche de chaque case de la grille, entre 0 et 1.
func _step_strength(flux: PackedFloat32Array, start: float, step: float, count: int) -> PackedFloat64Array:
	var reach := minf(0.035, step / 2) * _rate / HOP
	var result := PackedFloat64Array()
	for i in count:
		var center := _time_to_frame(start + i * step)
		var best := 0.0
		for frame in range(maxi(floori(center - reach), 0), mini(ceili(center + reach) + 1, flux.size())):
			best = maxf(best, flux[frame])
		result.append(best)
	var strong := maxf(_percentile(result, 0.95), 1e-9)
	for i in count:
		result[i] = minf(result[i] / strong, 1)
	return result


# --- 4. Motifs ---


func _make_chart() -> Dictionary:
	var onsets := _detect_onsets(_flux[ALL])
	var times := onsets[0]
	if times.size() < 16:
		error = "Pas assez de rythme détecté dans cette musique"
		return {}
	var grid := _fit_grid(times, onsets[1])
	var beat := grid[0]
	var step := beat / 4
	var origin := grid[1] + _find_downbeat(beat, grid[1]) * beat
	# Première mesure : celle qui contient la première attaque.
	var start := origin + floorf((times[0] - origin + step / 2) / (4 * beat)) * 4 * beat
	var bars := ceili((times[-1] - start + step / 2) / (4 * beat))
	var strength := _step_strength(_flux[ALL], start, step, bars * BAR)
	var registers: Array[PackedFloat64Array] = []
	for group in [LOW, MID, HIGH]:
		registers.append(_step_strength(_flux[group], start, step, bars * BAR))

	var notes := {}
	for level: String in DIFFICULTIES:
		notes[level] = []
		for note in _compose(strength, registers, step, DIFFICULTIES[level]):
			var time: float = start + note.step * step
			if time >= 0:
				notes[level].append({"t": snappedf(time, 0.0001), "force": snappedf(strength[note.step], 0.01), "dir": note.dir})
	var aligned := 0
	for time in times:
		var position := (time - start) / step
		if absf(position - roundf(position)) * step < 0.03:
			aligned += 1
	return {"bpm": 60 / beat, "start": start, "on_grid": float(aligned) / times.size(), "notes": notes}


## Renvoie la liste des notes { step, dir }.
func _compose(strength: PackedFloat64Array, registers: Array[PackedFloat64Array], step: float, rules: Dictionary) -> Array:
	var gap := maxi(1, ceili(rules.gap / step - 1e-6))
	_side = Dir.LEFT
	var bars := strength.size() / BAR
	var loudness := maxf(_mean(strength), 1e-9)
	var usual := _balance_registers(strength, registers)
	var known := []  # { profile, a, b } des phrases déjà composées
	var notes := []
	for first in range(0, bars, PHRASE):
		var size := mini(PHRASE, bars - first)
		var part := strength.slice(first * BAR, (first + size) * BAR)
		# Remet à niveau les passages doux, sinon une intro calme n'aurait aucune note.
		var level := clampf(_percentile(part, 0.95), 0.2, 1)
		var energy := clampf(_mean(part) / loudness, 0.6, 1.3)
		var count := maxi(roundi(rules.density * BAR * step * energy), 1)
		var profile := _average_bar(strength, first, size, level)
		var motif: Variant = null
		for other in known:
			if _similarity(profile, other.profile) >= SAME_PHRASE:
				motif = other
		if motif == null:
			var colors := _register_bars(registers, usual, first, size)
			motif = {
				"profile": profile,
				"index": known.size(),
				"uses": 0,
				"a": _directions(_choose_steps(profile, count, gap, rules, false), colors),
				"b": _directions(_choose_steps(profile, count + 1, gap, rules, true), colors),
			}
			known.append(motif)
		for b in size:
			var bar := _average_bar(strength, first + b, 1, level)
			var played: Dictionary = motif.a if b % 2 == 0 else motif.b
			if b == PHRASE - 1:  # la dernière mesure suit ses propres sons : c'est la variation
				played = _directions(_choose_steps(bar, count + 1, gap, rules, false),
						_register_bars(registers, usual, first + b, 1))
			for place: int in played:
				if bar[place] >= SILENCE:
					_add_note(notes, {"step": (first + b) * BAR + place, "dir": played[place].dir, "other": played[place].other, "motif": motif.index, "use": motif.uses}, gap, strength)
		motif.uses += 1
	var together := maxi(1, floori(rules.together / step))
	if rules.figures:
		_compose_figures(notes, together, maxi(1, floori(QUICK / step)), strength)
	else:
		_join_close_notes(notes, together)
	return notes


## Deux motifs différents peuvent se toucher à la barre de mesure : on garde le plus fort.
func _add_note(notes: Array, note: Dictionary, gap: int, strength: PackedFloat64Array) -> void:
	if not notes.is_empty() and note.step - notes[-1].step < gap:
		if strength[note.step] <= strength[notes[-1].step]:
			return
		notes.pop_back()
	notes.append(note)


## Cases d'une mesure à jouer : les sons forts, avec des appuis et des contretemps.
func _choose_steps(profile: PackedFloat64Array, count: int, gap: int, rules: Dictionary, syncopated: bool) -> Array[int]:
	var order := []
	for i in BAR:
		if profile[i] < SILENCE or i % int(rules.grid) != 0:
			continue
		var bonus: float = rules.syncopation
		var weight := 0.2 if i % 4 == 0 else bonus
		if syncopated:  # favorise les doubles croches décalées, puis les contretemps
			weight = 0.0 if i % 4 == 0 else (4 * bonus if i % 2 == 1 else 2 * bonus)
		if i == 0:
			weight = 1.0  # le début de mesure sert de repère
		order.append([profile[i] + weight, i])
	order.sort_custom(func(x: Array, y: Array) -> bool: return x[0] > y[0] or (x[0] == y[0] and x[1] < y[1]))
	var kept: Array[int] = []
	for item in order:
		if kept.size() >= count:
			break
		# Distance circulaire, car le motif s'enchaîne avec lui-même.
		if kept.all(func(k: int) -> bool: return mini(absi(k - item[1]), BAR - absi(k - item[1])) >= gap):
			kept.append(item[1])
	kept.sort()
	return kept


# --- 5. Directions ---


## Grave en bas, aigu en haut, médium à gauche et à droite en alternance. `other` est la direction
## du deuxième registre le plus présent, pour les files trop longues.
func _directions(steps: Array[int], colors: Array[PackedFloat64Array]) -> Dictionary:
	var result := {}
	for place in steps:
		var low := colors[0][place]
		var mid := colors[1][place]
		var high := colors[2][place]
		var half := Dir.LEFT if place % 8 < 4 else Dir.RIGHT
		if low >= mid and low >= high:
			result[place] = {"dir": Dir.DOWN, "other": Dir.UP if high >= mid else half}
		elif high >= mid:
			result[place] = {"dir": Dir.UP, "other": Dir.DOWN if low >= mid else half}
		else:
			result[place] = {"dir": _side, "other": Dir.DOWN if low >= high else Dir.UP}
			_side = Dir.RIGHT if _side == Dir.LEFT else Dir.LEFT
	return result


## Donne la même direction aux notes qui s'enchaînent vite : le joueur voit une file, dont l'ordre
## est évident, au lieu de comparer plusieurs côtés.
func _join_close_notes(notes: Array, together: int) -> void:
	var first := 0
	while first < notes.size():
		var end := _chain_end(notes, first, together)
		_share_direction(notes, first, end)
		first = end


## Fin de la suite de notes espacées de `reach` cases au plus.
func _chain_end(notes: Array, first: int, reach: int) -> int:
	var end := first + 1
	while end < notes.size() and notes[end].step - notes[end - 1].step <= reach:
		end += 1
	return end


## La direction la plus fréquente du groupe l'emporte, ou celle de la première note à égalité.
func _share_direction(notes: Array, from: int, to: int) -> void:
	var votes := [0, 0, 0, 0]
	for i in range(from, to):
		votes[notes[i].dir] += 1
	var winner: int = notes[from].dir
	for dir in 4:
		if votes[dir] > votes[winner]:
			winner = dir
	for i in range(from, to):
		notes[i].dir = winner


## Niveau de référence de chaque registre, réglé pour qu'un morceau très grave ou très aigu
## utilise quand même toutes les directions.
func _balance_registers(strength: PackedFloat64Array, registers: Array[PackedFloat64Array]) -> Array[float]:
	var usual: Array[float] = []
	for register in registers:
		usual.append(maxf(_mean(register), 1e-3))
	for turn in 30:
		var shares := [1.0, 1.0, 1.0]
		var total := 3.0
		for i in strength.size():
			if strength[i] < 0.3:
				continue
			var best := 0
			for r in [1, 2]:
				if registers[r][i] / usual[r] > registers[best][i] / usual[best]:
					best = r
			shares[best] += 1
			total += 1
		for r in 3:
			usual[r] *= pow(shares[r] / total / REGISTER_SHARES[r], 0.2)
	return usual


## Force moyenne de chaque registre sur une mesure, par rapport à son niveau habituel.
func _register_bars(registers: Array[PackedFloat64Array], usual: Array[float], first: int, size: int) -> Array[PackedFloat64Array]:
	var result: Array[PackedFloat64Array] = []
	for r in registers.size():
		result.append(_average_bar(registers[r], first, size, usual[r]))
	return result


# --- 6. Figures ---


## Compose les directions en figures : 1-1-1-1, 2-2-4, 3-3-2... Une phrase qui revient garde les
## siennes, puis les rejoue en miroir ; elle en change toutes les quatre reprises.
func _compose_figures(notes: Array, together: int, quick: int, strength: PackedFloat64Array) -> void:
	# last, before : côtés des deux derniers groupes. run : notes de suite du côté last.
	# pair_from : case depuis laquelle on alterne entre ces deux mêmes côtés.
	var state := {"last": -1, "before": -1, "run": 0, "last_from": 0, "pair_from": 0, "counts": [0, 0, 0, 0], "section": -1}
	var singles_bar := -SINGLES_EVERY  # dernière mesure qui contient une figure 1-1-1-1 ou 1-1-2
	var first := 0
	while first < notes.size():
		var end := _chain_end(notes, first, quick)
		var linked := false  # le groupe suit le précédent de près : il doit changer de côté
		while first < end:
			var figure := _pick_figure(notes, first, _figure_limit(notes, first, end, together), together, singles_bar)
			if figure.size() > 1 and figure[0] == 1:
				singles_bar = notes[first].step / BAR
			var turn := _random(notes[first], 1) < 0.3  # 1-1-1-1 : tour des quatre côtés ou aller-retour
			var path: Array[int] = []
			for size: int in figure:
				var side: int
				if size == 1 and path.size() > 0:
					side = _next_single(notes[first], path, turn)
				else:
					side = _best_side(notes, first, first + size, state, linked, strength)
				path.append(side)
				for i in range(first, first + size):
					notes[i].dir = side
				_remember(state, side, size, notes[first].step)
				first += size
				linked = true


## Une figure s'arrête si possible à la barre de mesure : les mesures qui reviennent se ressemblent.
func _figure_limit(notes: Array, first: int, end: int, together: int) -> int:
	var next := first + 1
	while next < end and notes[next].step / BAR == notes[first].step / BAR:
		next += 1
	var enough := next - first >= 2 and end - next >= 2
	if next < end and enough and notes[next].step - notes[next - 1].step > together and notes[next + 1].step / BAR == notes[next].step / BAR:
		return next
	return end


## Choisit la figure qui commence à la note `first`. Les changements de côté tombent si possible sur
## un temps, et une note rapide n'est seule que dans un 1-1-1-1 ou un 1-1-2.
func _pick_figure(notes: Array, first: int, end: int, together: int, singles_bar: int) -> Array:
	var left := end - first
	if left == 1:
		return [1]
	var best := []
	var top := -INF
	for k in FIGURES.size():
		var figure: Array = FIGURES[k]
		var at := first
		var ok := true
		var on_beat := 0.0
		var changes := 0
		for size: int in figure:
			at += size
			if at < end:
				ok = ok and notes[at].step - notes[at - 1].step > together
				on_beat += 1.0 if notes[at].step % 4 == 0 else 0.0
				changes += 1
			elif at > end:
				ok = false
				break
		if not ok or end - at == 1:
			continue
		var score := _random(notes[first], 10 + k) + 0.5 * on_beat / maxi(changes, 1) + 0.12 * figure.size()
		if figure[0] == 1:
			score += SINGLES_BONUS if figure.size() == 4 else 0.0
			var start: int = notes[first].step
			var regular := range(1, 4).all(func(i: int) -> bool: return notes[first + i].step == start + 2 * i)
			if not regular or start % 4 != 0 or start / BAR - singles_bar < SINGLES_EVERY:
				continue
		if score > top:
			top = score
			best = figure
	if not best.is_empty():
		return best
	# Notes trop serrées pour une figure : le plus petit groupe que l'on peut couper.
	for size in range(2, left - 1):
		if notes[first + size].step - notes[first + size - 1].step > together:
			return [size]
	return [left]


## Suite d'un 1-1-1-1 : gauche-droite-gauche-droite, ou un tour comme gauche-haut-droite-bas.
func _next_single(note: Dictionary, path: Array[int], turn: bool) -> int:
	if path.size() >= 2:
		return _opposite(path[-2]) if turn else path[-2]
	var across: bool = path[0] in [Dir.UP, Dir.DOWN]
	if not across and not turn:
		return _opposite(path[0])
	var second := _random(note, 2) < 0.5
	if across:
		return Dir.LEFT if second != _mirrored(note) else Dir.RIGHT
	return Dir.UP if second else Dir.DOWN


## Le registre du son propose un côté, surtout en début de mesure et sur les sons forts ; on évite
## les côtés déjà très utilisés et les allers-retours qui durent.
func _best_side(notes: Array, from: int, to: int, state: Dictionary, linked: bool, strength: PackedFloat64Array) -> int:
	var note: Dictionary = notes[from]
	if state.section != note.step / (BAR * 2):
		state.section = note.step / (BAR * 2)
		state.counts = [0, 0, 0, 0]
	var used: int = state.counts[0] + state.counts[1] + state.counts[2] + state.counts[3]
	var accent := 1.6 if note.step % BAR == 0 or strength[note.step] > 0.8 else 1.0
	var best := 0
	var top := -INF
	for side in 4:
		var plain := _opposite(side) if _mirrored(note) and side in [Dir.LEFT, Dir.RIGHT] else side
		var score := 0.7 * _random(note, 30 + plain)
		for i in range(from, to):
			score += (accent if notes[i].dir == plain else (0.4 if notes[i].other == plain else 0.0)) / (to - from)
		score -= 5.0 * maxf((state.counts[side] + 1.0) / (used + 4.0) - 0.25, 0)
		if side == state.last:
			score -= 100.0 if linked or state.run + to - from > LONGEST else 0.6
		elif side == state.before:
			score -= 50.0 if note.step - state.pair_from >= BAR else 0.4
		if state.last in [Dir.UP, Dir.DOWN] and side == _opposite(state.last):
			score -= 0.7  # les allers-retours bas-haut lassent vite
		if score > top:
			top = score
			best = side
	return best


func _remember(state: Dictionary, side: int, size: int, step: int) -> void:
	state.counts[side] += size
	if side == state.last:
		state.run += size
		return
	if side != state.before:
		state.pair_from = state.last_from
	state.last_from = step
	state.before = state.last
	state.last = side
	state.run = size


func _opposite(side: int) -> int:
	return [Dir.RIGHT, Dir.LEFT, Dir.DOWN, Dir.UP][side]


func _mirrored(note: Dictionary) -> bool:
	return note.use % 4 >= 2


## Hasard reproductible de 0 à 1 : il ne dépend que de la phrase et de la place dans la mesure.
## La première et la troisième mesure d'une phrase partagent les mêmes tirages.
func _random(note: Dictionary, salt: int) -> float:
	var bar: int = note.step / BAR % PHRASE
	var key := hash([note.motif, note.use / 4, 0 if bar == 2 else bar, note.step % BAR, salt])
	return float(key % 10007) / 10007


# --- Outils ---


func _average_bar(values: PackedFloat64Array, first: int, size: int, scale: float) -> PackedFloat64Array:
	var result := PackedFloat64Array()
	result.resize(BAR)
	for b in range(first, first + size):
		for i in BAR:
			result[i] += values[b * BAR + i] / size / scale
	return result


func _similarity(a: PackedFloat64Array, b: PackedFloat64Array) -> float:
	var ab := 0.0
	var aa := 1e-12
	var bb := 1e-12
	for i in a.size():
		ab += a[i] * b[i]
		aa += a[i] * a[i]
		bb += b[i] * b[i]
	return ab / sqrt(aa * bb)


func _mean(values: PackedFloat64Array) -> float:
	var total := 0.0
	for value in values:
		total += value
	return total / maxi(values.size(), 1)


func _percentile(values: Variant, part: float) -> float:
	if values.is_empty():
		return 0.0
	var ordered: Variant = values.duplicate()
	ordered.sort()
	return ordered[int(part * (ordered.size() - 1))]

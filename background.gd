extends Node2D
## Fond qui suit la musique. Il ne doit jamais ressembler à un signal d'appui : ce qui réagit vite
## reste sur les bords, et ce qui couvre l'écran change lentement.

const BANDS := 20  # comme dans background.gdshader
const LOWEST := 50.0  # Hz
const HIGHEST := 9000.0

var delay := 0.0  # délai du son : le fond suit ce que le joueur entend
var combo := 0

var energy := 0.0
var heat := 0.0
var flow := 0.0
var loudest := 0.05  # niveau de référence, s'adapte aux musiques douces
var levels := PackedFloat32Array()
var history: Array = []  # { time, values }
var clock := 0.0
var spectrum: AudioEffectSpectrumAnalyzerInstance

@onready var glow: ColorRect = $Glow


func _ready() -> void:
	levels.resize(BANDS)
	var effect := AudioEffectSpectrumAnalyzer.new()
	effect.fft_size = AudioEffectSpectrumAnalyzer.FFT_SIZE_2048
	AudioServer.add_bus_effect(0, effect)
	spectrum = AudioServer.get_bus_effect_instance(0, AudioServer.get_bus_effect_count(0) - 1)


func _process(delta: float) -> void:
	glow.size = get_viewport_rect().size
	clock += delta
	var values := PackedFloat32Array()
	var strongest := 0.0
	for i in BANDS:
		var from := LOWEST * pow(HIGHEST / LOWEST, float(i) / BANDS)
		var to := LOWEST * pow(HIGHEST / LOWEST, float(i + 1) / BANDS)
		# Les aigus portent moins d'énergie : on les relève pour équilibrer les voiles.
		var value := spectrum.get_magnitude_for_frequency_range(from, to).length() * sqrt(from / LOWEST)
		values.append(value)
		strongest = maxf(strongest, value)
	loudest = maxf(maxf(loudest * exp(-delta / 8), strongest), 0.002)
	history.append({"time": clock, "values": values})
	while history.size() > 1 and history[1].time <= clock - maxf(delay, 0):
		history.pop_front()

	var heard: PackedFloat32Array = history[0].values
	var total := 0.0
	for i in BANDS:
		var target := sqrt(minf(heard[i] / loudest, 1))
		total += target / BANDS
		# Montée adoucie, descente lente.
		levels[i] = lerpf(levels[i], target, 1 - exp(-delta / (0.09 if target > levels[i] else 0.45)))
	energy = lerpf(energy, total, 1 - exp(-delta / 0.7))
	heat = lerpf(heat, minf(combo / 60.0, 1), 1 - exp(-delta / 1.5))
	flow += delta * (0.15 + 0.6 * energy)
	var shader := glow.material as ShaderMaterial
	shader.set_shader_parameter("energy", energy)
	shader.set_shader_parameter("heat", heat)
	shader.set_shader_parameter("flow", flow)
	shader.set_shader_parameter("aspect", glow.size.x / glow.size.y)
	shader.set_shader_parameter("levels", soften(soften(levels)))


## Mélange chaque fréquence avec ses voisines, pour un contour fluide.
func soften(values: PackedFloat32Array) -> PackedFloat32Array:
	var result := values.duplicate()
	for i in BANDS:
		result[i] = 0.5 * values[i] + 0.25 * (values[maxi(i - 1, 0)] + values[mini(i + 1, BANDS - 1)])
	return result

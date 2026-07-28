extends Node2D
## Fond qui suit la musique. Il ne doit jamais ressembler à un signal d'appui : ce qui réagit vite
## reste sur les bords, et ce qui couvre l'écran change lentement.

const BARS := 20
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
	levels.resize(BARS)
	var effect := AudioEffectSpectrumAnalyzer.new()
	effect.fft_size = AudioEffectSpectrumAnalyzer.FFT_SIZE_2048
	AudioServer.add_bus_effect(0, effect)
	spectrum = AudioServer.get_bus_effect_instance(0, AudioServer.get_bus_effect_count(0) - 1)


func _process(delta: float) -> void:
	glow.size = get_viewport_rect().size
	clock += delta
	var values := PackedFloat32Array()
	var strongest := 0.0
	for i in BARS:
		var from := LOWEST * pow(HIGHEST / LOWEST, float(i) / BARS)
		var to := LOWEST * pow(HIGHEST / LOWEST, float(i + 1) / BARS)
		# Les aigus portent moins d'énergie : on les relève pour équilibrer les barres.
		var value := spectrum.get_magnitude_for_frequency_range(from, to).length() * sqrt(from / LOWEST)
		values.append(value)
		strongest = maxf(strongest, value)
	loudest = maxf(maxf(loudest * exp(-delta / 8), strongest), 0.002)
	history.append({"time": clock, "values": values})
	while history.size() > 1 and history[1].time <= clock - maxf(delay, 0):
		history.pop_front()

	var heard: PackedFloat32Array = history[0].values
	var total := 0.0
	for i in BARS:
		var target := sqrt(minf(heard[i] / loudest, 1))
		total += target / BARS
		# Montée adoucie, descente lente.
		levels[i] = lerpf(levels[i], target, 1 - exp(-delta / (0.06 if target > levels[i] else 0.3)))
	energy = lerpf(energy, total, 1 - exp(-delta / 0.7))
	heat = lerpf(heat, minf(combo / 60.0, 1), 1 - exp(-delta / 1.5))
	flow += delta * (0.12 + 0.5 * energy)
	var shader := glow.material as ShaderMaterial
	shader.set_shader_parameter("energy", energy)
	shader.set_shader_parameter("heat", heat)
	shader.set_shader_parameter("flow", flow)
	shader.set_shader_parameter("aspect", glow.size.x / glow.size.y)
	queue_redraw()


## Barres sur les bords gauche et droit, graves en bas.
func _draw() -> void:
	var size := glow.size
	var step := size.y / BARS
	var longest := size.x * 0.09
	for i in BARS:
		var color := Color("5aa9ff").lerp(Color("4de0d0"), float(i) / BARS).lerp(Color("d070ff"), 0.75 * heat)
		color.a = 0.10 + 0.16 * levels[i]
		var length := 3 + longest * levels[i]
		var y := size.y - (i + 1) * step + 2
		draw_rect(Rect2(0, y, length, step - 4), color)
		draw_rect(Rect2(size.x - length, y, length, step - 4), color)

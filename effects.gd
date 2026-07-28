extends Node2D
## Éclats lancés quand un appui est réussi, et seulement dans ce cas.

const LIFE := 0.5

const WAVE_LIFE := 0.3

var sparks: Array = []  # { place, speed, color, radius, age }
var waves: Array = []  # { place, color, age }


## Les éclats partent de chaque côté de la direction, jamais dans l'axe : ils ne cachent pas
## les notes suivantes.
func burst(place: Vector2, direction: Vector2, color: Color, count: int) -> void:
	waves.append({"place": place, "color": color, "age": 0.0})
	for i in count:
		var side := 1 if i % 2 == 0 else -1
		var speed := direction.rotated(side * randf_range(0.7, 1.5)) * randf_range(120, 330)
		sparks.append({"place": place, "speed": speed, "color": color, "radius": randf_range(2, 4.5), "age": 0.0})


func clear() -> void:
	sparks.clear()
	waves.clear()


func _process(delta: float) -> void:
	for spark in sparks:
		spark.age += delta
		spark.place += spark.speed * delta
		spark.speed *= exp(-3.5 * delta)
	sparks = sparks.filter(func(spark: Dictionary) -> bool: return spark.age < LIFE)
	for wave in waves:
		wave.age += delta
	waves = waves.filter(func(wave: Dictionary) -> bool: return wave.age < WAVE_LIFE)
	queue_redraw()


func _draw() -> void:
	for wave in waves:  # onde fine autour de la cible touchée
		var grown: float = 1 - pow(1 - wave.age / WAVE_LIFE, 3)
		draw_arc(wave.place, 22 + 26 * grown, 0, TAU, 48, Color(wave.color, 0.8 * (1 - grown)), 4 * (1 - grown) + 1, true)
	for spark in sparks:
		var left: float = 1 - spark.age / LIFE
		draw_circle(spark.place, spark.radius * left, Color(spark.color, left), true, -1, true)

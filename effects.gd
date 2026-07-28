extends Node2D
## Éclats lancés quand un appui est réussi, et seulement dans ce cas.

const LIFE := 0.5

var sparks: Array = []  # { place, speed, color, radius, age }


## Les éclats partent de chaque côté de la direction, jamais dans l'axe : ils ne cachent pas
## les notes suivantes.
func burst(place: Vector2, direction: Vector2, color: Color, count: int) -> void:
	for i in count:
		var side := 1 if i % 2 == 0 else -1
		var speed := direction.rotated(side * randf_range(0.7, 1.5)) * randf_range(120, 330)
		sparks.append({"place": place, "speed": speed, "color": color, "radius": randf_range(2, 4.5), "age": 0.0})


func clear() -> void:
	sparks.clear()


func _process(delta: float) -> void:
	for spark in sparks:
		spark.age += delta
		spark.place += spark.speed * delta
		spark.speed *= exp(-3.5 * delta)
	sparks = sparks.filter(func(spark: Dictionary) -> bool: return spark.age < LIFE)
	queue_redraw()


func _draw() -> void:
	for spark in sparks:
		var left: float = 1 - spark.age / LIFE
		draw_circle(spark.place, spark.radius * left, Color(spark.color, left), true, -1, true)

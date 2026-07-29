extends Node2D
## Centre de l'écran pendant une partie : un cœur liquide et quatre cibles creuses.
## Une cible a la taille exacte d'une note : l'appui parfait tombe quand la note la remplit.
## Le cœur ne réagit vivement qu'aux appuis réussis, jamais à la musique seule.

const RADIUS := 47.0
const POINTS := 72
const STIFFNESS := 420.0
const DAMPING := 11.0

var bend := [0.0, 0.0, 0.0, 0.0]  # déformation du cœur vers chaque direction, en pixels
var bend_speed := [0.0, 0.0, 0.0, 0.0]
var glow := [0.0, 0.0, 0.0, 0.0]  # couleur injectée par les réussites, de 1 à 0
var press := [0.0, 0.0, 0.0, 0.0]  # enfoncement de la cible, de 1 à 0

@onready var game := get_parent()
@onready var background := $"../Background"


func clear() -> void:
	for list in [bend, bend_speed, glow, press]:
		list.fill(0.0)


## Toute touche enfonce sa cible, sans couleur : on sent la touche, sans signal d'erreur.
func push(dir: int) -> void:
	press[dir] = 1.0


## Réussite : la note percute le cœur, qui se creuse puis rebondit.
func absorb(dir: int, strength: float) -> void:
	bend_speed[dir] -= 330 * strength
	glow[dir] = maxf(glow[dir], strength)


func _process(delta: float) -> void:
	visible = game.stage > 0
	modulate.a = game.stage_fade()
	var step := minf(delta, 0.03) / 4
	for d in 4:
		for i in 4:
			bend_speed[d] += (-STIFFNESS * bend[d] - DAMPING * bend_speed[d]) * step
			bend[d] = clampf(bend[d] + bend_speed[d] * step, -16, 12)
		glow[d] *= exp(-4.5 * delta)
		press[d] *= exp(-14 * delta)
	queue_redraw()


func _draw() -> void:
	# Le centre se déploie en apparaissant, et se replie en disparaissant.
	draw_set_transform(get_viewport_rect().size / 2, 0, Vector2.ONE * (0.7 + 0.3 * game.stage_fade()))
	draw_heart()
	draw_targets()


func draw_heart() -> void:
	var flow: float = background.flow
	var base := Color("3f6bff").lerp(Color("e04bd0"), background.heat)
	var other := Color("22c3c9").lerp(Color("8a4bff"), background.heat)
	var points := PackedVector2Array([Vector2.ZERO])
	var colors := PackedColorArray([Color("141726")])
	var rim := PackedVector2Array()
	var rim_colors := PackedColorArray()
	for i in POINTS:
		var angle := TAU * i / POINTS
		var way := Vector2.from_angle(angle)
		var radius: float = RADIUS + (1.0 + 2.0 * background.energy) * sin(3 * angle + 2.2 * flow) + 1.2 * sin(5 * angle - 3 * flow)
		var color := base.lerp(other, 0.5 + 0.5 * sin(angle + 1.5 * flow))
		var light := 0.45
		for d in 4:
			var facing: float = way.dot(game.DIRECTIONS[d])
			# Le côté touché se creuse, le côté opposé gonfle.
			radius += bend[d] * (pow(maxf(facing, 0), 3) - 0.6 * pow(maxf(-facing, 0), 2))
			var lit: float = glow[d] * (0.25 + 0.75 * maxf(facing, 0))
			color = color.lerp(game.COLORS[d], minf(lit * 1.3, 1))
			light += 0.55 * lit
		light = minf(light, 1)
		# Quatre anneaux : intérieur sombre pour lire le score, bord coloré, halo.
		points.append_array([way * radius * 0.55, way * radius, way * radius, way * (radius + 16)])
		colors.append_array([Color("141726").lerp(color, 0.25 * light), Color("141726").lerp(color, 0.85 * light),
				Color(color, 0.3 * light), Color(color, 0)])
		rim.append(way * radius)
		rim_colors.append(color.lightened(0.35 * light))
	var indices := PackedInt32Array()
	for i in POINTS:
		var a := 1 + 4 * i
		var b := 1 + 4 * ((i + 1) % POINTS)
		indices.append_array([0, a, b, a, a + 1, b + 1, a, b + 1, b, a + 2, a + 3, b + 3, a + 2, b + 3, b + 2])
	RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), indices, points, colors)
	rim.append(rim[0])
	rim_colors.append(rim_colors[0])
	draw_polyline_colors(rim, rim_colors, 2, true)


func draw_targets() -> void:
	var ring: float = game.RING
	var size: float = game.NOTE_RADIUS
	var gap := 2 * asin(size / (2 * ring))
	for d in 4:
		var way: Vector2 = game.DIRECTIONS[d]
		var color: Color = game.COLORS[d]
		var place := way * ring
		draw_arc(Vector2.ZERO, ring, way.angle() + gap, way.angle() + PI / 2 - gap, 24, Color(Color("8a96c8"), 0.35), 2, true)
		var radius: float = size * (1 - 0.14 * press[d])
		draw_circle(place, radius, Color("10121c"), true, -1, true)
		if glow[d] > 0.02:
			draw_circle(place, radius, Color(color, 0.7 * glow[d]), true, -1, true)
		draw_arc(place, radius, 0, TAU, 48, color.lightened(0.5 * glow[d]), 2.5, true)
		# Chevron de la touche, dans le creux de la cible.
		var tip := way * 5
		var side := way.orthogonal() * 7
		draw_polyline(PackedVector2Array([place - tip * 0.6 + side, place + tip, place - tip * 0.6 - side]), Color(color, 0.55), 2.5, true)

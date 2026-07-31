extends Node2D
## Menu utilisé par tous les écrans. Flèches haut / bas : se déplacer, gauche / droite : changer
## une valeur, Entrée ou Espace : valider, Échap : revenir. Tout marche aussi à la souris.

enum Kind { BUTTON, CHOICE, SLIDER }

const Pad := preload("res://pad.gd")

const ROW := Vector2(560, 44)
const GAP := 8.0
const DIM := Color("98a0b8")
const ACCENT := Color("ffd54a")

var title := ""
var lines: Array = []  # { text, color }, affichées sous le titre ; `size` est facultatif
var items: Array = []  # voir button(), choice() et slider()
var subtitle := Callable()  # texte sous le titre, relu à chaque image
var note := ""  # message en bas de l'écran
var note_color := Color.WHITE
var selected := 0

var active := false
var keyboard := true  # sinon, seuls Échap et la souris agissent
var cancel := Callable()
var top := 0.32  # hauteur du premier bouton, en proportion de l'écran
var lock := 0.0  # secondes pendant lesquelles les appuis sont ignorés
var alpha := 0.0
var glide := Rect2()  # le surlignage glisse d'un bouton à l'autre
var dragging := false
var pad := Pad.new()


static func button(text: String, accept: Callable) -> Dictionary:
	return {"kind": Kind.BUTTON, "text": func() -> String: return text, "accept": accept}


## `change` reçoit -1 ou 1 ; `can` dit si ce sens est encore possible. `rating` : étoiles affichées
## après le texte, facultatif.
static func choice(text: Callable, change: Callable, can: Callable, accept := Callable(), rating := Callable()) -> Dictionary:
	return {"kind": Kind.CHOICE, "text": text, "change": change, "can": can, "accept": accept, "rating": rating}


## Valeur de 0 à 1.
static func slider(text: String, read: Callable, write: Callable) -> Dictionary:
	return {"kind": Kind.SLIDER, "text": func() -> String: return text, "read": read, "write": write, "accept": Callable()}


func open(new_title: String, new_lines: Array, new_items: Array, options := {}) -> void:
	title = new_title
	lines = new_lines
	items = new_items
	selected = options.get("selected", 0)
	for i in items.size():  # bouton à sélectionner, par son texte
		if options.has("focus") and items[i].text.call() == options.focus:
			selected = i
	subtitle = options.get("subtitle", Callable())
	cancel = options.get("cancel", Callable())
	top = options.get("top", 0.32)
	lock = options.get("lock", 0.0)
	keyboard = options.get("keyboard", true)
	note = ""
	alpha = 0.0
	active = true
	dragging = false
	glide = row_rect(selected)


func close() -> void:
	active = false
	dragging = false


func row_rect(index: int) -> Rect2:
	var view := get_viewport_rect().size
	var row := Vector2(minf(ROW.x, view.x - 40), ROW.y)
	return Rect2(Vector2((view.x - row.x) / 2, view.y * top + index * (row.y + GAP)), row)


func track_rect(row: Rect2) -> Rect2:
	return Rect2(row.position + Vector2(140, 0), Vector2(row.size.x - 240, row.size.y))


func _process(delta: float) -> void:
	alpha = move_toward(alpha, 1.0 if active else 0.0, delta * 5)
	lock = maxf(lock - delta, 0)
	var target := row_rect(selected)
	var pull := 1 - exp(-22 * delta)
	glide = Rect2(glide.position.lerp(target.position, pull), glide.size.lerp(target.size, pull))
	modulate.a = alpha
	visible = alpha > 0
	queue_redraw()


func _input(event: InputEvent) -> void:
	var pressed := pad.key(event, Pad.Use.MENU if keyboard else Pad.Use.CALIBRATION)
	if not active:
		return
	if event is InputEventKey and event.pressed:
		pressed = event.keycode
	if pressed != KEY_NONE:
		if on_key(pressed, event.is_echo()):
			get_viewport().set_input_as_handled()
	elif event is InputEventMouse:
		on_mouse(make_input_local(event))


## Renvoie vrai si la touche a servi au menu.
func on_key(code: Key, echo: bool) -> bool:
	if code == KEY_ESCAPE:
		if not echo and lock <= 0 and cancel.is_valid():
			cancel.call()
		return true
	if not keyboard:
		return false
	match code:
		KEY_UP, KEY_DOWN:
			selected = posmod(selected + (1 if code == KEY_DOWN else -1), items.size())
		KEY_LEFT, KEY_RIGHT:
			change(items[selected], 1 if code == KEY_RIGHT else -1)
		KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			if not echo:
				accept(items[selected])
		_:
			return false
	return true


func on_mouse(event: InputEventMouse) -> void:
	if event is InputEventMouseMotion and dragging:
		drag(event.position.x)
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		dragging = false
		return
	for i in items.size():
		var row := row_rect(i)
		if not row.has_point(event.position):
			continue
		if event is InputEventMouseMotion:
			if not event.relative.is_zero_approx():
				selected = i
		elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			selected = i
			var place: float = event.position.x - row.position.x
			if items[i].kind == Kind.SLIDER:
				dragging = true
				drag(event.position.x)
			elif items[i].kind == Kind.CHOICE and (place < 70 or place > row.size.x - 70):
				change(items[i], -1 if place < 70 else 1)
			else:
				accept(items[i])
		return


func change(item: Dictionary, way: int) -> void:
	if item.kind == Kind.CHOICE and item.can.call(way):
		item.change.call(way)
	elif item.kind == Kind.SLIDER:
		item.write.call(item.read.call() + 0.05 * way)


func accept(item: Dictionary) -> void:
	if lock <= 0 and item.accept.is_valid():
		item.accept.call()


func drag(x: float) -> void:
	var track := track_rect(row_rect(selected))
	items[selected].write.call((x - track.position.x) / track.size.x)


func _draw() -> void:
	var view := get_viewport_rect().size
	write(title, Rect2(0, view.y * 0.1, view.x, 80), 45, ACCENT)
	for i in lines.size():
		write(lines[i].text, Rect2(0, view.y * (0.29 + 0.075 * i), view.x, 40), lines[i].get("size", 17), lines[i].color)
	if subtitle.is_valid():
		write(subtitle.call(), Rect2(0, view.y * 0.225, view.x, 36), 15, DIM)
	if keyboard and not items.is_empty():
		var frame := StyleBoxFlat.new()
		frame.set_corner_radius_all(int(ROW.y / 2))
		frame.corner_detail = 12
		frame.bg_color = Color(0.42, 0.52, 1.0, 0.13)
		frame.border_color = Color(0.62, 0.70, 1.0, 0.55)
		frame.set_border_width_all(2)
		draw_style_box(frame, glide)
	for i in items.size():
		draw_item(items[i], row_rect(i), i == selected)
	write(note, Rect2(0, view.y * 0.9, view.x, 40), 15, note_color)


func draw_item(item: Dictionary, row: Rect2, focused: bool) -> void:
	var color := Color.WHITE if focused else DIM
	match item.kind:
		Kind.BUTTON:
			write(item.text.call(), row, 18, color)
		Kind.CHOICE:
			var stars: float = item.rating.call() if item.rating.is_valid() else 0.0
			if stars > 0:
				write_rated(item.text.call(), stars, row, color)
			else:
				write(item.text.call(), row.grow_individual(-60, 0, -60, 0), 20, color)
			for way: int in [-1, 1]:
				var tip := row.get_center() + Vector2(way * (row.size.x / 2 - 26), 0)
				var shade: float = (1.0 if focused else 0.5) if item.can.call(way) else 0.12
				draw_polyline(PackedVector2Array([tip + Vector2(-way * 6, -8), tip, tip + Vector2(-way * 6, 8)]), Color(color, shade), 2.5, true)
		Kind.SLIDER:
			draw_slider(item, row, color, focused)


## « Difficile  5,7 » suivi d'une étoile, le tout centré.
func write_rated(text: String, stars: float, row: Rect2, color: Color) -> void:
	var font := ThemeDB.fallback_font
	var number := ("%.1f" % stars).replace(".", ",")
	var text_width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 20).x
	var number_width := font.get_string_size(number, HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x
	var x := row.get_center().x - (text_width + 22 + number_width + 24) / 2
	write(text, Rect2(x - 10, row.position.y, text_width + 20, row.size.y), 20, color)
	x += text_width + 22
	write(number, Rect2(x - 10, row.position.y, number_width + 20, row.size.y), 17, color)
	var center := Vector2(x + number_width + 15, row.get_center().y)
	var points := PackedVector2Array()
	for i in 10:
		points.append(center + Vector2.UP.rotated(TAU * i / 10) * (9.0 if i % 2 == 0 else 4.0))
	draw_colored_polygon(points, color)
	points.append(points[0])
	draw_polyline(points, color, 1.0, true)


## Fine ligne lumineuse aux couleurs du fond, avec un halo autour du curseur.
func draw_slider(item: Dictionary, row: Rect2, color: Color, focused: bool) -> void:
	var value: float = item.read.call()
	var track := track_rect(row)
	var from := Vector2(track.position.x, row.get_center().y)
	var knob := from + Vector2(track.size.x * value, 0)
	var start_color := Color("22c3c9")
	var end_color := Color("5a6bff").lerp(Color("e04bd0"), value)
	write(item.text.call(), Rect2(row.position, Vector2(140, row.size.y)), 18, color)
	write("%d %%" % roundi(value * 100), Rect2(row.position + Vector2(row.size.x - 100, 0), Vector2(100, row.size.y)), 16, color)
	draw_line(from, from + Vector2(track.size.x, 0), Color(1, 1, 1, 0.12), 4, true)
	if value > 0:
		draw_polyline_colors(PackedVector2Array([from, knob]), PackedColorArray([Color(start_color, 0.2), Color(end_color, 0.2)]), 12, true)
		draw_polyline_colors(PackedVector2Array([from, knob]), PackedColorArray([start_color, end_color]), 4, true)
	for ring in 4:
		draw_circle(knob, 9 + 3 * ring, Color(end_color, 0.14 if focused else 0.06), true, -1, true)
	draw_circle(knob, 8 if focused else 6.5, Color.WHITE if focused else Color("cfd5ea"), true, -1, true)


## Texte centré dans `area`, rétréci s'il est trop large.
func write(text: String, area: Rect2, font_size: int, color: Color) -> void:
	if text.is_empty():
		return
	var font := ThemeDB.fallback_font
	var needed := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	if needed > area.size.x - 10:
		font_size = maxi(11, floori(font_size * (area.size.x - 10) / needed))
	var baseline := area.get_center().y + (font.get_ascent(font_size) - font.get_descent(font_size)) / 2
	draw_string(font, Vector2(area.position.x, baseline), text, HORIZONTAL_ALIGNMENT_CENTER, area.size.x, font_size, color)

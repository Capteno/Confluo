extends RefCounted
## Traduit la manette en touches de clavier, pour que le reste du jeu n'ait qu'un cas à gérer.

enum Use { MENU, GAME, CALIBRATION }

const PRESS := 0.6  # le stick compte comme appuyé au-delà, relâché en dessous de RELEASE
const RELEASE := 0.4
const CROSS := {
	JOY_BUTTON_DPAD_LEFT: KEY_LEFT, JOY_BUTTON_DPAD_RIGHT: KEY_RIGHT,
	JOY_BUTTON_DPAD_UP: KEY_UP, JOY_BUTTON_DPAD_DOWN: KEY_DOWN,
}
# Les quatre boutons de droite, selon leur position.
const FACE := {JOY_BUTTON_X: KEY_LEFT, JOY_BUTTON_B: KEY_RIGHT, JOY_BUTTON_Y: KEY_UP, JOY_BUTTON_A: KEY_DOWN}

var stick := {}  # axe -> sens actuellement poussé


## Touche équivalente à cet appui, ou KEY_NONE.
func key(event: InputEvent, use: Use) -> Key:
	if event is InputEventJoypadMotion:
		var pushed := push_stick(event)
		return KEY_NONE if use == Use.CALIBRATION else pushed
	if not (event is InputEventJoypadButton and event.pressed):
		return KEY_NONE
	var button: JoyButton = event.button_index
	if button == JOY_BUTTON_START or (use != Use.GAME and button == JOY_BUTTON_B):
		return KEY_ESCAPE
	if use == Use.CALIBRATION:
		return KEY_SPACE if CROSS.has(button) or FACE.has(button) else KEY_NONE
	if use == Use.MENU:
		return KEY_ENTER if button == JOY_BUTTON_A else CROSS.get(button, KEY_NONE)
	return CROSS.get(button, FACE.get(button, KEY_NONE))


## Le stick envoie des valeurs en continu : seul le passage du seuil compte comme un appui.
func push_stick(event: InputEventJoypadMotion) -> Key:
	if event.axis not in [JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y]:
		return KEY_NONE
	var before: int = stick.get(event.axis, 0)
	var way := int(signf(event.axis_value)) if absf(event.axis_value) > PRESS else 0
	if way == 0 and absf(event.axis_value) > RELEASE:
		return KEY_NONE
	stick[event.axis] = way
	if way == 0 or way == before:
		return KEY_NONE
	if event.axis == JOY_AXIS_LEFT_X:
		return KEY_RIGHT if way > 0 else KEY_LEFT
	return KEY_DOWN if way > 0 else KEY_UP

extends RefCounted
## Meilleur score de chaque morceau, pour chaque difficulté.

const FILE := "user://scores.json"
const GRADES := {"S": 95.0, "A": 88.0, "B": 78.0, "C": 65.0, "D": 0.0}

var best := {}  # "morceau.json|difficulté" -> pourcentage


func _init() -> void:
	if FileAccess.file_exists(FILE):
		var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(FILE))
		if saved is Dictionary:
			best = saved


## Un « Parfait » vaut 1 point, un « Bien » un demi-point.
static func percent(perfects: int, goods: int, total: int) -> float:
	return 100.0 * (perfects + 0.5 * goods) / maxi(total, 1)


static func grade(value: float) -> String:
	for letter: String in GRADES:
		if value >= GRADES[letter]:
			return letter
	return "D"


## Arrondi vers le bas : 100 % est réservé à une partie sans faute.
static func text(value: float) -> String:
	return "%s  ·  %s %%" % [grade(value), ("%.1f" % (floorf(value * 10 + 0.0001) / 10)).replace(".", ",")]


## -1 si le morceau n'a jamais été terminé dans cette difficulté.
func get_best(song: String, level: String) -> float:
	return best.get("%s|%s" % [song, level], -1.0)


## Renvoie vrai si c'est un nouveau record.
func submit(song: String, level: String, value: float) -> bool:
	if value <= get_best(song, level):
		return false
	best["%s|%s" % [song, level]] = value
	save()
	return true


func forget(song: String) -> void:
	for entry: String in best.keys():
		if entry.begins_with(song + "|"):
			best.erase(entry)
	save()


func save() -> void:
	var file := FileAccess.open(FILE, FileAccess.WRITE)
	if file:
		file.store_string(JSON.stringify(best, "\t"))

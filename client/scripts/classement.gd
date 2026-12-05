extends Control
## Classement des guildes : réputation gagnée sur les 7 derniers jours, puis réputation totale.

var _list: VBoxContainer
var _status: Label


func _ready() -> void:
	var col := UI.screen(self)
	col.add_child(UI.title("Classement des guildes"))
	col.add_child(UI.label("Réputation gagnée cette semaine : jours tenus, ressource rare rapportée, "
		+ "bonus si personne n'est mort.", 22))
	_status = UI.label("")
	col.add_child(_status)
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 10)
	col.add_child(_list)
	col.add_child(UI.button("Actualiser", refresh))
	col.add_child(UI.button("Retour aux expéditions", _back))
	await refresh()


func refresh() -> void:
	var r := await Supabase.call_rpc("classement_guildes")
	if not r["ok"]:
		_status.text = r["error"]
		return
	UI.clear(_list)
	var rows: Array = r["data"]
	if rows.is_empty():
		_list.add_child(UI.label("Aucune guilde pour le moment."))
	var rank := 1
	for g: Dictionary in rows:
		var l := UI.label("%d. %s [%s]\n     %d cette semaine · %d au total · QG niveau %d · %d membres" % [
			rank, g["nom"], g["tag"], g["semaine"], g["total"], g["niveau_qg"], g["membres"]])
		if rank <= 3:
			l.add_theme_color_override("font_color", [Color(1, 0.84, 0.35), Color(0.85, 0.85, 0.9),
				Color(0.85, 0.6, 0.4)][rank - 1])
		_list.add_child(l)
		rank += 1


func _back() -> void:
	get_tree().change_scene_to_file("res://scenes/expeditions.tscn")

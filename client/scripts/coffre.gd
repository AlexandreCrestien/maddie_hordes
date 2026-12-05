extends Control
## Coffre du joueur : trophées et trouvailles rapportés des expéditions, écus,
## revente au marchand et échanges avec d'autres joueurs.

var _data: Dictionary = {}
var _types: Array = []
var _body: VBoxContainer
var _message: Label
var _busy := false


func _ready() -> void:
	var col := UI.screen(self)
	col.add_child(UI.title("Mon coffre"))
	_message = UI.label("")
	_message.add_theme_color_override("font_color", Color(1, 0.85, 0.6))
	col.add_child(_message)
	_body = VBoxContainer.new()
	_body.add_theme_constant_override("separation", 12)
	col.add_child(_body)
	col.add_child(UI.button("Actualiser", refresh))
	col.add_child(UI.button("Retour aux expéditions", _back))
	await refresh()


func refresh() -> void:
	var r := await Supabase.call_rpc("mon_coffre")
	if not r["ok"]:
		_message.text = r["error"]
		return
	_data = r["data"]
	if _types.is_empty():
		var t := await Supabase.select_rows("item_types", "select=code,nom&order=kind.desc,nom")
		if t["ok"]:
			_types = t["data"]
	UI.clear(_body)
	_body.add_child(UI.section("%d écus" % int(_data.get("ecus", 0))))

	var items: Array = _data.get("objets", [])
	_body.add_child(UI.section("Objets"))
	if items.is_empty():
		_body.add_child(UI.label("Rien encore. Les survivants rapportent des trophées de chaque expédition, "
			+ "et une trouvaille rare s'ils tiennent jusqu'au bout.", 22))
	for it: Dictionary in items:
		var kind := "trouvaille" if it["type"] == "trouvaille" else "trophée"
		_body.add_child(UI.row("%s × %d (%s, %d écus)" % [it["nom"], it["quantite"], kind, it["valeur"]],
			"Vendre 1", _call.bind("objet_vendre", {"p_item": it["code"], "p_qty": 1})))

	_render_trades()
	if not items.is_empty():
		_render_offer(items)


func _render_trades() -> void:
	var trades: Array = _data.get("echanges", [])
	_body.add_child(UI.section("Échanges en cours"))
	if trades.is_empty():
		_body.add_child(UI.label("Aucun.", 22))
	for t: Dictionary in trades:
		var want: PackedStringArray = []
		if t.get("demande") != null:
			want.append("%d %s" % [t["demande_qte"], t["demande"]])
		if int(t["demande_ecus"]) > 0:
			want.append("%d écus" % t["demande_ecus"])
		var deal := "%d %s contre %s" % [t["donne_qte"], t["donne"], " et ".join(want) if not want.is_empty() else "rien"]
		var id := int(t["id"])
		if t["sens"] == "recu":
			_body.add_child(UI.label("%s te propose %s" % [t["avec"], deal], 22))
			var h := HBoxContainer.new()
			for pair: Array in [["Accepter", true], ["Refuser", false]]:
				var b := UI.button(pair[0], _call.bind("echange_repondre", {"p_trade_id": id, "p_accept": pair[1]}))
				b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				h.add_child(b)
			_body.add_child(h)
		else:
			_body.add_child(UI.row("À %s : %s" % [t["avec"], deal], "Annuler",
				_call.bind("echange_annuler", {"p_trade_id": id})))


func _render_offer(items: Array) -> void:
	_body.add_child(UI.section("Proposer un échange"))
	var to_in := UI.input("Pseudo du joueur")
	_body.add_child(to_in)
	var give := OptionButton.new()
	give.custom_minimum_size = Vector2(0, UI.BUTTON_HEIGHT)
	give.add_theme_font_size_override("font_size", UI.FONT_SIZE)
	for it: Dictionary in items:
		give.add_item("Donner : %s" % it["nom"])
	_body.add_child(give)
	var qty := _spin("à donner", 1, 99, 1)
	_body.add_child(qty)
	var want := OptionButton.new()
	want.custom_minimum_size = Vector2(0, UI.BUTTON_HEIGHT)
	want.add_theme_font_size_override("font_size", UI.FONT_SIZE)
	want.add_item("Demander : aucun objet")
	for t: Dictionary in _types:
		want.add_item("Demander : %s" % t["nom"])
	_body.add_child(want)
	var want_qty := _spin("demandé(s)", 1, 99, 1)
	_body.add_child(want_qty)
	var ecus := _spin("écus demandés", 0, 9999, 0)
	_body.add_child(ecus)
	_body.add_child(UI.button("Proposer", func() -> void:
		_call("echange_proposer", {"p_pseudo": to_in.text.strip_edges(), "p_give_item": items[give.selected]["code"],
			"p_give_qty": int(qty.value), "p_want_item": "" if want.selected == 0 else _types[want.selected - 1]["code"],
			"p_want_qty": 0 if want.selected == 0 else int(want_qty.value), "p_want_ecus": int(ecus.value)})))


func _spin(suffix: String, lo: int, hi: int, value: int) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = lo
	s.max_value = hi
	s.value = value
	s.suffix = suffix
	s.custom_minimum_size = Vector2(0, UI.BUTTON_HEIGHT)
	s.get_line_edit().add_theme_font_size_override("font_size", UI.FONT_SIZE)
	return s


func _call(function_name: String, params: Dictionary) -> void:
	if _busy:
		return
	_busy = true
	var r := await Supabase.call_rpc(function_name, params)
	_message.text = "C'est fait." if r["ok"] else r["error"]
	await refresh()
	_busy = false


func _back() -> void:
	get_tree().change_scene_to_file("res://scenes/expeditions.tscn")

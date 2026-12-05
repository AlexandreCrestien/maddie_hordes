extends Control
## Liste des expéditions : rejoindre avec un rôle, ou entrer dans son camp.

const ROLES := ["eclaireur", "batisseur", "artisan", "garde", "intendant"]
const ROLE_NAMES := {
	"eclaireur": "Éclaireur", "batisseur": "Bâtisseur", "artisan": "Artisan",
	"garde": "Garde", "intendant": "Intendant",
}
const ZONE_NAMES := {"foret": "Forêt ancienne", "mine": "Mine abandonnée"}
const STATUS_NAMES := {"inscription": "inscriptions ouvertes", "en_cours": "en cours", "terminee": "terminée"}

var _list: VBoxContainer
var _role_levels: Dictionary = {}
var _status: Label


func _ready() -> void:
	var col := UI.screen(self)
	col.add_child(UI.title("Expéditions"))
	_status = UI.label("")
	col.add_child(_status)
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 14)
	col.add_child(_list)
	col.add_child(UI.button("Mon profil", func() -> void: get_tree().change_scene_to_file("res://scenes/profil.tscn")))
	col.add_child(UI.button("Ma guilde", _guild))
	col.add_child(UI.button("Mon coffre", func() -> void: get_tree().change_scene_to_file("res://scenes/coffre.tscn")))
	col.add_child(UI.button("Classement des guildes",
		func() -> void: get_tree().change_scene_to_file("res://scenes/classement.tscn")))
	col.add_child(UI.button("Actualiser", refresh))
	col.add_child(UI.button("Se déconnecter", _on_sign_out))
	Supabase.call_rpc("je_suis_la")
	await refresh()


func refresh() -> void:
	_status.text = "Chargement…"
	var exps := await Supabase.select_rows("expeditions",
		"select=id,zone,status,day,max_days,max_players,guilds(tag)&status=in.(inscription,en_cours)&order=created_at")
	var mine := await Supabase.select_rows("expedition_members",
		"select=expedition_id,role,alive&player_id=eq." + Supabase.user_id)
	if not exps["ok"] or not mine["ok"]:
		_status.text = exps["error"] if not exps["ok"] else mine["error"]
		return
	_status.text = ""
	var lv := await Supabase.call_rpc("niveaux_joueurs", {"p_players": [Supabase.user_id]})
	if lv["ok"] and lv["data"] is Dictionary and (lv["data"] as Dictionary).has(Supabase.user_id):
		_role_levels = lv["data"][Supabase.user_id].get("metiers", {})

	var membership := {}
	for m: Dictionary in mine["data"]:
		membership[m["expedition_id"]] = m

	UI.clear(_list)
	if (exps["data"] as Array).is_empty():
		_list.add_child(UI.label("Aucune expédition ouverte pour le moment."))
	for e: Dictionary in exps["data"]:
		_add_expedition(e, membership.get(e["id"], {}))


func _add_expedition(e: Dictionary, member: Dictionary) -> void:
	var box := VBoxContainer.new()
	var day_text := " · jour %d/%d" % [e["day"], e["max_days"]] if e["status"] == "en_cours" else ""
	var guild: Variant = e.get("guilds")
	var tag := "[%s] " % guild["tag"] if guild is Dictionary else ""
	box.add_child(UI.section("%s%s — %s%s" % [tag, ZONE_NAMES.get(e["zone"], e["zone"]),
		STATUS_NAMES.get(e["status"], e["status"]), day_text]))

	var id: String = e["id"]
	if not member.is_empty():
		var role_text: String = ROLE_NAMES.get(member["role"], member["role"])
		if not member["alive"]:
			box.add_child(UI.label("Tu as quitté cette expédition (%s)." % role_text))
		elif e["status"] == "en_cours":
			box.add_child(UI.row("Inscrit comme %s" % role_text, "Entrer", _enter.bind(id),
				UI.asset("roles", member["role"])))
		else:
			box.add_child(UI.label("Inscrit comme %s. En attente du départ." % role_text))
	elif e["status"] == "inscription":
		var roles := OptionButton.new()
		roles.custom_minimum_size = Vector2(0, UI.BUTTON_HEIGHT)
		roles.add_theme_font_size_override("font_size", UI.FONT_SIZE)
		roles.add_theme_constant_override("icon_max_width", 56)
		for r: String in ROLES:
			var icon := UI.asset("roles", r)
			if icon != null:
				roles.add_icon_item(icon, "%s · niv. %d" % [ROLE_NAMES[r], int(_role_levels.get(r, 1))])
			else:
				roles.add_item("%s · niv. %d" % [ROLE_NAMES[r], int(_role_levels.get(r, 1))])
		box.add_child(roles)
		box.add_child(UI.button("Rejoindre", func() -> void: _join(id, ROLES[roles.selected])))
	_list.add_child(box)


func _join(id: String, role: String) -> void:
	var r := await Supabase.call_rpc("action_rejoindre", {"p_expedition_id": id, "p_role": role})
	_status.text = "Inscription enregistrée." if r["ok"] else r["error"]
	await refresh()


func _enter(id: String) -> void:
	Supabase.expedition_id = id
	get_tree().change_scene_to_file("res://scenes/camp.tscn")


func _guild() -> void:
	get_tree().change_scene_to_file("res://scenes/guilde.tscn")


func _on_sign_out() -> void:
	Supabase.sign_out()
	get_tree().change_scene_to_file("res://scenes/login.tscn")

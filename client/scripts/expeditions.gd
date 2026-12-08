extends Control
## Liste des expéditions : rejoindre avec un rôle, ou entrer dans son camp.

const ROLES := ["eclaireur", "batisseur", "artisan", "garde", "intendant"]
const ROLE_NAMES := {
	"eclaireur": "Éclaireur", "batisseur": "Bâtisseur", "artisan": "Artisan",
	"garde": "Garde", "intendant": "Intendant",
}
const ZONE_NAMES := {"foret": "Forêt ancienne", "mine": "Mine abandonnée"}
const STATUS_NAMES := {"inscription": "inscriptions", "en_cours": "en cours", "terminee": "terminée"}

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
	# Menu : une grille de gros boutons courts.
	var menu := GridContainer.new()
	menu.columns = 2
	menu.add_theme_constant_override("h_separation", 8)
	menu.add_theme_constant_override("v_separation", 8)
	for entry: Array in [["Profil", "profil"], ["Guilde", "guilde"], ["Coffre", "coffre"], ["Classement", "classement"]]:
		var b := UI.button(entry[0], func() -> void: get_tree().change_scene_to_file("res://scenes/%s.tscn" % entry[1]))
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		menu.add_child(b)
	col.add_child(menu)
	var small := HBoxContainer.new()
	for entry: Array in [["Actualiser", refresh], ["Déconnexion", _on_sign_out]]:
		var b := UI.button(entry[0], entry[1])
		b.flat = true
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.add_theme_font_size_override("font_size", 20)
		small.add_child(b)
	col.add_child(small)
	Supabase.call_rpc("je_suis_la")
	await refresh()


func refresh() -> void:
	if _list.get_child_count() == 0:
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
		_list.add_child(UI.label("Aucune expédition ouverte."))
	for e: Dictionary in exps["data"]:
		_add_expedition(e, membership.get(e["id"], {}))


func _add_expedition(e: Dictionary, member: Dictionary) -> void:
	var box := VBoxContainer.new()
	var guild: Variant = e.get("guilds")
	var tag := "[%s] " % guild["tag"] if guild is Dictionary else ""
	var day_text: String = " · J%d/%d" % [e["day"], e["max_days"]] if e["status"] == "en_cours" else \
		" · " + STATUS_NAMES.get(e["status"], e["status"])
	box.add_child(UI.section("%s%s%s" % [tag, ZONE_NAMES.get(e["zone"], e["zone"]), day_text]))

	var id: String = e["id"]
	if not member.is_empty():
		var role_text: String = ROLE_NAMES.get(member["role"], member["role"])
		if not member["alive"]:
			box.add_child(UI.row("† %s" % role_text, "", Callable(), UI.asset("roles", member["role"])))
		elif e["status"] == "en_cours":
			box.add_child(UI.row(role_text, "Entrer", _enter.bind(id), UI.asset("roles", member["role"])))
		else:
			box.add_child(UI.row("%s · départ à minuit" % role_text, "", Callable(), UI.asset("roles", member["role"])))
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
	_status.text = "Inscrit ✓" if r["ok"] else r["error"]
	await refresh()


func _enter(id: String) -> void:
	Supabase.expedition_id = id
	get_tree().change_scene_to_file("res://scenes/camp.tscn")


func _on_sign_out() -> void:
	Supabase.sign_out()
	get_tree().change_scene_to_file("res://scenes/login.tscn")

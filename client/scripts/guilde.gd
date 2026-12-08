extends Control
## Écran de guilde. Sans guilde : invitations, création, liste des guildes (une seule page).
## Avec une guilde, en onglets : Guilde (message du jour, QG, journal), Expéditions (suivi,
## lancement), Chat, Membres (membres, demandes), Banque (banque, atelier).
## Toutes les règles sont vérifiées par le serveur.

const RANK_NAMES := {"chef": "Chef", "officier": "Officier", "membre": "Membre"}
const ZONES := ["foret", "mine"]
const ZONE_NAMES := {"foret": "Forêt ancienne", "mine": "Mine abandonnée"}
const DURATIONS := [7, 15, 30]
const STATUS_NAMES := {"inscription": "inscriptions ouvertes", "en_cours": "en cours",
	"terminee": "terminée", "annulee": "annulée"}
const END_REASONS := {"retraite": "rentrée par retraite", "rapatriement": "rentrée au bout des jours",
	"aneantie": "anéantie"}
const ROLE_NAMES := {
	"eclaireur": "Éclaireur", "batisseur": "Bâtisseur", "artisan": "Artisan",
	"garde": "Garde", "intendant": "Intendant",
}

var _info: Dictionary = {}
var _suivi: Array = []
var _atelier: Array = []
var _screen: Dictionary = {}
var _message: Label
## Page en cours de remplissage (les fonctions _render_* y ajoutent leurs lignes).
var _body: VBoxContainer
var _busy := false
var _chat_box: VBoxContainer
var _chat_timer: Timer


func _ready() -> void:
	_screen = UI.tabbed_screen(self, "Guilde", _back, [
		["Guilde", UI.asset("batiments", "tour_de_guet")],
		["Expéditions", UI.asset("tuiles", "camp")],
		["Chat", UI.asset("roles", "intendant")],
		["Membres", UI.asset("roles", "garde")],
		["Banque", UI.asset("icones", "minerai_rare")],
	])
	_message = _screen["message"]
	_body = _page(0)
	_chat_timer = Timer.new()
	_chat_timer.wait_time = 10.0
	_chat_timer.timeout.connect(_refresh_chat)
	add_child(_chat_timer)
	Supabase.call_rpc("je_suis_la")
	await refresh()


func refresh() -> void:
	var r := await Supabase.call_rpc("guilde_infos")
	if not r["ok"]:
		_message.text = r["error"]
		return
	_info = r["data"]
	_suivi = []
	if _info.get("guilde") != null:
		var s := await Supabase.call_rpc("guilde_suivi")
		if s["ok"]:
			_suivi = s["data"]
		var a := await Supabase.call_rpc("guilde_atelier")
		if a["ok"]:
			_atelier = a["data"]
	for page: VBoxContainer in _screen["pages"]:
		UI.clear(page)
	_body = _page(0)
	_chat_box = null
	var has_guild: bool = _info.get("guilde") != null
	var tab_bar := (_screen["buttons"][0] as Button).get_parent() as Control
	tab_bar.visible = has_guild
	if not has_guild:
		UI.select_tab(_screen, 0)
	(_screen["title"] as Label).text = "Guilde"
	if not has_guild:
		_chat_timer.stop()
		_render_without_guild()
	else:
		_render_guild()
		_chat_timer.start()
		await _refresh_chat()


func _page(index: int) -> VBoxContainer:
	return (_screen["pages"] as Array)[index]


## Pour les captures d'écran (tests/captures.gd).
func tab_count() -> int:
	return (_screen["pages"] as Array).size()


func show_tab(index: int) -> void:
	UI.select_tab(_screen, index)


# --- Sans guilde ----------------------------------------------------------------

func _render_without_guild() -> void:
	var invitations: Array = _info.get("invitations", [])
	if not invitations.is_empty():
		_body.add_child(UI.section("Invitations"))
		for inv: Dictionary in invitations:
			var id: String = inv["guild_id"]
			var line := UI.row("%s [%s]" % [inv["nom"], inv["tag"]], "Accepter",
				_call.bind("guilde_demander", {"p_guild_id": id}))
			line.add_child(_small_button("Refuser",
				_call.bind("guilde_refuser", {"p_guild_id": id, "p_player_id": Supabase.user_id})))
			_body.add_child(line)

	_body.add_child(UI.section("Créer une guilde"))
	var name_in := UI.input("Nom de la guilde")
	var tag_in := UI.input("Tag (3-4 lettres)")
	_body.add_child(name_in)
	_body.add_child(tag_in)
	_body.add_child(UI.button("Créer", func() -> void:
		_call("guilde_creer", {"p_name": name_in.text, "p_tag": tag_in.text})))

	_body.add_child(UI.section("Guildes"))
	var asked: Array = _info.get("demandes", [])
	var guilds: Array = _info.get("guildes", [])
	if guilds.is_empty():
		_body.add_child(UI.label("Aucune guilde pour le moment."))
	for g: Dictionary in guilds:
		var text := "%s [%s] · %d membres" % [g["nom"], g["tag"], g["membres"]]
		if g["id"] in asked:
			_body.add_child(UI.label(text + " · ✓ demandé"))
		else:
			_body.add_child(UI.row(text, "Demander", _call.bind("guilde_demander", {"p_guild_id": g["id"]})))


# --- Avec une guilde -------------------------------------------------------------

func _render_guild() -> void:
	var g: Dictionary = _info["guilde"]
	var rank: String = _info["mon_rang"]
	var officer := rank in ["chef", "officier"]
	var members: Array = _info.get("membres", [])
	(_screen["title"] as Label).text = "%s [%s]" % [g["nom"], g["tag"]]
	_body = _page(0)
	_body.add_child(UI.label("%s · %d/%d membres · %d réputation" % [
		RANK_NAMES.get(rank, rank), members.size(), int(g["taille_max"]), int(g.get("reputation", 0))], 22))
	if rank == "chef":
		var line := HBoxContainer.new()
		var motd_in := UI.input("Message du jour")
		motd_in.text = g["motd"]
		motd_in.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(motd_in)
		var publish := UI.button("Publier", func() -> void:
			_call("guilde_message_du_jour", {"p_text": motd_in.text}))
		publish.custom_minimum_size = Vector2(140, UI.BUTTON_HEIGHT)
		line.add_child(publish)
		_body.add_child(line)
	elif str(g["motd"]) != "":
		var motd := UI.label("« %s »" % g["motd"])
		motd.add_theme_color_override("font_color", UI.MESSAGE_COLOR)
		_body.add_child(motd)
	_render_hq(rank)
	_render_journal()
	_body.add_child(UI.button("Quitter la guilde", _call.bind("guilde_quitter", {})))

	_body = _page(1)
	_render_tracking()
	if officer:
		_render_launch()
	_body = _page(2)
	_render_chat()
	_body = _page(3)
	_render_members(rank)
	if officer:
		_render_requests()
	_body = _page(4)
	_render_bank()
	_render_workshop(officer)


func _render_tracking() -> void:
	if _suivi.is_empty():
		_body.add_child(UI.label("Aucune expédition.", 22))
	for e: Dictionary in _suivi:
		var box := VBoxContainer.new()
		var status: String = e["statut"]
		var head := "%s · %s" % [ZONE_NAMES.get(e["zone"], e["zone"]), STATUS_NAMES.get(status, status)]
		if status == "en_cours":
			head = "%s · J%d/%d" % [ZONE_NAMES.get(e["zone"], e["zone"]), e["jour"], e["jours_max"]]
		elif status == "terminee" and e.get("fin") != null:
			head += " (%s)" % END_REASONS.get(e["fin"], e["fin"])
		var title := UI.label(head, UI.FONT_SIZE + 2)
		title.add_theme_color_override("font_color", Color(0.95, 0.78, 0.45))
		box.add_child(title)

		var members: Array = e.get("membres", [])
		var lines: PackedStringArray = []
		if status == "inscription":
			lines.append("%d/%d inscrits · départ %s (5 minimum)" % [
				members.size(), e["places"], _when(e.get("fin_inscriptions"))])
		elif status == "en_cours":
			var stats := HFlowContainer.new()
			stats.add_theme_constant_override("h_separation", 18)
			stats.add_child(UI.chip(null, "%d vivants" % e["vivants"]))
			if int(e["morts"]) > 0:
				stats.add_child(UI.chip(null, "† %d" % e["morts"]))
			stats.add_child(UI.chip(UI.asset("icones", e["ressource_rare"]), "%d" % e["rare_au_camp"]))
			if int(e["votes_retraite"]) > 0:
				stats.add_child(UI.chip(null, "Retraite %d/%d" % [e["votes_retraite"], e["vivants"]], Color(1, 0.7, 0.5)))
			box.add_child(stats)
			lines.append("Attaque %s" % _when(e.get("prochaine_nuit")))
		elif status == "terminee":
			lines.append("%d survivant%s · %d mort%s" % [e["vivants"], "s" if int(e["vivants"]) > 1 else "",
				e["morts"], "s" if int(e["morts"]) > 1 else ""])
		if not lines.is_empty():
			box.add_child(UI.label("\n".join(lines), 22))

		for m: Dictionary in members:
			var state := "inscrit"
			if status == "en_cours":
				state = "†" if not m["vivant"] else ("✓ a joué" if m["a_agi"] else "pas joué")
			elif status == "terminee":
				state = "rentré" if m["vivant"] else "†"
			if status == "en_cours" and m["vivant"] and not m["au_camp"]:
				state += " · dehors"
			var line := UI.row("%s%s · %s" % [m["pseudo"], " (renfort)" if m["renfort"] else "", state],
				"", Callable(), UI.asset("roles", m["role"]))
			line.tooltip_text = ROLE_NAMES.get(m["role"], m["role"])
			if not m["vivant"]:
				line.modulate = Color(1, 1, 1, 0.45)
			box.add_child(line)
		_body.add_child(box)


func _render_launch() -> void:
	_body.add_child(UI.section("Nouvelle expédition"))
	var zone := _option(ZONES.map(func(z: String) -> String: return ZONE_NAMES[z]))
	var days := _option(DURATIONS.map(func(d: int) -> String: return "%d jours" % d))
	var size := SpinBox.new()
	size.min_value = 10
	size.max_value = int(_info.get("qg", {}).get("max_joueurs", 15))
	size.value = 12
	size.suffix = "joueurs"
	size.custom_minimum_size = Vector2(0, UI.BUTTON_HEIGHT)
	size.get_line_edit().add_theme_font_size_override("font_size", UI.FONT_SIZE)
	_body.add_child(zone)
	_body.add_child(days)
	_body.add_child(size)
	_body.add_child(UI.label("Inscriptions 24 h, départ à minuit.", 20))
	_body.add_child(UI.button("Ouvrir les inscriptions", func() -> void:
		_call("guilde_lancer_expedition", {"p_zone": ZONES[zone.selected],
			"p_max_days": DURATIONS[days.selected], "p_max_players": int(size.value)})))


func _render_chat() -> void:
	_chat_box = VBoxContainer.new()
	_body.add_child(_chat_box)
	var line := HBoxContainer.new()
	var msg_in := UI.input("Message")
	msg_in.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(msg_in)
	var send := func() -> void:
		if msg_in.text.strip_edges() == "":
			return
		var r := await Supabase.call_rpc("guilde_ecrire", {"p_text": msg_in.text})
		if r["ok"]:
			msg_in.text = ""
		else:
			_message.text = r["error"]
		await _refresh_chat()
	msg_in.text_submitted.connect(func(_t: String) -> void: send.call())
	var b := UI.button("Envoyer", send)
	b.custom_minimum_size = Vector2(150, UI.BUTTON_HEIGHT)
	line.add_child(b)
	_body.add_child(line)


func _refresh_chat() -> void:
	if _chat_box == null:
		return
	var r := await Supabase.call_rpc("guilde_chat")
	if not r["ok"] or _chat_box == null or not is_instance_valid(_chat_box):
		return
	UI.clear(_chat_box)
	var msgs: Array = r["data"]
	if msgs.is_empty():
		_chat_box.add_child(UI.label("Aucun message.", 22))
	for m: Dictionary in msgs.slice(maxi(msgs.size() - 8, 0)):
		var l := UI.label("%s %s : %s" % [_when(m["quand"]).substr(11), m.get("joueur", "?"), m["texte"]], 22)
		_chat_box.add_child(l)


func _render_hq(rank: String) -> void:
	var qg: Dictionary = _info.get("qg", {})
	var level := int(_info["guilde"]["niveau_qg"])
	_body.add_child(UI.section("QG · niveau %d/5" % level))
	_body.add_child(UI.label(str(qg.get("actuel", "")), 22))
	var next: Variant = qg.get("suivant")
	if next is Dictionary:
		var line := HBoxContainer.new()
		var l := UI.label("Niv. %d : %s" % [next["niveau"], next["description"]], 22)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(l)
		var have := int(qg.get("rare_en_banque", 0))
		line.add_child(UI.chip(UI.asset("icones", "minerai_rare"), "%d/%d" % [have, next["cout"]],
			Color.WHITE if have >= int(next["cout"]) else Color(1, 0.55, 0.45)))
		_body.add_child(line)
		if rank == "chef":
			_body.add_child(UI.button("Améliorer", _call.bind("guilde_ameliorer_qg", {})))


func _render_members(rank: String) -> void:
	for m: Dictionary in _info.get("membres", []):
		var id: String = m["id"]
		var text := "%s · %s" % [m["pseudo"], RANK_NAMES.get(m["rang"], m["rang"])]
		if id == Supabase.user_id:
			_body.add_child(UI.label(text + " (toi)"))
			continue
		var buttons := HBoxContainer.new()
		if rank == "chef":
			var next := "membre" if m["rang"] == "officier" else "officier"
			buttons.add_child(_small_button("Promouvoir" if next == "officier" else "Rétrograder",
				_call.bind("guilde_promouvoir", {"p_player_id": id, "p_rank": next})))
		var can_kick: bool = (rank == "chef" and m["rang"] != "chef") or (rank == "officier" and m["rang"] == "membre")
		if can_kick:
			buttons.add_child(_small_button("Exclure", _call.bind("guilde_exclure", {"p_player_id": id})))
		var line := HBoxContainer.new()
		var l := UI.label(text)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(l)
		line.add_child(buttons)
		_body.add_child(line)


func _render_requests() -> void:
	_body.add_child(UI.section("Recrutement"))
	var line := HBoxContainer.new()
	var invite_in := UI.input("Pseudo")
	invite_in.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(invite_in)
	var invite := UI.button("Inviter", func() -> void: _call("guilde_inviter", {"p_pseudo": invite_in.text}))
	invite.custom_minimum_size = Vector2(140, UI.BUTTON_HEIGHT)
	line.add_child(invite)
	_body.add_child(line)
	var guild_id: String = _info["guilde"]["id"]
	for r: Dictionary in _info.get("demandes", []):
		var params := {"p_guild_id": guild_id, "p_player_id": r["id"]}
		if r["type"] == "demande":
			var ask := HBoxContainer.new()
			var who := UI.label("%s veut entrer" % r["pseudo"])
			who.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			ask.add_child(who)
			ask.add_child(_small_button("Accepter", _call.bind("guilde_accepter", {"p_player_id": r["id"]})))
			ask.add_child(_small_button("Refuser", _call.bind("guilde_refuser", params)))
			_body.add_child(ask)
		else:
			_body.add_child(UI.row("%s · invité" % r["pseudo"], "Annuler", _call.bind("guilde_refuser", params)))


func _render_bank() -> void:
	_body.add_child(UI.section("Banque"))
	var bank: Dictionary = _info.get("banque", {})
	if bank.is_empty():
		_body.add_child(UI.label("Vide.", 22))
	else:
		_body.add_child(UI.costs(bank))


func _render_workshop(officer: bool) -> void:
	_body.add_child(UI.section("Atelier"))
	var pseudos: Array = (_info.get("membres", []) as Array).map(func(m: Dictionary) -> String: return m["pseudo"])
	for r: Dictionary in _atelier:
		var bank: Dictionary = _info.get("banque", {})
		var is_item: bool = r["type"] == "objet"
		var title := "%s%s" % ["✓ " if r["construite"] else "", r["nom"]]
		var line := HBoxContainer.new()
		line.add_child(UI.picture(UI.asset("icones", str(r["code"]).trim_prefix("g_")), 56))
		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var lock := "" if r["debloquee"] else " · QG %d" % r["niveau_qg"]
		info.add_child(UI.label("%s\n%s%s" % [title, r["effet"], lock], 22))
		info.add_child(UI.costs(r["ingredients"], bank, true))
		line.add_child(info)
		var for_whom: OptionButton = null
		if officer and not r["construite"]:
			if is_item:
				for_whom = OptionButton.new()
				for_whom.add_theme_font_size_override("font_size", 20)
				for p: String in pseudos:
					for_whom.add_item(p)
				line.add_child(for_whom)
			var b := _small_button("Fabriquer" if is_item else "Construire", func() -> void:
				var params := {"p_code": r["code"]}
				if for_whom != null:
					params["p_pseudo"] = pseudos[for_whom.selected]
				_call("guilde_fabriquer", params))
			b.disabled = not (r["debloquee"] and r["possible"])
			line.add_child(b)
		if not r["debloquee"]:
			line.modulate = Color(1, 1, 1, 0.5)
		_body.add_child(line)


func _render_journal() -> void:
	_body.add_child(UI.section("Journal"))
	var journal: Array = _info.get("journal", [])
	if journal.is_empty():
		_body.add_child(UI.label("Rien pour l'instant.", 22))
	for j: Dictionary in journal:
		_body.add_child(UI.label(_journal_text(j), 22))


func _journal_text(j: Dictionary) -> String:
	var who: String = str(j["joueur"]) if j.get("joueur") != null else ""
	var d: Dictionary = j["details"]
	match j["type"]:
		"creation":
			return "%s fonde la guilde" % who
		"arrivee":
			return "%s rejoint la guilde" % who
		"depart":
			return "%s quitte la guilde" % who
		"exclusion":
			return "%s est exclu" % who
		"rang":
			return "%s devient %s" % [who, RANK_NAMES.get(d.get("rang", ""), "").to_lower()]
		"expedition_lancee":
			return "%s lance une expédition : %s, %d jours" % [who, ZONE_NAMES.get(d.get("zone"), ""), d.get("jours", 0)]
		"expedition_partie":
			return "Départ d'une expédition avec %d joueurs" % d.get("inscrits", 0)
		"expedition_annulee":
			return "Expédition annulée : %d inscrits seulement" % d.get("inscrits", 0)
		"expedition_rentree":
			var loot: Dictionary = d.get("butin", {})
			var parts: PackedStringArray = []
			for k: String in loot:
				parts.append("%d %s" % [loot[k], UI.nice(k)])
			var n := int(d.get("survivants", 0))
			return "Une expédition rentre au jour %d avec %d survivant%s. Banque : %s" % [
				d.get("jour", 0), n, "s" if n > 1 else "", ", ".join(parts) if not parts.is_empty() else "rien"]
		"atelier_objet":
			return "%s reçoit : %s (atelier de guilde)" % [who, d.get("objet", "")]
		"atelier_amelioration":
			return "%s construit l'amélioration : %s" % [who, d.get("amelioration", "")]
		"qg":
			return "%s améliore le quartier général au niveau %d" % [who, d.get("niveau", 0)]
		"succession":
			return "%s devient chef, l'ancien chef était absent" % who
		"reputation":
			return "La guilde gagne %d de réputation" % d.get("points", 0)
		"expedition_perdue":
			return "Une expédition est anéantie au jour %d. Tout est perdu." % d.get("jour", 0)
	return j["type"]


# --- Outils ---------------------------------------------------------------------

func _call(function_name: String, params: Dictionary) -> void:
	if _busy:
		return
	_busy = true
	var r := await Supabase.call_rpc(function_name, params)
	_message.text = "C'est fait." if r["ok"] else r["error"]
	await refresh()
	_busy = false


func _small_button(text: String, on_pressed: Callable) -> Button:
	var b := UI.button(text, on_pressed)
	b.custom_minimum_size = Vector2(0, 60)
	b.add_theme_font_size_override("font_size", 22)
	return b


func _option(items: Array) -> OptionButton:
	var o := OptionButton.new()
	o.custom_minimum_size = Vector2(0, UI.BUTTON_HEIGHT)
	o.add_theme_font_size_override("font_size", UI.FONT_SIZE)
	for it: String in items:
		o.add_item(it)
	return o


## « 2026-12-06T23:00:00+00:00 » devient « le 07/12 à 00:00 » (heure du téléphone).
func _when(iso: Variant) -> String:
	if iso == null:
		return "?"
	var unix := Time.get_unix_time_from_datetime_string(str(iso).substr(0, 19))
	var offset: int = Time.get_time_zone_from_system()["bias"] * 60
	var t := Time.get_datetime_dict_from_unix_time(int(unix) + offset)
	return "le %02d/%02d à %02d:%02d" % [t["day"], t["month"], t["hour"], t["minute"]]


func _back() -> void:
	get_tree().change_scene_to_file("res://scenes/expeditions.tscn")

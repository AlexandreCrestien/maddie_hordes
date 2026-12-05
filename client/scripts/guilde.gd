extends Control
## Écran de guilde. Sans guilde : invitations, création, liste des guildes.
## Avec une guilde : message du jour, suivi des expéditions, lancement (officiers), membres,
## demandes, banque et journal. Toutes les règles sont vérifiées par le serveur.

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
var _col: VBoxContainer
var _message: Label
var _body: VBoxContainer
var _busy := false
var _chat_box: VBoxContainer
var _chat_timer: Timer


func _ready() -> void:
	_col = UI.screen(self)
	_col.add_child(UI.title("Guilde"))
	_message = UI.label("")
	_message.add_theme_color_override("font_color", Color(1, 0.85, 0.6))
	_col.add_child(_message)
	_body = VBoxContainer.new()
	_body.add_theme_constant_override("separation", 14)
	_col.add_child(_body)
	_col.add_child(UI.button("Actualiser", refresh))
	_col.add_child(UI.button("Retour aux expéditions", _back))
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
	UI.clear(_body)
	_chat_box = null
	if _info.get("guilde") == null:
		_chat_timer.stop()
		_render_without_guild()
	else:
		_render_guild()
		_chat_timer.start()
		await _refresh_chat()


# --- Sans guilde ----------------------------------------------------------------

func _render_without_guild() -> void:
	var invitations: Array = _info.get("invitations", [])
	if not invitations.is_empty():
		_body.add_child(UI.section("Invitations"))
		for inv: Dictionary in invitations:
			var id: String = inv["guild_id"]
			_body.add_child(UI.row("%s [%s]" % [inv["nom"], inv["tag"]], "Accepter",
				_call.bind("guilde_demander", {"p_guild_id": id})))
			_body.add_child(UI.button("Refuser %s" % inv["nom"],
				_call.bind("guilde_refuser", {"p_guild_id": id, "p_player_id": Supabase.user_id})))

	_body.add_child(UI.section("Créer une guilde"))
	var name_in := UI.input("Nom de la guilde")
	var tag_in := UI.input("Tag (3 ou 4 lettres)")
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
		var text := "%s [%s] · %d membres · %d de réputation" % [g["nom"], g["tag"], g["membres"], g.get("reputation", 0)]
		if g["id"] in asked:
			_body.add_child(UI.label(text + " · demande envoyée"))
		else:
			_body.add_child(UI.row(text, "Demander", _call.bind("guilde_demander", {"p_guild_id": g["id"]})))


# --- Avec une guilde -------------------------------------------------------------

func _render_guild() -> void:
	var g: Dictionary = _info["guilde"]
	var rank: String = _info["mon_rang"]
	var officer := rank in ["chef", "officier"]
	var members: Array = _info.get("membres", [])
	_body.add_child(UI.section("%s [%s]" % [g["nom"], g["tag"]]))
	_body.add_child(UI.label("Ton rang : %s · %d/%d membres · Réputation %d" % [
		RANK_NAMES.get(rank, rank), members.size(), int(g["taille_max"]), int(g.get("reputation", 0))]))
	if str(g["motd"]) != "":
		_body.add_child(UI.label("« %s »" % g["motd"]))
	if rank == "chef":
		var motd_in := UI.input("Message du jour")
		motd_in.text = g["motd"]
		_body.add_child(motd_in)
		_body.add_child(UI.button("Publier le message", func() -> void:
			_call("guilde_message_du_jour", {"p_text": motd_in.text})))

	_render_tracking()
	_render_chat()
	_render_hq(rank)
	if officer:
		_render_launch()
	_render_members(rank)
	if officer:
		_render_requests()
	_render_bank()
	_render_workshop(officer)
	_render_journal()
	_body.add_child(UI.button("Quitter la guilde", _call.bind("guilde_quitter", {})))


func _render_tracking() -> void:
	_body.add_child(UI.section("Expéditions de la guilde"))
	if _suivi.is_empty():
		_body.add_child(UI.label("Aucune expédition pour le moment."))
	for e: Dictionary in _suivi:
		var box := VBoxContainer.new()
		var status: String = e["statut"]
		var head := "%s · %s" % [ZONE_NAMES.get(e["zone"], e["zone"]), STATUS_NAMES.get(status, status)]
		if status == "en_cours":
			head += " · jour %d/%d" % [e["jour"], e["jours_max"]]
		elif status == "terminee" and e.get("fin") != null:
			head += " (%s)" % END_REASONS.get(e["fin"], e["fin"])
		var title := UI.label(head, UI.FONT_SIZE + 2)
		title.add_theme_color_override("font_color", Color(0.95, 0.78, 0.45))
		box.add_child(title)

		var members: Array = e.get("membres", [])
		var lines: PackedStringArray = []
		if status == "inscription":
			lines.append("%d/%d inscrits · départ %s si 5 inscrits ou plus" % [
				members.size(), e["places"], _when(e.get("fin_inscriptions"))])
		elif status == "en_cours":
			lines.append("Vivants %d · Morts %d · %s au camp : %d" % [
				e["vivants"], e["morts"], UI.nice(e["ressource_rare"]), e["rare_au_camp"]])
			lines.append("Prochaine attaque : %s" % _when(e.get("prochaine_nuit")))
			if int(e["votes_retraite"]) > 0:
				lines.append("Retraite : %d/%d pour" % [e["votes_retraite"], e["vivants"]])
		elif status == "terminee":
			lines.append("%d survivant%s · %d mort%s" % [e["vivants"], "s" if int(e["vivants"]) > 1 else "",
				e["morts"], "s" if int(e["morts"]) > 1 else ""])
		if not lines.is_empty():
			box.add_child(UI.label("\n".join(lines), 22))

		for m: Dictionary in members:
			var state := "inscrit"
			if status == "en_cours":
				state = "mort" if not m["vivant"] else ("a agi aujourd'hui" if m["a_agi"] else "n'a pas encore agi")
			elif status == "terminee":
				state = "rentré" if m["vivant"] else "mort"
			if status == "en_cours" and m["vivant"] and not m["au_camp"]:
				state += ", hors du camp"
			var line := UI.row("%s%s · %s · %s" % [m["pseudo"], " (renfort)" if m["renfort"] else "",
				ROLE_NAMES.get(m["role"], m["role"]), state], "", Callable(), UI.asset("roles", m["role"]))
			if not m["vivant"]:
				line.modulate = Color(1, 1, 1, 0.45)
			box.add_child(line)
		_body.add_child(box)


func _render_launch() -> void:
	_body.add_child(UI.section("Lancer une expédition"))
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
	_body.add_child(UI.label("Les inscriptions durent au moins 24 h et l'expédition part au minuit suivant.", 20))
	_body.add_child(UI.button("Lancer les inscriptions", func() -> void:
		_call("guilde_lancer_expedition", {"p_zone": ZONES[zone.selected],
			"p_max_days": DURATIONS[days.selected], "p_max_players": int(size.value)})))


func _render_chat() -> void:
	_body.add_child(UI.section("Chat de guilde"))
	_chat_box = VBoxContainer.new()
	_body.add_child(_chat_box)
	var line := HBoxContainer.new()
	var msg_in := UI.input("Écrire à la guilde")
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
	_body.add_child(UI.section("Quartier général · niveau %d/5" % level))
	_body.add_child(UI.label(str(qg.get("actuel", "")), 22))
	var next: Variant = qg.get("suivant")
	if next is Dictionary:
		_body.add_child(UI.label("Niveau %d : %s. Coût : %d ressources rares (%d en banque)." % [
			next["niveau"], next["description"], next["cout"], qg.get("rare_en_banque", 0)], 22))
		if rank == "chef":
			_body.add_child(UI.button("Améliorer le quartier général", _call.bind("guilde_ameliorer_qg", {})))
	else:
		_body.add_child(UI.label("Niveau maximum atteint.", 22))


func _render_members(rank: String) -> void:
	_body.add_child(UI.section("Membres"))
	for m: Dictionary in _info.get("membres", []):
		var id: String = m["id"]
		var text := "%s · %s" % [m["pseudo"], RANK_NAMES.get(m["rang"], m["rang"])]
		if id == Supabase.user_id:
			_body.add_child(UI.label(text + " (toi)"))
			continue
		var buttons := HBoxContainer.new()
		if rank == "chef":
			var next := "membre" if m["rang"] == "officier" else "officier"
			buttons.add_child(_small_button("Nommer %s" % RANK_NAMES[next].to_lower(),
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
	_body.add_child(UI.section("Demandes et invitations"))
	var invite_in := UI.input("Pseudo à inviter")
	_body.add_child(invite_in)
	_body.add_child(UI.button("Inviter", func() -> void: _call("guilde_inviter", {"p_pseudo": invite_in.text})))
	var guild_id: String = _info["guilde"]["id"]
	for r: Dictionary in _info.get("demandes", []):
		var params := {"p_guild_id": guild_id, "p_player_id": r["id"]}
		if r["type"] == "demande":
			_body.add_child(UI.row("%s demande à entrer" % r["pseudo"], "Accepter",
				_call.bind("guilde_accepter", {"p_player_id": r["id"]})))
			_body.add_child(UI.button("Refuser %s" % r["pseudo"], _call.bind("guilde_refuser", params)))
		else:
			_body.add_child(UI.row("%s est invité" % r["pseudo"], "Annuler", _call.bind("guilde_refuser", params)))


func _render_bank() -> void:
	_body.add_child(UI.section("Banque de guilde"))
	var bank: Dictionary = _info.get("banque", {})
	if bank.is_empty():
		_body.add_child(UI.label("Vide. Les ressources rapportées par les expéditions arrivent ici."))
	for res: String in bank:
		_body.add_child(UI.row("%s : %d" % [UI.nice(res), bank[res]], "", Callable(), UI.asset("icones", res)))


func _render_workshop(officer: bool) -> void:
	_body.add_child(UI.section("Atelier de guilde"))
	_body.add_child(UI.label("Les officiers transforment les ressources de la banque en équipement pour un membre "
		+ "ou en améliorations permanentes pour les expéditions de la guilde.", 20))
	var pseudos: Array = (_info.get("membres", []) as Array).map(func(m: Dictionary) -> String: return m["pseudo"])
	for r: Dictionary in _atelier:
		var parts: PackedStringArray = []
		var bank: Dictionary = _info.get("banque", {})
		for k: String in r["ingredients"]:
			parts.append("%d %s (%d)" % [r["ingredients"][k], UI.nice(k), int(bank.get(k, 0))])
		var is_item: bool = r["type"] == "objet"
		var title := "%s%s" % ["✓ " if r["construite"] else "", r["nom"]]
		var line := UI.row(title, "", Callable(), UI.asset("icones", str(r["code"]).trim_prefix("g_")))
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
		var lock := "" if r["debloquee"] else " · QG niveau %d" % r["niveau_qg"]
		_body.add_child(UI.label("     %s · %s%s" % [r["effet"], ", ".join(parts), lock], 20))


func _render_journal() -> void:
	_body.add_child(UI.section("Journal de guilde"))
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

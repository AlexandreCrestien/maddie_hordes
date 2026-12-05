extends Control
## Écran du camp : état du joueur, carte 9 × 9, actions, sac, réserve, chantiers, craft,
## membres et journal. Toutes les règles sont appliquées par le serveur : cet écran lit
## l'état, envoie des actions (RPC) et affiche le résultat ou l'erreur.

const MAP_RADIUS := 4
const TILE_SIZE := 72
const ROLE_NAMES := {
	"eclaireur": "Éclaireur", "batisseur": "Bâtisseur", "artisan": "Artisan",
	"garde": "Garde", "intendant": "Intendant",
}
const ZONE_NAMES := {"foret": "Forêt ancienne", "mine": "Mine abandonnée"}
## Couleur de la carte la nuit (de 20 h à 6 h, heure du téléphone).
const NIGHT_TINT := Color(0.55, 0.6, 0.95)
## Créatures de chaque zone (affichage seulement).
const ZONE_CREATURES := {
	"foret": [["loup_sinistre", "Loup sinistre"], ["araignee_geante", "Araignée géante"],
		["sylvain_corrompu", "Sylvain corrompu"]],
	"mine": [["gobelin", "Gobelin"], ["kobold", "Kobold"], ["troll_des_cavernes", "Troll des cavernes"]],
}
const END_REASONS := {"retraite": "retraite, le butin rentre à la banque de guilde",
	"rapatriement": "rapatriement", "aneantie": "camp anéanti"}
## Compétences de métier : [niveau, texte, code, au camp seulement].
const SKILLS := {
	"eclaireur": [[50, "Retour au camp (1 PA)", "retour_camp", false]],
	"batisseur": [[50, "Fortifier (+5 cette nuit)", "fortifier", true]],
	"garde": [[50, "Dernier rempart (+30)", "dernier_rempart", true]],
	"intendant": [[40, "Réserves (pas de faim cette nuit)", "reserves", false], [50, "Festin (+1 PA pour tous)", "festin", true]],
}
const ECLATS := [["Second souffle", "second_souffle"], ["Retour éclair", "retour_eclair"],
	["Veille", "veille"], ["Fouille sûre", "fouille_sure"]]
const SKILL_NAMES := {"retour_camp": "le retour au camp", "fortifier": "fortifier", "dernier_rempart": "le dernier rempart",
	"reserves": "les réserves", "festin": "le festin", "second_souffle": "second souffle",
	"retour_eclair": "retour éclair", "veille": "veille", "fouille_sure": "fouille sûre"}
## Effet des améliorations du camp (chantiers sans défense).
const CAMP_EFFECTS := {
	"tonneau_de_pluie": "+2 eau chaque matin", "fumoir": "1 vivres → 2 rations chaque matin",
	"dortoir": "+1 PA pour tous chaque matin", "puits": "+3 eau chaque matin",
}
const DEATH_CAUSES := {"soif": "de soif", "dehors": "dehors, la nuit", "attaque": "pendant l'attaque"}

var _exp: Dictionary = {}
var _me: Dictionary = {}
var _members: Array = []
var _pseudos: Dictionary = {}
var _stock: Array = []
var _bag: Array = []
var _types: Array = []
var _buildings: Dictionary = {}
var _recipes: Array = []
var _tiles: Dictionary = {}
var _journal: Array = []
var _levels: Dictionary = {}
var _usable: Dictionary = {}
## Atelier affiché dans le menu de fabrication.
var _workshop := "etabli"

var _header: Label
var _message: Label
var _map: GridContainer
var _actions: HFlowContainer
var _bag_box: VBoxContainer
var _stock_box: VBoxContainer
var _build_box: VBoxContainer
var _craft_box: VBoxContainer
var _members_box: VBoxContainer
var _threat_box: HBoxContainer
var _journal_box: VBoxContainer
var _busy := false


func _ready() -> void:
	var col := UI.screen(self)
	_header = UI.label("Chargement…")
	col.add_child(_header)
	_message = UI.label("")
	_message.add_theme_color_override("font_color", Color(1, 0.85, 0.6))
	col.add_child(_message)

	col.add_child(UI.section("Menace de la zone"))
	_threat_box = HBoxContainer.new()
	_threat_box.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_child(_threat_box)

	col.add_child(UI.section("Carte"))
	col.add_child(UI.label("Touche une case voisine pour t'y déplacer. ● : toi.", 20))
	_map = GridContainer.new()
	_map.columns = MAP_RADIUS * 2 + 1
	_map.add_theme_constant_override("h_separation", 2)
	_map.add_theme_constant_override("v_separation", 2)
	col.add_child(_map)

	col.add_child(UI.section("Actions"))
	_actions = HFlowContainer.new()
	col.add_child(_actions)

	_bag_box = _add_section(col, "Ton sac")
	_stock_box = _add_section(col, "Réserve du camp")
	_build_box = _add_section(col, "Chantiers")
	_craft_box = _add_section(col, "Ateliers")
	_members_box = _add_section(col, "Expédition")
	_journal_box = _add_section(col, "Journal du camp")

	col.add_child(UI.button("Actualiser", refresh))
	col.add_child(UI.button("Retour aux expéditions", _back))
	await refresh()


func _add_section(col: VBoxContainer, title: String) -> VBoxContainer:
	col.add_child(UI.section(title))
	var box := VBoxContainer.new()
	col.add_child(box)
	return box


# --- Chargement ---------------------------------------------------------------

func refresh() -> void:
	var id := Supabase.expedition_id
	var eq := "expedition_id=eq." + id
	var calls := {
		"exp": ["expeditions", "select=*&id=eq." + id],
		"members": ["expedition_members", "select=*,profiles(pseudo)&%s&order=joined_at" % eq],
		"stock": ["camp_stock", "select=resource,quantity&%s&quantity=gt.0&order=resource" % eq],
		"bag": ["inventory", "select=resource,quantity&%s&player_id=eq.%s&quantity=gt.0&order=resource" % [eq, Supabase.user_id]],
		"types": ["building_types", "select=*&order=defense"],
		"buildings": ["buildings", "select=*&" + eq],
		"recipes": ["recipes", "select=*&order=artisan_level,code"],
		"usable": ["usable_items", "select=*"],
		"tiles": ["tiles", "select=x,y,searches_left&" + eq],
		"journal": ["journal", "select=*&%s&order=id.desc&limit=20" % eq],
	}
	var data := {}
	for key: String in calls:
		var r := await Supabase.select_rows(calls[key][0], calls[key][1])
		if not r["ok"]:
			_message.text = r["error"]
			return
		data[key] = r["data"]

	if (data["exp"] as Array).is_empty():
		_message.text = "Expédition introuvable"
		return
	_exp = data["exp"][0]
	_members = data["members"]
	_stock = data["stock"]
	_bag = data["bag"]
	_types = data["types"]
	_recipes = data["recipes"]
	_usable.clear()
	for u: Dictionary in data["usable"]:
		_usable[u["resource"]] = u["effet"]
	_journal = data["journal"]
	_buildings.clear()
	for b: Dictionary in data["buildings"]:
		_buildings[b["code"]] = b
	_tiles.clear()
	for t: Dictionary in data["tiles"]:
		_tiles[Vector2i(int(t["x"]), int(t["y"]))] = int(t["searches_left"])
	var ids: Array = _members.map(func(m: Dictionary) -> String: return m["player_id"])
	var lv := await Supabase.call_rpc("niveaux_joueurs", {"p_players": ids})
	_levels = lv["data"] if lv["ok"] and lv["data"] is Dictionary else {}
	_pseudos.clear()
	_me = {}
	for m: Dictionary in _members:
		var profile: Dictionary = m.get("profiles", {}) if m.get("profiles") is Dictionary else {}
		_pseudos[m["player_id"]] = profile.get("pseudo", "?")
		if m["player_id"] == Supabase.user_id:
			_me = m
	_render()


# --- Affichage ----------------------------------------------------------------

func _render() -> void:
	var gate := "ouverte" if _exp["gate_open"] else "fermée"
	var lines := ["%s · Jour %d/%d · Défense %d · Porte %s" % [
		ZONE_NAMES.get(_exp["zone"], _exp["zone"]), _exp["day"], _exp["max_days"], _exp["defense"], gate]]
	if _exp["status"] != "en_cours":
		lines.append("Expédition terminée.")
	if _me.is_empty():
		lines.append("Tu ne fais pas partie de cette expédition.")
	elif not _me["alive"]:
		lines.append("Tu as quitté l'expédition (jour %d)." % _me["died_on_day"])
	else:
		var where := "au camp" if _at_camp() else "en (%d, %d)" % [_me["pos_x"], _me["pos_y"]]
		lines.append("%s · %d PA · %s" % [ROLE_NAMES.get(_me["role"], _me["role"]), _me["action_points"], where])
		var votes := _members.filter(func(m: Dictionary) -> bool: return m["alive"] and m.get("retreat_vote", false)).size()
		if votes > 0:
			var alive := _members.filter(func(m: Dictionary) -> bool: return m["alive"]).size()
			lines.append("Retraite : %d/%d pour (plus de la moitié = départ à minuit)" % [votes, alive])
		lines.append("A mangé : %s · A bu : %s%s" % [
			"oui" if _me["ate_today"] else "non", "oui" if _me["drank_today"] else "non",
			" · De garde cette nuit" if _me["on_guard"] else ""])
	_header.text = "\n".join(lines)

	_render_threat()
	_render_map()
	_render_actions()
	_render_bag()
	_render_stock()
	_render_buildings()
	_render_crafts()
	_render_members()
	_render_journal()


func _render_threat() -> void:
	UI.clear(_threat_box)
	for c: Array in ZONE_CREATURES.get(_exp["zone"], []):
		var v := VBoxContainer.new()
		v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var pic := TextureRect.new()
		pic.texture = UI.asset("creatures", c[0])
		pic.custom_minimum_size = Vector2(150, 150)
		pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		v.add_child(pic)
		var l := UI.label(c[1], 20)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		v.add_child(l)
		_threat_box.add_child(v)


func _render_map() -> void:
	UI.clear(_map)
	var zone: String = _exp["zone"]
	var me_pos := _my_pos()
	var deposit := Vector2i(int(_exp["deposit_x"]), int(_exp["deposit_y"]))
	var hour: int = Time.get_datetime_dict_from_system()["hour"]
	_map.modulate = NIGHT_TINT if hour >= 20 or hour < 6 else Color.WHITE
	for y in range(-MAP_RADIUS, MAP_RADIUS + 1):
		for x in range(-MAP_RADIUS, MAP_RADIUS + 1):
			var pos := Vector2i(x, y)
			var b := Button.new()
			b.custom_minimum_size = Vector2(TILE_SIZE, TILE_SIZE)
			b.add_theme_font_size_override("font_size", 30)
			b.expand_icon = true
			for state: String in ["normal", "hover", "pressed", "focus", "disabled"]:
				b.add_theme_stylebox_override(state, StyleBoxEmpty.new())
			b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
			var tile_name: String
			if pos == Vector2i.ZERO:
				tile_name = "camp"
			elif pos == deposit:
				tile_name = "gisement_" + zone
			else:
				# Variante stable pour chaque case, pour éviter l'effet papier peint.
				# Le sol nu (variantes 2 et 3) est plus fréquent que la tuile détaillée.
				var variant := posmod((x * 73856093) ^ (y * 19349663), 5)
				tile_name = zone if variant == 0 else "%s_%d" % [zone, 2 + variant % 2]
			b.icon = UI.asset("tuiles", tile_name)
			if pos == me_pos and not _me.is_empty():
				b.text = "●"
				b.add_theme_color_override("font_color", Color(1, 0.85, 0.3))
			if _tiles.get(pos, 1) == 0:
				b.self_modulate = Color(0.5, 0.5, 0.5)
			var delta := pos - me_pos
			if abs(delta.x) + abs(delta.y) == 1:
				b.pressed.connect(_act.bind("action_deplacer", {"p_dx": delta.x, "p_dy": delta.y}))
			elif pos != me_pos:
				b.focus_mode = Control.FOCUS_NONE
				b.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_map.add_child(b)


func _render_actions() -> void:
	UI.clear(_actions)
	var deposit := Vector2i(int(_exp["deposit_x"]), int(_exp["deposit_y"]))
	if not _at_camp():
		_add_action("Fouiller", "action_fouiller")
	if _my_pos() == deposit:
		_add_action("Récolter le gisement", "action_recolter")
	_add_action("Manger", "action_manger")
	_add_action("Boire", "action_boire")
	if _at_camp():
		_add_action("Monter la garde", "action_garde")
		if _exp["gate_open"]:
			_add_action("Fermer la porte", "action_porte", {"p_ouverte": false})
		else:
			_add_action("Ouvrir la porte", "action_porte", {"p_ouverte": true})
	if _is_built("tour_de_guet"):
		_add_action("Prévision de l'attaque", "prevision_attaque")
	if not _me.is_empty() and _me["alive"] and _exp["status"] == "en_cours":
		var lvl := _role_level(_me)
		for sk: Array in SKILLS.get(_me["role"], []):
			if lvl >= int(sk[0]) and (not bool(sk[3]) or _at_camp()):
				_add_action(sk[1], "action_competence", {"p_code": sk[2]})
		var eclats := int(_me.get("eclats_left", 0))
		if eclats > 0:
			for e: Array in ECLATS:
				if (e[1] != "veille" or _at_camp()) and (e[1] != "fouille_sure" or not _at_camp()):
					_add_action("%s (éclat, %d)" % [e[0], eclats], "action_eclat", {"p_code": e[1]})
		if _me.get("retreat_vote", false):
			_add_action("Annuler mon vote de retraite", "action_retraite", {"p_vote": false})
		else:
			_add_action("Voter la retraite", "action_retraite", {"p_vote": true})


func _add_action(text: String, function_name: String, params: Dictionary = {}) -> void:
	var b := UI.button(text, _act.bind(function_name, params))
	b.custom_minimum_size = Vector2(200, UI.BUTTON_HEIGHT)
	_actions.add_child(b)


func _render_bag() -> void:
	UI.clear(_bag_box)
	if _bag.is_empty():
		_bag_box.add_child(UI.label("Vide."))
	var alive: bool = not _me.is_empty() and _me["alive"] and _exp["status"] == "en_cours"
	for item: Dictionary in _bag:
		var res: String = item["resource"]
		var qty := int(item["quantity"])
		var line := UI.row("%s × %d" % [UI.nice(res), qty], "", Callable(), UI.asset("icones", res))
		if alive and _usable.has(res):
			var use := _small_button("Utiliser", _act.bind("action_utiliser", {"p_resource": res}))
			use.tooltip_text = _usable[res]
			line.add_child(use)
		if alive and _at_camp():
			line.add_child(_small_button("Déposer", _act.bind("action_deposer", {"p_resource": res, "p_qty": qty})))
		_bag_box.add_child(line)
		if alive and _usable.has(res):
			var hint := UI.label("     " + _usable[res], 18)
			hint.modulate = Color(1, 1, 1, 0.7)
			_bag_box.add_child(hint)
	if not _me.is_empty() and _me.get("torch_lit", false):
		_bag_box.add_child(UI.label("Torche allumée : ta prochaine fouille trouvera à coup sûr.", 20))


func _small_button(text: String, on_pressed: Callable) -> Button:
	var b := UI.button(text, on_pressed)
	b.custom_minimum_size = Vector2(130, 60)
	b.add_theme_font_size_override("font_size", 22)
	return b


func _render_stock() -> void:
	UI.clear(_stock_box)
	if _stock.is_empty():
		_stock_box.add_child(UI.label("La réserve est vide."))
	for item: Dictionary in _stock:
		var text := "%s × %d" % [UI.nice(item["resource"]), item["quantity"]]
		if _at_camp():
			_stock_box.add_child(UI.row(text, "Prendre 1",
				_act.bind("action_prendre", {"p_resource": item["resource"], "p_qty": 1}),
				UI.asset("icones", item["resource"])))
		else:
			_stock_box.add_child(UI.row(text, "", Callable(), UI.asset("icones", item["resource"])))


func _render_buildings() -> void:
	UI.clear(_build_box)
	for t: Dictionary in _types:
		var code: String = t["code"]
		var b: Dictionary = _buildings.get(code, {})
		var defense := " (+%d déf.)" % t["defense"] if int(t["defense"]) > 0 else ""
		if CAMP_EFFECTS.has(code):
			defense = " (%s)" % CAMP_EFFECTS[code]
		if not b.is_empty() and b["built"]:
			_build_box.add_child(UI.row("✓ %s%s" % [t["nom"], defense], "", Callable(), UI.asset("batiments", code)))
			continue
		var progress := "%d/%d" % [b.get("progress", 0), t["ap_required"]]
		var detail := "lancé" if not b.is_empty() else "coût : " + _cost_text(t["cost"])
		if t["requires"] != null and not _is_built(t["requires"]):
			_build_box.add_child(UI.label("%s%s · après : %s" % [t["nom"], defense, t["requires"]]))
		elif _at_camp():
			_build_box.add_child(UI.row("%s%s · %s · %s" % [t["nom"], defense, progress, detail], "+1 PA",
				_act.bind("action_chantier", {"p_code": code, "p_pa": 1}), UI.asset("batiments", code)))
		else:
			_build_box.add_child(UI.label("%s%s · %s · %s" % [t["nom"], defense, progress, detail]))


func _render_crafts() -> void:
	UI.clear(_craft_box)
	# Onglets : un par atelier qui a des recettes.
	var shops: Array = []
	for r: Dictionary in _recipes:
		if not r["workshop"] in shops:
			shops.append(r["workshop"])
	if not _workshop in shops and not shops.is_empty():
		_workshop = shops[0]
	var tabs := HFlowContainer.new()
	for code: String in shops:
		var b := Button.new()
		b.text = _workshop_name(code)
		b.icon = UI.asset("batiments", code)
		b.expand_icon = true
		b.custom_minimum_size = Vector2(0, 64)
		b.add_theme_font_size_override("font_size", 20)
		b.add_theme_constant_override("icon_max_width", 44)
		b.toggle_mode = true
		b.button_pressed = code == _workshop
		if not _is_built(code):
			b.modulate = Color(1, 1, 1, 0.55)
		b.pressed.connect(func() -> void:
			_workshop = code
			_render_crafts())
		tabs.add_child(b)
	_craft_box.add_child(tabs)

	var built := _is_built(_workshop)
	var no_shop_ok: bool = _me.get("role") == "artisan" and _my_role_level() >= 20
	if not built:
		_craft_box.add_child(UI.label("%s : à construire dans les chantiers%s." % [_workshop_name(_workshop),
			" (artisan niveau 20 : tu peux fabriquer sans)" if no_shop_ok else ""], 22))
	for r: Dictionary in _recipes:
		if r["workshop"] != _workshop:
			continue
		var output := "+%d défense" % r["quantity"] if r["output"] == "defense" \
			else "%d %s" % [r["quantity"], UI.nice(r["output"])]
		var box := VBoxContainer.new()
		var head := UI.row("%s → %s" % [r["nom"], output], "", Callable(),
			UI.asset("icones", r["output"]) if r["output"] != "defense" else UI.asset("batiments", "pieux"))
		var missing := _missing(r["inputs"])
		var level := int(r.get("artisan_level", 0))
		var locked: bool = level > 0 and not (_me.get("role") == "artisan" and _my_role_level() >= level)
		var reason := ""
		if locked:
			reason = "Artisan niveau %d" % level
		elif not built and not no_shop_ok:
			reason = "Atelier à construire"
		elif missing != "":
			reason = "Manque : " + missing
		elif not _at_camp():
			reason = "Au camp seulement"
		var b := _small_button("Fabriquer", _act.bind("action_fabriquer", {"p_recipe": r["code"]}))
		b.disabled = reason != ""
		head.add_child(b)
		box.add_child(head)
		box.add_child(_inputs_row(r["inputs"], reason))
		if locked:
			box.modulate = Color(1, 1, 1, 0.5)
		_craft_box.add_child(box)


## Ligne des ingrédients avec leurs icônes et ce qui manque.
func _inputs_row(inputs: Dictionary, reason: String) -> HFlowContainer:
	var row := HFlowContainer.new()
	for k: String in inputs:
		var pic := TextureRect.new()
		pic.texture = UI.asset("icones", k)
		pic.custom_minimum_size = Vector2(36, 36)
		pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		row.add_child(pic)
		var l := UI.label("%d %s  " % [inputs[k], UI.nice(k)], 20)
		l.autowrap_mode = TextServer.AUTOWRAP_OFF
		if _stock_qty(k) < int(inputs[k]):
			l.add_theme_color_override("font_color", Color(1, 0.55, 0.45))
		row.add_child(l)
	if reason != "":
		var r := UI.label("· " + reason, 20)
		r.autowrap_mode = TextServer.AUTOWRAP_OFF
		r.modulate = Color(1, 1, 1, 0.7)
		row.add_child(r)
	return row


func _missing(inputs: Dictionary) -> String:
	var parts: PackedStringArray = []
	for k: String in inputs:
		var need := int(inputs[k]) - _stock_qty(k)
		if need > 0:
			parts.append("%d %s" % [need, UI.nice(k)])
	return ", ".join(parts)


func _stock_qty(resource: String) -> int:
	for s: Dictionary in _stock:
		if s["resource"] == resource:
			return int(s["quantity"])
	return 0


func _workshop_name(code: String) -> String:
	for t: Dictionary in _types:
		if t["code"] == code:
			return t["nom"]
	return UI.nice(code)


func _my_role_level() -> int:
	return 0 if _me.is_empty() else _role_level(_me)


func _render_members() -> void:
	UI.clear(_members_box)
	for m: Dictionary in _members:
		var state := "vivant" if m["alive"] else "sorti (jour %d)" % m["died_on_day"]
		var guard := " · de garde" if m["alive"] and m["on_guard"] else ""
		var line := UI.row("%s · %s niv. %d · %s%s" % [
			_pseudos.get(m["player_id"], "?"), ROLE_NAMES.get(m["role"], m["role"]), _role_level(m), state, guard],
			"", Callable(), UI.asset("roles", m["role"]))
		if not m["alive"]:
			line.modulate = Color(1, 1, 1, 0.45)
		_members_box.add_child(line)


func _render_journal() -> void:
	UI.clear(_journal_box)
	if _journal.is_empty():
		_journal_box.add_child(UI.label("Rien pour l'instant.", 22))
	for j: Dictionary in _journal:
		_journal_box.add_child(UI.label("J%d · %s" % [j["day"], _journal_text(j)], 22))


func _journal_text(j: Dictionary) -> String:
	var who: String = _pseudos.get(j["player_id"], "?") if j["player_id"] != null else ""
	var d: Dictionary = j["details"]
	match j["kind"]:
		"mort":
			return "%s est mort %s" % [who, DEATH_CAUSES.get(d.get("cause"), "")]
		"renvoi":
			return "%s est renvoyé pour inactivité" % who
		"attaque":
			var deaths := int(d.get("morts_soif", 0)) + int(d.get("morts_dehors", 0)) + int(d.get("morts_attaque", 0))
			var fury := int(d.get("morts_cumules", 0))
			return "Attaque de %d contre une défense de %d%s. Morts : %d. Survivants : %d" % [
				d.get("attaque", 0), d.get("defense", 0),
				" (fureur de %d mort%s)" % [fury, "s" if fury > 1 else ""] if fury > 0 else "",
				deaths, d.get("survivants", 0)]
		"depot":
			return "%s dépose %d %s" % [who, d.get("quantite", 0), UI.nice(d.get("ressource", ""))]
		"retrait":
			return "%s prend %d %s" % [who, d.get("quantite", 0), UI.nice(d.get("ressource", ""))]
		"chantier_lance":
			return "%s lance le chantier %s" % [who, d.get("chantier", "")]
		"construction":
			return "%s termine %s" % [who, d.get("chantier", "")]
		"fabrication":
			return "%s fabrique %s × %d" % [who, d.get("recette", ""), d.get("quantite", 0)]
		"porte":
			return "%s %s la porte" % [who, "ouvre" if d.get("ouverte", false) else "ferme"]
		"garde":
			return "%s monte la garde" % who
		"depart":
			return "Départ de l'expédition"
		"competence":
			return "%s utilise %s" % [who, SKILL_NAMES.get(d.get("code", ""), d.get("code", ""))]
		"eclat":
			return "%s fait une action d'éclat : %s" % [who, SKILL_NAMES.get(d.get("code", ""), d.get("code", ""))]
		"retraite_pour":
			return "%s vote la retraite" % who
		"retraite_contre":
			return "%s retire son vote de retraite" % who
		"fin":
			return "Fin de l'expédition : %s" % END_REASONS.get(d.get("raison", ""), d.get("raison", ""))
	return "%s %s" % [j["kind"], JSON.stringify(d)]


# --- Actions --------------------------------------------------------------------

func _act(function_name: String, params: Dictionary) -> void:
	if _busy:
		return
	_busy = true
	var full := params.duplicate()
	full["p_expedition_id"] = Supabase.expedition_id
	var r := await Supabase.call_rpc(function_name, full)
	_message.text = _result_text(function_name, r)
	await refresh()
	_busy = false


func _result_text(function_name: String, r: Dictionary) -> String:
	if not r["ok"]:
		return r["error"]
	var d: Variant = r["data"]
	match function_name:
		"action_fouiller":
			return "Tu trouves : %s." % UI.nice(d["trouve"]) if d["trouve"] != null else "Tu ne trouves rien."
		"action_recolter":
			return "Tu récoltes : %s." % UI.nice(d["recolte"])
		"action_chantier":
			return "Chantier terminé !" if d["termine"] else "Chantier : %d/%d." % [d["progression"], d["requis"]]
		"action_fabriquer":
			return "Fabriqué."
		"prevision_attaque":
			return "La tour de guet annonce une attaque de %d cette nuit." % d
		"action_competence", "action_eclat":
			if d is Dictionary and d.has("trouve"):
				return "Tu trouves : %s." % UI.nice(d["trouve"]) if d["trouve"] != null else "Tu ne trouves rien."
			return "C'est fait."
		"action_retraite":
			return "Retraite : %d pour sur %d vivants." % [d["pour"], d["vivants"]]
	return ""


func _back() -> void:
	get_tree().change_scene_to_file("res://scenes/expeditions.tscn")


# --- Outils ---------------------------------------------------------------------

func _role_level(m: Dictionary) -> int:
	var info: Dictionary = _levels.get(m["player_id"], {})
	var roles: Dictionary = info.get("metiers", {})
	return int(roles.get(m["role"], 1))


func _my_pos() -> Vector2i:
	return Vector2i(int(_me.get("pos_x", 0)), int(_me.get("pos_y", 0)))


func _at_camp() -> bool:
	return not _me.is_empty() and _me["alive"] and _my_pos() == Vector2i.ZERO


func _is_built(code: String) -> bool:
	return _buildings.has(code) and _buildings[code]["built"]


func _cost_text(cost: Dictionary) -> String:
	var parts: PackedStringArray = []
	for k: String in cost:
		parts.append("%d %s" % [cost[k], UI.nice(k)])
	return ", ".join(parts)

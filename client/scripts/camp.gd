extends Control
## Écran du camp, en onglets : Carte (carte 9 × 9 et actions), Sac (sac et réserve),
## Chantiers, Ateliers, Groupe (membres et journal). Toutes les règles sont appliquées par le serveur : cet écran lit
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
## Actualisation automatique (secondes).
const AUTO_REFRESH := 30.0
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
var _workshop := ""

var _screen: Dictionary = {}
var _message: Label
var _hud: HFlowContainer
var _map: GridContainer
var _actions: GridContainer
var _threat_box: HBoxContainer
var _bag_box: VBoxContainer
var _stock_box: GridContainer
var _stock_hint: Label
var _build_box: VBoxContainer
var _craft_box: VBoxContainer
var _members_box: VBoxContainer
var _journal_box: VBoxContainer
var _busy := false


func _ready() -> void:
	_screen = UI.tabbed_screen(self, "Camp", _back, [
		["Carte", UI.asset("tuiles", "camp")],
		["Sac", UI.asset("icones", "sac_de_cuir")],
		["Chantiers", UI.asset("batiments", "palissade")],
		["Ateliers", UI.asset("batiments", "forge")],
		["Groupe", UI.asset("roles", "garde")],
	])
	_hud = _screen["header"]
	_message = _screen["message"]
	var pages: Array = _screen["pages"]

	var map_page: VBoxContainer = pages[0]
	_map = GridContainer.new()
	_map.columns = MAP_RADIUS * 2 + 1
	_map.add_theme_constant_override("h_separation", 2)
	_map.add_theme_constant_override("v_separation", 2)
	map_page.add_child(_map)
	_actions = GridContainer.new()
	_actions.columns = 3
	_actions.add_theme_constant_override("h_separation", 6)
	_actions.add_theme_constant_override("v_separation", 6)
	map_page.add_child(_actions)

	var bag_page: VBoxContainer = pages[1]
	bag_page.add_child(UI.section("Sac"))
	_bag_box = VBoxContainer.new()
	bag_page.add_child(_bag_box)
	bag_page.add_child(UI.section("Réserve"))
	_stock_box = GridContainer.new()
	_stock_box.columns = 4
	_stock_box.add_theme_constant_override("h_separation", 6)
	_stock_box.add_theme_constant_override("v_separation", 6)
	bag_page.add_child(_stock_box)
	_stock_hint = UI.label("", 20)
	_stock_hint.modulate = Color(1, 1, 1, 0.6)
	bag_page.add_child(_stock_hint)

	_build_box = pages[2]
	_craft_box = pages[3]
	_members_box = VBoxContainer.new()
	pages[4].add_child(_members_box)
	pages[4].add_child(UI.section("Menace"))
	_threat_box = HBoxContainer.new()
	_threat_box.alignment = BoxContainer.ALIGNMENT_CENTER
	pages[4].add_child(_threat_box)
	pages[4].add_child(UI.section("Journal"))
	_journal_box = VBoxContainer.new()
	pages[4].add_child(_journal_box)

	var timer := Timer.new()
	timer.wait_time = AUTO_REFRESH
	timer.timeout.connect(func() -> void:
		if not _busy:
			refresh())
	add_child(timer)
	timer.start()
	await refresh()


## Pour les captures d'écran (tests/captures.gd).
func tab_count() -> int:
	return (_screen["pages"] as Array).size()


func show_tab(index: int) -> void:
	UI.select_tab(_screen, index)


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
	(_screen["title"] as Label).text = "%s · J%d/%d" % [ZONE_NAMES.get(_exp["zone"], _exp["zone"]),
		_exp["day"], _exp["max_days"]]
	_render_hud()
	_render_threat()
	_render_map()
	_render_actions()
	_render_bag()
	_render_stock()
	_render_buildings()
	_render_crafts()
	_render_members()
	_render_journal()


## Bandeau d'état : PA, défense, porte, faim, soif, retraite.
func _render_hud() -> void:
	UI.clear(_hud)
	if _exp["status"] != "en_cours":
		_hud.add_child(UI.chip(null, "Expédition terminée"))
	if _me.is_empty():
		_hud.add_child(UI.chip(null, "Pas inscrit"))
	elif not _me["alive"]:
		_hud.add_child(UI.chip(null, "† Sorti au jour %d" % _me["died_on_day"]))
	else:
		_hud.add_child(UI.chip(UI.asset("roles", _me["role"]), "%d PA" % _me["action_points"]))
	_hud.add_child(UI.chip(UI.asset("batiments", "palissade"), "%d" % _exp["defense"]))
	var gate := UI.chip(UI.asset("batiments", "herse"), "ouverte" if _exp["gate_open"] else "fermée",
		Color(1, 0.7, 0.5) if _exp["gate_open"] else Color.WHITE)
	_hud.add_child(gate)
	if not _me.is_empty() and _me["alive"]:
		_hud.add_child(_need_chip("ration", _me["ate_today"]))
		_hud.add_child(_need_chip("eau", _me["drank_today"]))
		if _me["on_guard"]:
			_hud.add_child(UI.chip(UI.asset("roles", "garde"), "de garde"))
	var votes := _members.filter(func(m: Dictionary) -> bool: return m["alive"] and m.get("retreat_vote", false)).size()
	if votes > 0:
		var alive := _members.filter(func(m: Dictionary) -> bool: return m["alive"]).size()
		var chip := UI.chip(null, "Retraite %d/%d" % [votes, alive], Color(1, 0.7, 0.5))
		chip.tooltip_text = "Plus de la moitié = départ à minuit"
		_hud.add_child(chip)


## Icône de nourriture ou d'eau : barrée en rouge si pas encore prise aujourd'hui.
func _need_chip(resource: String, done: bool) -> HBoxContainer:
	return UI.chip(UI.asset("icones", resource), "✓" if done else "✗",
		Color(0.6, 1, 0.6) if done else Color(1, 0.5, 0.45))


func _render_threat() -> void:
	UI.clear(_threat_box)
	for c: Array in ZONE_CREATURES.get(_exp["zone"], []):
		var pic := UI.picture(UI.asset("creatures", c[0]), 110)
		pic.tooltip_text = c[1]
		pic.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_threat_box.add_child(pic)


func _render_map() -> void:
	UI.clear(_map)
	var zone: String = _exp["zone"]
	var me_pos := _my_pos()
	var deposit := Vector2i(int(_exp["deposit_x"]), int(_exp["deposit_y"]))
	var hour: int = Time.get_datetime_dict_from_system()["hour"]
	_map.modulate = NIGHT_TINT if hour >= 20 or hour < 6 else Color.WHITE
	var can_move: bool = not _me.is_empty() and _me["alive"] and _exp["status"] == "en_cours"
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
			if can_move and abs(delta.x) + abs(delta.y) == 1:
				# Cases où l'on peut aller : bordure dorée, pas besoin d'explication.
				var frame := StyleBoxFlat.new()
				frame.bg_color = Color(0, 0, 0, 0)
				frame.set_border_width_all(3)
				frame.border_color = Color(1, 0.85, 0.3, 0.9)
				b.add_theme_stylebox_override("normal", frame)
				b.add_theme_stylebox_override("hover", frame)
				b.pressed.connect(_act.bind("action_deplacer", {"p_dx": delta.x, "p_dy": delta.y}))
			elif pos != me_pos:
				b.focus_mode = Control.FOCUS_NONE
				b.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_map.add_child(b)


func _render_actions() -> void:
	UI.clear(_actions)
	if _me.is_empty() or not _me["alive"] or _exp["status"] != "en_cours":
		return
	var deposit := Vector2i(int(_exp["deposit_x"]), int(_exp["deposit_y"]))
	if not _at_camp():
		_add_action("Fouiller", "action_fouiller")
	if _my_pos() == deposit:
		_add_action("Récolter", "action_recolter")
	_add_action("Manger", "action_manger")
	_add_action("Boire", "action_boire")
	if _at_camp():
		_add_action("Garde", "action_garde")
		if _exp["gate_open"]:
			_add_action("Fermer porte", "action_porte", {"p_ouverte": false})
		else:
			_add_action("Ouvrir porte", "action_porte", {"p_ouverte": true})
	if _is_built("tour_de_guet"):
		_add_action("Prévision", "prevision_attaque")
	var lvl := _role_level(_me)
	for sk: Array in SKILLS.get(_me["role"], []):
		if lvl >= int(sk[0]) and (not bool(sk[3]) or _at_camp()):
			_add_action(sk[1], "action_competence", {"p_code": sk[2]})
	var eclats := int(_me.get("eclats_left", 0))
	if eclats > 0:
		for e: Array in ECLATS:
			if (e[1] != "veille" or _at_camp()) and (e[1] != "fouille_sure" or not _at_camp()):
				_add_action("✦ %s" % e[0], "action_eclat", {"p_code": e[1]})
	if _me.get("retreat_vote", false):
		_add_action("Rester", "action_retraite", {"p_vote": false})
	else:
		_add_action("Retraite", "action_retraite", {"p_vote": true})


func _add_action(text: String, function_name: String, params: Dictionary = {}) -> void:
	var b := UI.button(text, _act.bind(function_name, params))
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.add_theme_font_size_override("font_size", 22)
	b.clip_text = true
	b.tooltip_text = text
	_actions.add_child(b)


func _render_bag() -> void:
	UI.clear(_bag_box)
	if _bag.is_empty():
		_bag_box.add_child(UI.label("Vide.", 22))
	var alive: bool = not _me.is_empty() and _me["alive"] and _exp["status"] == "en_cours"
	for item: Dictionary in _bag:
		var res: String = item["resource"]
		var qty := int(item["quantity"])
		var line := HBoxContainer.new()
		line.add_child(UI.picture(UI.asset("icones", res), 56))
		var text := "%s ×%d" % [UI.nice(res), qty]
		if _usable.has(res):
			text += "\n" + _usable[res]
		var l := UI.label(text, 22)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(l)
		if alive and _usable.has(res):
			line.add_child(_small_button("Utiliser", _act.bind("action_utiliser", {"p_resource": res})))
		if alive and _at_camp():
			line.add_child(_small_button("Déposer", _act.bind("action_deposer", {"p_resource": res, "p_qty": qty})))
		_bag_box.add_child(line)
	if not _me.is_empty() and _me.get("torch_lit", false):
		_bag_box.add_child(UI.chip(UI.asset("icones", "torche"), "Allumée : prochaine fouille sûre"))


func _small_button(text: String, on_pressed: Callable) -> Button:
	var b := UI.button(text, on_pressed)
	b.custom_minimum_size = Vector2(130, 60)
	b.add_theme_font_size_override("font_size", 22)
	return b


## Réserve : grille d'icônes. Toucher une ressource en prend une (au camp).
func _render_stock() -> void:
	UI.clear(_stock_box)
	if _stock.is_empty():
		_stock_box.add_child(UI.label("Vide.", 22))
	for item: Dictionary in _stock:
		var res: String = item["resource"]
		var b := Button.new()
		b.text = "×%d" % int(item["quantity"])
		b.icon = UI.asset("icones", res)
		b.expand_icon = true
		b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		b.add_theme_constant_override("icon_max_width", 60)
		b.add_theme_font_size_override("font_size", 22)
		b.custom_minimum_size = Vector2(0, 104)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.tooltip_text = UI.nice(res)
		if b.icon == null:
			b.text = "%s ×%d" % [UI.nice(res), int(item["quantity"])]
		if _at_camp():
			b.pressed.connect(_act.bind("action_prendre", {"p_resource": res, "p_qty": 1}))
		else:
			b.disabled = true
		_stock_box.add_child(b)
	_stock_hint.text = "" if _stock.is_empty() else ("Touche pour prendre 1." if _at_camp() else "Au camp seulement.")


func _render_buildings() -> void:
	UI.clear(_build_box)
	for t: Dictionary in _types:
		var code: String = t["code"]
		var b: Dictionary = _buildings.get(code, {})
		var effect := "+%d déf." % t["defense"] if int(t["defense"]) > 0 else ""
		if CAMP_EFFECTS.has(code):
			effect = CAMP_EFFECTS[code]
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 10)
		line.add_child(UI.picture(UI.asset("batiments", code), 64))
		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.add_theme_constant_override("separation", 2)
		line.add_child(info)
		var built: bool = not b.is_empty() and b["built"]
		var head := UI.label("%s%s  %s" % ["✓ " if built else "", t["nom"], effect], 24)
		info.add_child(head)
		_build_box.add_child(line)
		if built:
			head.add_theme_color_override("font_color", Color(0.6, 1, 0.6))
			continue
		var locked: bool = t["requires"] != null and not _is_built(t["requires"])
		if locked:
			info.add_child(UI.label("Après : " + _building_name(t["requires"]), 20))
			line.modulate = Color(1, 1, 1, 0.45)
			continue
		if b.is_empty():
			info.add_child(UI.costs(t["cost"], _stock_dict(), true))
		var bar := ProgressBar.new()
		bar.custom_minimum_size = Vector2(0, 22)
		bar.max_value = int(t["ap_required"])
		bar.value = int(b.get("progress", 0))
		bar.show_percentage = false
		bar.tooltip_text = "%d/%d PA" % [b.get("progress", 0), t["ap_required"]]
		info.add_child(bar)
		var go := _small_button("+1 PA", _act.bind("action_chantier", {"p_code": code, "p_pa": 1}))
		go.disabled = not _at_camp()
		line.add_child(go)


func _building_name(code: String) -> String:
	for t: Dictionary in _types:
		if t["code"] == code:
			return t["nom"]
	return UI.nice(code)


func _render_crafts() -> void:
	UI.clear(_craft_box)
	# Onglets : un par atelier qui a des recettes.
	var shops: Array = []
	for r: Dictionary in _recipes:
		if not r["workshop"] in shops:
			shops.append(r["workshop"])
	if not _workshop in shops and not shops.is_empty():
		# Par défaut, le premier atelier déjà construit.
		var ready: Array = shops.filter(_is_built)
		_workshop = ready[0] if not ready.is_empty() else shops[0]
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
	if not built and not no_shop_ok:
		var warn := UI.label("À construire (onglet Chantiers)", 22)
		warn.add_theme_color_override("font_color", UI.MESSAGE_COLOR)
		_craft_box.add_child(warn)
	var stock := _stock_dict()
	for r: Dictionary in _recipes:
		if r["workshop"] != _workshop:
			continue
		var is_defense: bool = r["output"] == "defense"
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 10)
		line.add_child(UI.picture(UI.asset("batiments", "pieux") if is_defense else UI.asset("icones", r["output"]), 64))
		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.add_child(UI.label("%s  %s" % [r["nom"], "+%d déf." % r["quantity"] if is_defense else "×%d" % r["quantity"]], 24))
		info.add_child(UI.costs(r["inputs"], stock, true))
		line.add_child(info)
		var level := int(r.get("artisan_level", 0))
		var locked: bool = level > 0 and not (_me.get("role") == "artisan" and _my_role_level() >= level)
		# Le bouton dit directement ce qui bloque, sans ligne d'explication.
		var label := "Fabriquer"
		if locked:
			label = "Artisan %d" % level
		elif not built and not no_shop_ok:
			label = "Atelier"
		elif not _at_camp():
			label = "Au camp"
		var b := _small_button(label, _act.bind("action_fabriquer", {"p_recipe": r["code"]}))
		b.custom_minimum_size = Vector2(150, 60)
		b.disabled = label != "Fabriquer" or _missing(r["inputs"]) != ""
		line.add_child(b)
		if locked:
			line.modulate = Color(1, 1, 1, 0.5)
		_craft_box.add_child(line)


func _stock_dict() -> Dictionary:
	var d := {}
	for s: Dictionary in _stock:
		d[s["resource"]] = int(s["quantity"])
	return d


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
	return _building_name(code)


func _my_role_level() -> int:
	return 0 if _me.is_empty() else _role_level(_me)


func _render_members() -> void:
	UI.clear(_members_box)
	for m: Dictionary in _members:
		var text := "%s · niv. %d" % [_pseudos.get(m["player_id"], "?"), _role_level(m)]
		if not m["alive"]:
			text += " · † J%d" % m["died_on_day"]
		elif m["on_guard"]:
			text += " · de garde"
		var line := UI.row(text, "", Callable(), UI.asset("roles", m["role"]))
		line.tooltip_text = ROLE_NAMES.get(m["role"], m["role"])
		if not m["alive"]:
			line.modulate = Color(1, 1, 1, 0.45)
		_members_box.add_child(line)


func _render_journal() -> void:
	UI.clear(_journal_box)
	if _journal.is_empty():
		_journal_box.add_child(UI.label("Rien pour l'instant.", 22))
	for j: Dictionary in _journal:
		var l := UI.label("J%d · %s" % [j["day"], _journal_text(j)], 22)
		if j["kind"] in ["attaque", "mort", "fin"]:
			l.add_theme_color_override("font_color", UI.MESSAGE_COLOR)
		_journal_box.add_child(l)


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
			return "Attaque %d contre %d%s · † %d · %d survivants" % [
				d.get("attaque", 0), d.get("defense", 0),
				" (fureur +%d)" % fury if fury > 0 else "",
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
			return "+1 %s" % UI.nice(d["trouve"]) if d["trouve"] != null else "Rien trouvé."
		"action_recolter":
			return "+1 %s" % UI.nice(d["recolte"])
		"action_chantier":
			return "Terminé !" if d["termine"] else "%d/%d" % [d["progression"], d["requis"]]
		"action_fabriquer":
			return "Fabriqué !"
		"prevision_attaque":
			return "Attaque prévue : %d" % d
		"action_competence", "action_eclat":
			if d is Dictionary and d.has("trouve"):
				return "+1 %s" % UI.nice(d["trouve"]) if d["trouve"] != null else "Rien trouvé."
			return "✓"
		"action_retraite":
			return "Retraite %d/%d" % [d["pour"], d["vivants"]]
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

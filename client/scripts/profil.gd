extends Control
## Profil du joueur : niveau du compte, métiers, succès, titre, objets de départ, améliorations.
## Tout est calculé par le serveur (mon_profil) ; l'écran affiche et envoie les choix.

const ROLE_NAMES := {
	"eclaireur": "Éclaireur", "batisseur": "Bâtisseur", "artisan": "Artisan",
	"garde": "Garde", "intendant": "Intendant",
}
const START_ITEMS := ["eau", "ration", "planche"]
## Améliorations du compte : [niveau, texte].
const UPGRADES := [[5, "Choisir un titre"], [10, "+1 place dans le sac"], [15, "Un objet de départ"],
	[20, "1 action d'éclat par expédition"], [30, "Un second objet de départ"], [40, "2 actions d'éclat"],
	[50, "+1 place dans le sac"], [60, "+1 prise par jour dans la réserve"], [75, "3 actions d'éclat"],
	[100, "Légende"]]
## Paliers de métier : textes affichés.
const PERKS := {
	"eclaireur": ["3 déplacements gratuits", "+10 % de trouvaille", "Une fouille par jour sur une case épuisée",
		"+1 place dans le sac", "Retour au camp pour 1 PA, une fois par jour"],
	"batisseur": ["1 PA de chantier offert par jour", "+10 % de défense sur ses chantiers",
		"Un lancement par jour coûte un matériau de moins", "3 points d'avancement par PA", "Fortifier : +5 pour la nuit"],
	"artisan": ["+1 objet une fois par jour", "Fabrique sans l'atelier", "Une recette par jour coûte un matériau de moins",
		"Recettes avancées", "Fabrique de l'équipement"],
	"garde": ["12 de défense de garde", "Une garde par nuit sans PA", "15 de défense de garde",
		"Une victime de moins (+5 de défense)", "Dernier rempart : +30, une fois par expédition"],
	"intendant": ["+2 rations à la cuisine", "Nourriture hors limite de prises", "Le puits donne 2 eaux de plus",
		"Réserves : pas de faim une nuit", "Festin : +1 PA pour tous"],
}

var _data: Dictionary = {}
var _body: VBoxContainer
var _message: Label


func _ready() -> void:
	var col := UI.screen(self)
	col.add_child(UI.title("Mon profil"))
	_message = UI.label("")
	_message.add_theme_color_override("font_color", Color(1, 0.85, 0.6))
	col.add_child(_message)
	_body = VBoxContainer.new()
	_body.add_theme_constant_override("separation", 10)
	col.add_child(_body)
	col.add_child(UI.button("Retour", _back))
	await refresh()


func refresh() -> void:
	var r := await Supabase.call_rpc("mon_profil")
	if not r["ok"]:
		_message.text = r["error"]
		return
	_data = r["data"]
	UI.clear(_body)
	var level := int(_data["niveau"])
	var title: String = " · « %s »" % _data["titre"] if _data.get("titre") != null else ""
	_body.add_child(UI.section("%s%s" % [_data["pseudo"], title]))
	_body.add_child(UI.label("Niveau %d · %d renom · %d écus" % [level, _data["renom"], _data["ecus"]]))
	_body.add_child(_bar(int(_data["renom"]), int(_data["renom_niveau"]), _data.get("renom_suivant")))

	_render_upgrades(level)
	_render_roles()
	_render_achievements()


func _render_upgrades(level: int) -> void:
	# Seulement les paliers atteints et le prochain, pas toute la liste.
	_body.add_child(UI.section("Bonus du compte"))
	var shown_next := false
	for u: Array in UPGRADES:
		if level < int(u[0]):
			if shown_next:
				break
			shown_next = true
		var l := UI.label("%s Niv. %d · %s" % ["✓" if level >= int(u[0]) else "→", u[0], u[1]], 22)
		if level < int(u[0]):
			l.modulate = Color(1, 1, 1, 0.5)
		_body.add_child(l)
	var eclats := int(_data.get("eclats", 0)) + int(_data.get("bonus_eclat", 0))
	if eclats > 0:
		_body.add_child(UI.label("✦ %d action%s d'éclat" % [eclats, "s" if eclats > 1 else ""], 22))

	var titles: Array = _data.get("titres", [])
	if level >= 5 and not titles.is_empty():
		var opt := OptionButton.new()
		opt.custom_minimum_size = Vector2(0, UI.BUTTON_HEIGHT)
		opt.add_theme_font_size_override("font_size", UI.FONT_SIZE)
		opt.add_item("Sans titre")
		for t: String in titles:
			opt.add_item(t)
			if t == _data.get("titre"):
				opt.select(opt.item_count - 1)
		opt.item_selected.connect(func(i: int) -> void:
			_call("profil_choisir_titre", {"p_title": null if i == 0 else titles[i - 1]}))
		_body.add_child(opt)

	var slots := int(_data.get("depart_places", 0))
	if slots > 0:
		_body.add_child(UI.label("Objets de départ (%d) :" % slots, 22))
		var chosen: Array = _data.get("depart", [])
		var row := HBoxContainer.new()
		for item: String in START_ITEMS:
			var c := CheckBox.new()
			c.text = UI.nice(item)
			c.add_theme_font_size_override("font_size", UI.FONT_SIZE)
			c.button_pressed = item in chosen
			c.toggled.connect(func(on: bool) -> void:
				var next := chosen.duplicate()
				if on:
					next.append(item)
				else:
					next.erase(item)
				_call("profil_choisir_depart", {"p_items": next}))
			row.add_child(c)
		_body.add_child(row)
	var items: Array = _data.get("objets_depart", [])
	if not items.is_empty():
		_body.add_child(UI.label("Sac de départ : %s" % ", ".join(items.map(UI.nice)), 22))


func _render_roles() -> void:
	_body.add_child(UI.section("Métiers"))
	for m: Dictionary in _data.get("metiers", []):
		var role: String = m["role"]
		var lvl := int(m["niveau"])
		_body.add_child(UI.row("%s · niv. %d" % [ROLE_NAMES[role], lvl], "", Callable(), UI.asset("roles", role)))
		_body.add_child(_bar(int(m["xp"]), int(m["xp_niveau"]), m.get("xp_suivant")))
		var perks: Array = PERKS[role]
		var next := mini(lvl / 10, 4)
		if lvl < 50:
			var l := UI.label("→ niv. %d : %s" % [(next + 1) * 10, perks[next]], 20)
			l.modulate = Color(1, 1, 1, 0.7)
			_body.add_child(l)


func _render_achievements() -> void:
	_body.add_child(UI.section("Succès"))
	for a: Dictionary in _data.get("succes", []):
		var tier := int(a["palier"])
		var text := "%s · %d" % [a["nom"], a["valeur"]]
		if a.get("titre") != null:
			text += " · « %s »" % a["titre"]
		var next: Variant = a.get("prochain")
		if next is Dictionary:
			text += " → %d" % next["seuil"]
		var l := UI.label(text, 22)
		if tier == 0:
			l.modulate = Color(1, 1, 1, 0.55)
		else:
			l.add_theme_color_override("font_color", [Color(0.8, 0.6, 0.4), Color(0.85, 0.85, 0.9),
				Color(1, 0.84, 0.35), Color(0.6, 0.9, 1)][mini(tier, 4) - 1])
		_body.add_child(l)


func _bar(value: int, low: int, high: Variant) -> ProgressBar:
	var b := ProgressBar.new()
	b.custom_minimum_size = Vector2(0, 26)
	b.show_percentage = false
	if high == null:
		b.value = 100
		return b
	b.min_value = low
	b.max_value = int(high)
	b.value = value
	return b


func _call(function_name: String, params: Dictionary) -> void:
	var r := await Supabase.call_rpc(function_name, params)
	_message.text = "C'est fait." if r["ok"] else r["error"]
	await refresh()


func _back() -> void:
	get_tree().change_scene_to_file("res://scenes/expeditions.tscn")

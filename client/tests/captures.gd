extends Node
## Captures d'écran hors ligne : remplit les écrans avec des données fictives (sans serveur)
## et enregistre une image par écran. Sert aux captures avant/après des PR d'interface.
## Lancer (fenêtre requise, pas --headless) :
##   godot --path client res://tests/captures.tscn -- <dossier_sortie> [onglets]

const ME := "moi"


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var out: String = args[0] if args.size() > 0 else "user://captures"
	DirAccess.make_dir_recursive_absolute(out)
	Supabase.url = "http://127.0.0.1:9"
	Supabase.user_id = ME
	Supabase.expedition_id = "exp"
	for script: String in ["camp", "guilde", "expeditions", "profil", "coffre", "classement", "login", "ui"]:
		var loaded: GDScript = load("res://scripts/%s.gd" % script)
		if loaded == null or not loaded.can_instantiate():
			push_error("script invalide : " + script)
	await _capture_expeditions(out)
	await _capture_camp(out)
	await _capture_guild(out)
	get_tree().quit()


func _shot(path: String) -> void:
	for i in 4:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	print("capture : ", path)


## Montre chaque onglet de l'écran s'il en a, sinon fait défiler pour tout capturer.
func _shoot_all(screen: Control, out: String, prefix: String) -> void:
	if screen.has_method("show_tab"):
		for i: int in screen.call("tab_count"):
			screen.call("show_tab", i)
			await _shot("%s/%s-%d.png" % [out, prefix, i + 1])
		return
	var scroll: ScrollContainer = screen.find_children("*", "ScrollContainer", true, false)[0]
	var page := 0
	while true:
		await _shot("%s/%s-%d.png" % [out, prefix, page + 1])
		var before := scroll.scroll_vertical
		scroll.scroll_vertical += 1150
		await get_tree().process_frame
		if scroll.scroll_vertical == before or page > 6:
			break
		page += 1


func _capture_camp(out: String) -> void:
	var camp: Control = load("res://scenes/camp.tscn").instantiate()
	add_child(camp)
	await get_tree().create_timer(1.0).timeout
	camp.set("_exp", {"zone": "mine", "day": 4, "max_days": 15, "defense": 18, "gate_open": true,
		"status": "en_cours", "deposit_x": 2, "deposit_y": -2})
	var members := [
		{"player_id": ME, "role": "batisseur", "alive": true, "action_points": 4, "pos_x": 0, "pos_y": 0,
			"ate_today": false, "drank_today": true, "on_guard": false, "retreat_vote": false, "eclats_left": 1,
			"profiles": {"pseudo": "Rose"}},
		{"player_id": "a", "role": "garde", "alive": true, "on_guard": true, "pos_x": 0, "pos_y": 0,
			"retreat_vote": true, "profiles": {"pseudo": "Aldric"}},
		{"player_id": "b", "role": "eclaireur", "alive": true, "on_guard": false, "pos_x": 2, "pos_y": 1,
			"retreat_vote": false, "profiles": {"pseudo": "Brune"}},
		{"player_id": "c", "role": "intendant", "alive": false, "died_on_day": 3, "on_guard": false,
			"retreat_vote": false, "profiles": {"pseudo": "Gaspard"}},
	]
	camp.set("_members", members)
	camp.set("_me", members[0])
	camp.set("_pseudos", {ME: "Rose", "a": "Aldric", "b": "Brune", "c": "Gaspard"})
	camp.set("_levels", {ME: {"metiers": {"batisseur": 12}}, "a": {"metiers": {"garde": 50}}})
	camp.set("_bag", [{"resource": "lingot", "quantity": 1}, {"resource": "remede", "quantity": 1},
		{"resource": "torche", "quantity": 1}])
	camp.set("_usable", {"remede": "+3 PA, une fois par jour", "torche": "La prochaine fouille trouve à coup sûr"})
	camp.set("_stock", [{"resource": "argile", "quantity": 1}, {"resource": "bois", "quantity": 3},
		{"resource": "charbon", "quantity": 3}, {"resource": "eau", "quantity": 6}, {"resource": "fer", "quantity": 2},
		{"resource": "pierre", "quantity": 4}, {"resource": "ration", "quantity": 5}])
	camp.set("_types", [
		{"code": "palissade", "nom": "Palissade", "defense": 10, "ap_required": 4, "cost": {"bois": 4}, "requires": null},
		{"code": "fosse", "nom": "Fosse", "defense": 8, "ap_required": 6, "cost": {"pierre": 2}, "requires": null},
		{"code": "herse", "nom": "Herse", "defense": 15, "ap_required": 6, "cost": {"fer": 2, "planche": 2}, "requires": null},
		{"code": "mur_de_pierre", "nom": "Mur de pierre", "defense": 25, "ap_required": 10, "cost": {"fer": 1, "pierre": 6}, "requires": "palissade"},
		{"code": "mur_de_briques", "nom": "Mur de briques", "defense": 30, "ap_required": 8, "cost": {"brique": 6, "lingot": 1}, "requires": "mur_de_pierre"},
		{"code": "puits", "nom": "Puits", "defense": 0, "ap_required": 6, "cost": {"pierre": 4}, "requires": null},
		{"code": "forge", "nom": "Forge", "defense": 0, "ap_required": 5, "cost": {"pierre": 3, "fer": 1}, "requires": null},
		{"code": "etabli", "nom": "Établi", "defense": 0, "ap_required": 3, "cost": {"bois": 3}, "requires": null},
	])
	camp.set("_buildings", {"palissade": {"code": "palissade", "built": true, "progress": 4},
		"fosse": {"code": "fosse", "built": false, "progress": 2}, "forge": {"code": "forge", "built": true, "progress": 5}})
	camp.set("_recipes", [
		{"code": "lingot", "nom": "Lingot", "workshop": "forge", "output": "lingot", "quantity": 1,
			"inputs": {"fer": 2, "charbon": 1}, "artisan_level": 0},
		{"code": "chausse", "nom": "Chausse-trapes", "workshop": "forge", "output": "defense", "quantity": 5,
			"inputs": {"bois": 1, "lingot": 1}, "artisan_level": 0},
		{"code": "lames", "nom": "Lames de rempart", "workshop": "forge", "output": "defense", "quantity": 12,
			"inputs": {"lingot": 2, "planche": 1}, "artisan_level": 20},
		{"code": "planche", "nom": "Planche", "workshop": "etabli", "output": "planche", "quantity": 2,
			"inputs": {"bois": 1}, "artisan_level": 0},
	])
	camp.set("_tiles", {Vector2i(1, 0): 0})
	camp.set("_journal", [
		{"day": 4, "player_id": "a", "kind": "garde", "details": {}},
		{"day": 4, "player_id": ME, "kind": "depot", "details": {"quantite": 2, "ressource": "pierre"}},
		{"day": 3, "player_id": null, "kind": "attaque", "details": {"attaque": 22, "defense": 18,
			"morts_attaque": 1, "survivants": 3}},
		{"day": 3, "player_id": "c", "kind": "mort", "details": {"cause": "attaque"}},
		{"day": 2, "player_id": ME, "kind": "construction", "details": {"chantier": "palissade"}},
	])
	camp.get("_message").text = ""
	camp.call("_render")
	await _shoot_all(camp, out, "camp")
	camp.queue_free()
	await get_tree().process_frame


func _capture_guild(out: String) -> void:
	var guild: Control = load("res://scenes/guilde.tscn").instantiate()
	add_child(guild)
	await get_tree().create_timer(1.0).timeout
	guild.set("_info", {
		"guilde": {"id": "g", "nom": "Les Veilleurs du Gouffre", "tag": "VGF", "taille_max": 30, "reputation": 42,
			"motd": "Départ à minuit, prenez de l'eau.", "niveau_qg": 1},
		"mon_rang": "chef",
		"membres": [{"id": ME, "pseudo": "Rose", "rang": "chef"}, {"id": "a", "pseudo": "Aldric", "rang": "officier"},
			{"id": "b", "pseudo": "Brune", "rang": "membre"}, {"id": "c", "pseudo": "Corentin", "rang": "membre"}],
		"demandes": [{"id": "d", "pseudo": "Ysolde", "type": "demande"}],
		"banque": {"minerai_rare": 11, "bois": 6},
		"qg": {"actuel": "15 joueurs par expédition", "max_joueurs": 15,
			"suivant": {"niveau": 2, "description": "Atelier de guilde : équipement", "cout": 20}, "rare_en_banque": 11},
		"journal": [{"type": "arrivee", "joueur": "Brune", "details": {}},
			{"type": "expedition_lancee", "joueur": "Rose", "details": {"zone": "mine", "jours": 15}}],
	})
	guild.set("_suivi", [{"zone": "mine", "statut": "en_cours", "jour": 4, "jours_max": 15, "vivants": 3, "morts": 1,
		"ressource_rare": "minerai_rare", "rare_au_camp": 11, "prochaine_nuit": "2026-12-08T23:00:00",
		"votes_retraite": 1, "membres": [
			{"pseudo": "Aldric", "renfort": false, "role": "garde", "vivant": true, "a_agi": false, "au_camp": true},
			{"pseudo": "Brune", "renfort": false, "role": "eclaireur", "vivant": true, "a_agi": true, "au_camp": false},
			{"pseudo": "Gaspard", "renfort": false, "role": "intendant", "vivant": false, "a_agi": false, "au_camp": false}]}])
	guild.set("_atelier", [{"code": "g_bottes_de_marche", "nom": "Bottes de marche", "type": "objet", "construite": false,
		"debloquee": false, "possible": false, "niveau_qg": 2, "effet": "+1 déplacement gratuit",
		"ingredients": {"minerai_rare": 5}}])
	guild.get("_message").text = ""
	guild.call("_render_guild")
	await _shoot_all(guild, out, "guilde")
	guild.queue_free()
	await get_tree().process_frame


func _capture_expeditions(out: String) -> void:
	var screen: Control = load("res://scenes/expeditions.tscn").instantiate()
	add_child(screen)
	await get_tree().create_timer(1.0).timeout
	var list: VBoxContainer = screen.get("_list")
	UI.clear(list)
	screen.get("_status").text = ""
	screen.call("_add_expedition", {"id": "exp", "zone": "mine", "status": "en_cours", "day": 4, "max_days": 15,
		"guilds": {"tag": "VGF"}}, {"role": "batisseur", "alive": true})
	screen.call("_add_expedition", {"id": "e2", "zone": "foret", "status": "inscription", "day": 0, "max_days": 7,
		"guilds": {"tag": "VGF"}}, {})
	await _shot("%s/expeditions-1.png" % out)
	screen.queue_free()
	await get_tree().process_frame

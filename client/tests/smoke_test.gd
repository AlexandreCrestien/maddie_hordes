extends Node
## Test de bout en bout contre une base Supabase locale (voir README).
## Phase « join » : crée un compte, un profil, rejoint la mine.
## Phase « play » : se reconnecte, ouvre l'écran du camp et joue quelques actions.
## Phase « guilde » : crée un compte, fonde une guilde, lance une expédition, s'y inscrit, ouvre l'écran de guilde.
## Lancer : godot --headless --path client res://tests/smoke_test.tscn -- join|play|guilde <email> [pseudo]

const MINE := "11111111-1111-1111-1111-111111111111"

var _failures := 0


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var phase: String = args[0] if args.size() > 0 else "join"
	var email: String = args[1] if args.size() > 1 else "test@maddie.local"
	if phase == "join":
		await _join(email)
	elif phase == "guilde":
		await _guild(email, args[2] if args.size() > 2 else "Chef")
	else:
		await _play(email)
	print("RESULTAT: ", "ECHEC (%d)" % _failures if _failures > 0 else "OK")
	get_tree().quit(1 if _failures > 0 else 0)


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_failures += 1


func _join(email: String) -> void:
	var r := await Supabase.sign_up(email, "motdepasse123")
	_check(r["ok"], "création du compte " + str(r["error"]))
	r = await Supabase.insert_row("profiles", {"id": Supabase.user_id, "pseudo": "Testeur"})
	_check(r["ok"], "création du profil " + str(r["error"]))
	r = await Supabase.call_rpc("action_rejoindre", {"p_expedition_id": MINE, "p_role": "batisseur"})
	_check(r["ok"], "inscription à la mine " + str(r["error"]))
	r = await Supabase.call_rpc("action_rejoindre", {"p_expedition_id": MINE, "p_role": "garde"})
	_check(not r["ok"] and r["error"] == "Vous êtes déjà inscrit", "message d'erreur du serveur lisible : " + str(r["error"]))
	r = await Supabase.call_rpc("resolve_due_nights")
	_check(not r["ok"], "un joueur ne peut pas déclencher la nuit")


func _play(email: String) -> void:
	var r := await Supabase.sign_in(email, "motdepasse123")
	_check(r["ok"], "connexion " + str(r["error"]))
	Supabase.expedition_id = MINE
	var camp: Control = load("res://scenes/camp.tscn").instantiate()
	add_child(camp)
	await camp.refresh()
	_check(camp._header.text.contains("Jour 1/30"), "en-tête du camp : " + camp._header.text.split("\n")[0])
	_check(camp._map.get_child_count() == 81, "carte de 81 cases")

	await camp._act("action_chantier", {"p_code": "palissade", "p_pa": 1})
	_check(camp._message.text == "Chantier : 2/4.", "chantier palissade (bâtisseur) : " + camp._message.text)
	_check(camp._map.get_child(40).icon != null, "la case du camp a sa tuile")
	await camp._act("action_deplacer", {"p_dx": 1, "p_dy": 0})
	_check(camp._header.text.contains("en (1, 0)"), "déplacement affiché")
	await camp._act("action_fouiller", {})
	_check(camp._message.text.begins_with("Tu "), "fouille : " + camp._message.text)
	await camp._act("action_deposer", {"p_resource": "eau", "p_qty": 1})
	_check(camp._message.text == "Il faut être au camp", "erreur serveur affichée : " + camp._message.text)
	await camp._act("action_deplacer", {"p_dx": -1, "p_dy": 0})
	await camp._act("action_prendre", {"p_resource": "eau", "p_qty": 1})
	await camp._act("action_boire", {})
	_check(camp._header.text.contains("A bu : oui"), "boire affiché")
	_check(camp._journal_box.get_child_count() >= 3, "journal affiché (%d lignes)" % camp._journal_box.get_child_count())
	var tabs: HFlowContainer = camp._craft_box.get_child(0)
	_check(tabs.get_child_count() >= 5, "menu des ateliers : %d onglets" % tabs.get_child_count())
	_check(camp.find_children("*", "Button", true, false).any(func(b: Node) -> bool: return (b as Button).text == "Fabriquer"),
		"recettes avec bouton Fabriquer")
	for line in camp._journal_box.get_children():
		print("     journal : ", (line as Label).text)


func _guild(email: String, pseudo: String) -> void:
	var r := await Supabase.sign_up(email, "motdepasse123")
	_check(r["ok"], "création du compte " + str(r["error"]))
	r = await Supabase.insert_row("profiles", {"id": Supabase.user_id, "pseudo": pseudo})
	_check(r["ok"], "création du profil " + str(r["error"]))
	r = await Supabase.call_rpc("guilde_creer", {"p_name": "Les Veilleurs du Gouffre", "p_tag": "vgf"})
	_check(r["ok"], "création de la guilde " + str(r["error"]))
	r = await Supabase.call_rpc("guilde_message_du_jour", {"p_text": "Départ à minuit, prenez de l'eau."})
	_check(r["ok"], "message du jour " + str(r["error"]))
	r = await Supabase.call_rpc("guilde_lancer_expedition", {"p_zone": "mine", "p_max_days": 15, "p_max_players": 12})
	_check(r["ok"], "lancement d'une expédition de guilde " + str(r["error"]))
	var exp_id: String = str(r["data"])
	r = await Supabase.call_rpc("action_rejoindre", {"p_expedition_id": exp_id, "p_role": "garde"})
	_check(r["ok"], "inscription à l'expédition de guilde " + str(r["error"]))
	r = await Supabase.call_rpc("guilde_suivi")
	_check(r["ok"] and (r["data"] as Array).size() == 1, "suivi des expéditions")

	var screen: Control = load("res://scenes/guilde.tscn").instantiate()
	add_child(screen)
	await screen.refresh()
	var texts: PackedStringArray = []
	for n in screen.find_children("*", "Label", true, false):
		texts.append((n as Label).text)
	var all := "\n".join(texts)
	_check(all.contains("Les Veilleurs du Gouffre [VGF]"), "écran de guilde : nom et tag")
	_check(all.contains("Ton rang : Chef"), "écran de guilde : rang")
	_check(all.contains("1/12 inscrits"), "écran de guilde : suivi de l'expédition")
	r = await Supabase.call_rpc("guilde_ecrire", {"p_text": "On part à minuit !"})
	_check(r["ok"], "message dans le chat de guilde " + str(r["error"]))
	await screen.refresh()
	texts.clear()
	for n in screen.find_children("*", "Label", true, false):
		texts.append((n as Label).text)
	all = "\n".join(texts)
	_check(all.contains("On part à minuit !"), "chat affiché")
	_check(all.contains("Quartier général · niveau 1/5"), "quartier général affiché")
	screen.queue_free()

	var ranking: Control = load("res://scenes/classement.tscn").instantiate()
	add_child(ranking)
	await ranking.refresh()
	_check(ranking._list.get_child_count() >= 1 and (ranking._list.get_child(0) as Label).text.contains("[VGF]"),
		"classement des guildes")
	var chest: Control = load("res://scenes/coffre.tscn").instantiate()
	add_child(chest)
	await chest.refresh()
	_check((chest._body.get_child(0) as Label).text == "0 écus", "coffre affiché")
	var profile: Control = load("res://scenes/profil.tscn").instantiate()
	add_child(profile)
	await profile.refresh()
	_check((profile._body.get_child(1) as Label).text.begins_with("Niveau 1"), "profil : niveau du compte")
	_check(profile._message.text == "", "profil sans erreur " + profile._message.text)

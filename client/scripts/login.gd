extends Control
## Écran de connexion et de création de compte.

var _email: LineEdit
var _password: LineEdit
var _pseudo: LineEdit
var _status: Label


func _ready() -> void:
	var col := UI.screen(self)
	col.add_child(UI.title("Maddie"))
	col.add_child(UI.label("Tenez le camp. Survivez à la nuit."))
	_email = UI.input("Adresse e-mail")
	_password = UI.input("Mot de passe (6 caractères minimum)", true)
	_pseudo = UI.input("Pseudo (pour créer un compte)")
	col.add_child(_email)
	col.add_child(_password)
	col.add_child(_pseudo)
	col.add_child(UI.button("Se connecter", _on_sign_in))
	col.add_child(UI.button("Créer un compte", _on_sign_up))
	_status = UI.label("")
	col.add_child(_status)

	if Supabase.is_logged_in():
		_status.text = "Reconnexion…"
		await _after_login()


func _on_sign_in() -> void:
	_status.text = "Connexion…"
	var r := await Supabase.sign_in(_email.text.strip_edges(), _password.text)
	if not r["ok"]:
		_status.text = r["error"]
		return
	await _after_login()


func _on_sign_up() -> void:
	var pseudo := _pseudo.text.strip_edges()
	if pseudo.length() < 3 or pseudo.length() > 20:
		_status.text = "Choisis un pseudo de 3 à 20 caractères"
		return
	_status.text = "Création du compte…"
	var r := await Supabase.sign_up(_email.text.strip_edges(), _password.text)
	if not r["ok"]:
		_status.text = r["error"]
		return
	await _after_login()


## Vérifie que le joueur a un profil (le crée avec le pseudo si besoin), puis ouvre les expéditions.
func _after_login() -> void:
	var r := await Supabase.select_rows("profiles", "select=pseudo&id=eq." + Supabase.user_id)
	if not r["ok"]:
		_status.text = r["error"]
		if r["status"] == 401:
			Supabase.sign_out()
		return
	if (r["data"] as Array).is_empty():
		var pseudo := _pseudo.text.strip_edges()
		if pseudo == "":
			_status.text = "Première connexion : indique un pseudo puis reconnecte-toi"
			return
		var created := await Supabase.insert_row("profiles", {"id": Supabase.user_id, "pseudo": pseudo})
		if not created["ok"]:
			_status.text = created["error"]
			return
	get_tree().change_scene_to_file("res://scenes/expeditions.tscn")

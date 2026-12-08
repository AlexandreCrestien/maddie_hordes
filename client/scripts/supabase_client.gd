extends Node
## Accès à Supabase par HTTP (Auth et REST), sans addon. Chargé en autoload sous le nom « Supabase ».
## Chaque appel renvoie un dictionnaire : { ok: bool, status: int, data: Variant, error: String }.

const CONFIG_PATH := "res://config.cfg"
const SESSION_PATH := "user://session.cfg"
## Serveur choisi dans le jeu (écran de connexion) : prioritaire sur config.cfg.
const SERVER_PATH := "user://server.cfg"

var url: String = ""
var anon_key: String = ""
var access_token: String = ""
var refresh_token: String = ""
var user_id: String = ""
## Expédition ouverte dans l'écran du camp.
var expedition_id: String = ""


func _ready() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) == OK:
		url = cfg.get_value("supabase", "url", url)
		anon_key = cfg.get_value("supabase", "anon_key", "")
	else:
		push_warning("client/config.cfg manquant : copier config.example.cfg et le remplir")
	var saved := ConfigFile.new()
	if saved.load(SERVER_PATH) == OK:
		url = saved.get_value("supabase", "url", url)
		anon_key = saved.get_value("supabase", "anon_key", anon_key)
	_apply_web_overrides()
	_load_session()


## Version web : l'adresse de la page peut imposer un serveur, sans rien enregistrer,
## par exemple `index.html?supabase_url=http://127.0.0.1:54321&supabase_key=...`
## (utile pour les scripts de test qui visent une base locale).
func _apply_web_overrides() -> void:
	if not OS.has_feature("web"):
		return
	var params: Variant = JavaScriptBridge.eval(
		"(() => { const p = new URLSearchParams(window.location.search);"
		+ " return JSON.stringify({url: p.get('supabase_url') || '', key: p.get('supabase_key') || ''}); })()")
	var parsed: Variant = JSON.parse_string(params) if params is String else null
	if not parsed is Dictionary:
		return
	var page_url: String = parsed.get("url", "")
	var page_key: String = parsed.get("key", "")
	if page_url != "":
		url = page_url.strip_edges().trim_suffix("/")
	if page_key != "":
		anon_key = page_key.strip_edges()


func has_server() -> bool:
	return url != "" and anon_key != ""


## Enregistre l'adresse du serveur et sa clé publique (anon) sur l'appareil.
func set_server(new_url: String, new_key: String) -> void:
	url = new_url.strip_edges().trim_suffix("/")
	anon_key = new_key.strip_edges()
	var saved := ConfigFile.new()
	saved.set_value("supabase", "url", url)
	saved.set_value("supabase", "anon_key", anon_key)
	saved.save(SERVER_PATH)
	sign_out()


func is_logged_in() -> bool:
	return access_token != ""


# --- Authentification -------------------------------------------------------

func sign_up(email: String, password: String) -> Dictionary:
	var r := await _request(HTTPClient.METHOD_POST, "/auth/v1/signup", {"email": email, "password": password})
	if r["ok"] and r["data"] is Dictionary and r["data"].has("access_token"):
		_set_session(r["data"])
	elif r["ok"]:
		r["ok"] = false
		r["error"] = "Compte créé : confirme ton adresse e-mail puis connecte-toi"
	return r


func sign_in(email: String, password: String) -> Dictionary:
	var r := await _request(HTTPClient.METHOD_POST, "/auth/v1/token?grant_type=password",
		{"email": email, "password": password})
	if r["ok"]:
		_set_session(r["data"])
	return r


func refresh_session() -> bool:
	if refresh_token == "":
		return false
	var saved := access_token
	access_token = ""
	var r := await _request(HTTPClient.METHOD_POST, "/auth/v1/token?grant_type=refresh_token",
		{"refresh_token": refresh_token})
	if r["ok"]:
		_set_session(r["data"])
		return true
	access_token = saved
	return false


func sign_out() -> void:
	access_token = ""
	refresh_token = ""
	user_id = ""
	expedition_id = ""
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SESSION_PATH))


# --- Base de données --------------------------------------------------------

## Appelle une fonction SQL (action du jeu). Les erreurs du serveur arrivent dans `error`.
func call_rpc(function_name: String, params: Dictionary = {}) -> Dictionary:
	return await _authed(HTTPClient.METHOD_POST, "/rest/v1/rpc/" + function_name, params)


## Lit une table. `query` suit la syntaxe PostgREST, par exemple "select=*&id=eq.42".
func select_rows(table: String, query: String = "select=*") -> Dictionary:
	return await _authed(HTTPClient.METHOD_GET, "/rest/v1/%s?%s" % [table, query])


func insert_row(table: String, row: Dictionary) -> Dictionary:
	return await _authed(HTTPClient.METHOD_POST, "/rest/v1/" + table, row,
		PackedStringArray(["Prefer: return=representation"]))


# --- Interne ----------------------------------------------------------------

## Requête authentifiée : si le jeton a expiré, on le renouvelle et on réessaie une fois.
func _authed(method: HTTPClient.Method, path: String, body: Variant = null,
		extra_headers: PackedStringArray = PackedStringArray()) -> Dictionary:
	var r := await _request(method, path, body, extra_headers)
	if r["status"] == 401 and await refresh_session():
		r = await _request(method, path, body, extra_headers)
	return r


func _request(method: HTTPClient.Method, path: String, body: Variant = null,
		extra_headers: PackedStringArray = PackedStringArray()) -> Dictionary:
	var http := HTTPRequest.new()
	add_child(http)
	var headers := PackedStringArray(["apikey: " + anon_key, "Content-Type: application/json"])
	if access_token != "":
		headers.append("Authorization: Bearer " + access_token)
	headers.append_array(extra_headers)
	var payload := "" if body == null else JSON.stringify(body)

	var err := http.request(url + path, headers, method, payload)
	if err != OK:
		http.queue_free()
		return {"ok": false, "status": 0, "data": null, "error": "Impossible de joindre le serveur"}

	var result: Array = await http.request_completed
	http.queue_free()
	if result[0] != HTTPRequest.RESULT_SUCCESS:
		return {"ok": false, "status": 0, "data": null, "error": "Impossible de joindre le serveur"}

	var status: int = result[1]
	var text: String = (result[3] as PackedByteArray).get_string_from_utf8()
	var data: Variant = JSON.parse_string(text) if text != "" else null
	var ok := status >= 200 and status < 300
	return {"ok": ok, "status": status, "data": data, "error": "" if ok else _error_message(data, status)}


func _error_message(data: Variant, status: int) -> String:
	if data is Dictionary:
		for key: String in ["message", "msg", "error_description", "error"]:
			if data.has(key) and data[key] is String and data[key] != "":
				return data[key]
	return "Erreur du serveur (%d)" % status


func _set_session(data: Dictionary) -> void:
	access_token = data.get("access_token", "")
	refresh_token = data.get("refresh_token", "")
	var user: Dictionary = data.get("user", {})
	user_id = user.get("id", "")
	var cfg := ConfigFile.new()
	cfg.set_value("session", "access_token", access_token)
	cfg.set_value("session", "refresh_token", refresh_token)
	cfg.set_value("session", "user_id", user_id)
	cfg.save(SESSION_PATH)


func _load_session() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SESSION_PATH) == OK:
		access_token = cfg.get_value("session", "access_token", "")
		refresh_token = cfg.get_value("session", "refresh_token", "")
		user_id = cfg.get_value("session", "user_id", "")

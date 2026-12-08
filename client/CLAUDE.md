# Client Godot

- Godot 4.6, GDScript avec types statiques (`var pa: int`, `func f() -> void`), indentation par tabulations.
- Orientation portrait 720 × 1280, interface pensée pour une main ; rendu `mobile`.
- `scenes/` : un fichier .tscn par écran ou composant ; `scripts/` : scripts associés, même nom en snake_case.
- Le client ne calcule aucune règle de jeu : il appelle les fonctions Supabase (RPC) et affiche le résultat.
- Ne jamais committer de clé de service Supabase : seule la clé publique (anon) peut aller dans le client.
- Pour tester : lancer le projet via le MCP godot et lire les erreurs de la console.

## Export Android
Voir `docs/android.md`. Export : `$GODOT_PATH --headless --path client --export-debug Android ../build/maddie.apk`.

## Export Web
Voir `docs/web.md`. Export : `$GODOT_PATH --headless --path client --export-release Web ../build/web/index.html`.

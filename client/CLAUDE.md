# Client Godot

- Godot 4.6, GDScript avec types statiques (`var pa: int`, `func f() -> void`), indentation par tabulations.
- Orientation portrait 720 × 1280, interface pensée pour une main ; rendu `mobile`.
- `scenes/` : un fichier .tscn par écran ou composant ; `scripts/` : scripts associés, même nom en snake_case.
- Le client ne calcule aucune règle de jeu : il appelle les fonctions Supabase (RPC) et affiche le résultat.
- Ne jamais committer de clé de service Supabase : seule la clé publique (anon) peut aller dans le client.
- Pour tester : lancer le projet via le MCP godot et lire les erreurs de la console.

## Export Android
Voir `docs/android.md`. Export : `$GODOT_PATH --headless --path client --export-debug Android ../build/maddie.apk`.

## Interface
- Peu de texte : icônes, chiffres et libellés de 1 ou 2 mots. Un bouton désactivé dit ce qui bloque
  (« Au camp », « Artisan 20 ») au lieu d'une ligne d'explication.
- Écrans chargés en onglets avec `UI.tabbed_screen` (barre du bas), pas une longue page à défiler.
- Captures hors ligne avec données fictives (sans serveur, fenêtre requise) :
  `xvfb-run $GODOT_PATH --rendering-driver opengl3 --path client res://tests/captures.tscn -- /tmp/captures`

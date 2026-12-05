# Maddie

Jeu mobile de survie multijoueur, médiéval fantastique : une expédition de guilde doit tenir son camp
jusqu'à 30 jours contre des attaques nocturnes.

## Structure
- `client/` : application Godot 4.6 (Android, 2D)
- `server/` : projet Supabase (migrations SQL, fonctions, tâche de minuit)
- `docs/` : règles du jeu et décisions
- `assets-src/` : fichiers Blender sources (Git LFS)

## Installation
1. Installer [Godot 4.6](https://godotengine.org/download) et définir la variable d'environnement
   `GODOT_PATH` vers son exécutable (utilisée par le MCP godot de `.mcp.json`).
2. Installer Node.js (pour `npx supabase` et le MCP godot) et Docker (pour la base locale).
3. Installer Git LFS : `git lfs install`.
4. Base locale : `cd server && npx supabase start`, puis `npx supabase db reset` pour appliquer les migrations.
5. Copier `client/config.example.cfg` en `client/config.cfg` (déjà rempli pour la base locale ;
   sur l'émulateur Android remplacer 127.0.0.1 par 10.0.2.2, sur un téléphone par l'IP du PC).
6. Ouvrir `client/project.godot` dans Godot et lancer : connexion, liste des expéditions, camp.

La base locale contient deux expéditions de test (mine en journées de 2 h, forêt en 24 h).
Pour en lancer une après inscription des joueurs, dans le SQL editor ou psql :
`select public.start_expedition('11111111-1111-1111-1111-111111111111');`

## Tests
- Serveur : `cd server && npx supabase test db` (pgTAP).
- Bout en bout (base locale réinitialisée) :
  `godot --headless --path client res://tests/smoke_test.tscn -- join test@maddie.local`,
  puis `start_expedition` sur la mine, puis la même commande avec `play` au lieu de `join`.
  Guildes : `... smoke_test.tscn -- guilde chef@maddie.local Aldric` (fonde une guilde, lance et suit une expédition).

## Claude Code
- `CLAUDE.md` à la racine, plus un dans `client/` et `server/`.
- MCP Godot déclaré dans `.mcp.json` (Claude Code demande de l'approuver au premier lancement).
- MCP Blender, à ajouter seulement pour les sessions d'assets :
  `claude mcp add blender uvx mcp-for-blender` (il exécute du Python dans Blender : sauvegarder avant,
  garder sur la machine locale, `BLENDER_MCP_SAFE_MODE=1`).

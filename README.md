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
5. Ouvrir `client/project.godot` dans Godot.

## Claude Code
- `CLAUDE.md` à la racine, plus un dans `client/` et `server/`.
- MCP Godot déclaré dans `.mcp.json` (Claude Code demande de l'approuver au premier lancement).
- MCP Blender, à ajouter seulement pour les sessions d'assets :
  `claude mcp add blender uvx mcp-for-blender` (il exécute du Python dans Blender : sauvegarder avant,
  garder sur la machine locale, `BLENDER_MCP_SAFE_MODE=1`).

# Maddie

Jeu mobile de survie multijoueur asynchrone, médiéval fantastique. Une guilde envoie une expédition
de 10 à 15 joueurs monter un camp près d'un gisement rare et le tenir jusqu'à 30 jours contre des
attaques nocturnes résolues à minuit par le serveur. Jeu original : ne rien reprendre (nom, textes,
visuels) d'un jeu existant, ni de monstres propres à D&D.

## Stack
- `client/` : Godot 4.6, GDScript typé, 2D, Android uniquement pour l'instant. Voir `client/CLAUDE.md`.
- `server/` : Supabase (Postgres, Auth, Realtime, Cron). Voir `server/CLAUDE.md`.
- `docs/` : règles du jeu et décisions. Source de vérité : lire `docs/game-design.md` avant de coder une mécanique.
- `assets-src/` : fichiers Blender sources (Git LFS). Les rendus 2D exportés vont dans `client/assets/`.

## Règles d'or
- Le serveur fait foi. Le client affiche l'état et envoie des intentions ; toute règle de jeu
  (coûts en PA, fouille, craft, attaque de minuit) est appliquée côté serveur.
- Godot 4.6 uniquement : jamais de syntaxe Godot 3 (`yield`, `onready var` sans `@`, `export var`, `KinematicBody2D`...).
- Les valeurs d'équilibrage (PA, coûts, force des vagues) vivent dans des tables ou constantes nommées, jamais en dur dispersées.
- Une tâche = une branche = une session courte. Mettre à jour `docs/` quand une règle change.

## Commandes
- Lancer la base locale : `cd server && npx supabase start` (Docker requis)
- Appliquer les migrations en local : `cd server && npx supabase db reset`
- Lancer le jeu : `$GODOT_PATH --path client` (ou via le MCP godot)

## Compact instructions
Quand la conversation est résumée, garder : la tâche en cours, les fichiers modifiés, les décisions
prises et les erreurs non résolues. Oublier les sorties de commandes.

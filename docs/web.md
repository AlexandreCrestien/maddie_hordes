# Version web

Le même projet Godot s'exporte pour navigateur (PC ou téléphone). Elle sert à tester sur PC et,
à terme, à piloter le jeu par des scripts de test (Playwright).

## Où la trouver
- Publiée automatiquement sur GitHub Pages par le workflow « Version web »
  (`.github/workflows/version-web.yml`) à chaque modification de `client/` fusionnée dans main :
  https://alexandrecrestien.github.io/maddie_hordes/
- Une seule fois : Settings > Pages > Build and deployment > Source = « GitHub Actions ».
- Le serveur visé est le Supabase en ligne (valeurs par défaut du workflow, ou variables de dépôt
  `SUPABASE_URL` et `SUPABASE_PUBLISHABLE_KEY`).

## Construire en local
- Préréglage `Web` dans `client/export_presets.cfg` : sans threads (aucun en-tête COOP/COEP requis,
  hébergeable partout), rendu Compatibility (WebGL 2), textures pour ordinateur.
- Il faut les modèles d'export Godot 4.6 (`web_nothreads_release.zip`).
- Commande : `$GODOT_PATH --headless --path client --export-release Web ../build/web/index.html`.
- `client/config.cfg` est inclus dans la version web : il fixe le serveur par défaut.
- Servir le dossier en HTTP (un fichier ouvert directement ne marche pas) :
  `python3 -m http.server 8000 --directory build/web`, puis http://localhost:8000.

## Choisir le serveur depuis l'adresse
Paramètres d'URL prioritaires sur tout le reste, non enregistrés :
`index.html?supabase_url=http://127.0.0.1:54321&supabase_key=<clé anon>`.
Pratique pour qu'un script de test vise une base locale sans reconstruire.

## Affichage et entrées
- Sur le web, l'écran garde le format portrait 720 × 1280 (`window/stretch/aspect.web="keep"`),
  avec des bandes sur les côtés en paysage. Le mobile natif reste en `expand`.
- La souris remplace le doigt ; le clavier fonctionne dans les champs.
- Les données de session (`user://`) sont gardées dans le navigateur (IndexedDB).
- Supabase accepte les appels depuis n'importe quelle origine (CORS) : rien à régler côté serveur.

## Notes pour les scripts de test
- Le jeu dessine tout dans un `<canvas id="canvas">` : un script clique à des coordonnées et lit
  la console (les `print` Godot y apparaissent). Attendre la fin du chargement (quelques secondes).
- Coordonnées : en paysage, la zone de jeu est centrée et mise à l'échelle par
  `min(largeur / 720, hauteur / 1280)` ; une fenêtre de 720 × 1280 évite tout calcul.

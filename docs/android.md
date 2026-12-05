# Version Android

## Construire l'APK
- Préréglage `Android` dans `client/export_presets.cfg` (arm64, sans Gradle, permission Internet).
- Il faut les modèles d'export Godot 4.6 et, dans les réglages de l'éditeur, le chemin du SDK Android
  (`platform-tools/adb` et `build-tools/<version>/apksigner`), du JDK et d'un keystore de débogage.
- Commande : `$GODOT_PATH --headless --path client --export-debug Android ../build/maddie.apk`.
- `config.cfg` n'est pas inclus dans l'APK : l'adresse du serveur se règle dans le jeu
  (écran de connexion, « Réglages du serveur »), enregistrée dans `user://server.cfg`.
- Garder le même keystore entre deux versions, sinon Android refuse la mise à jour (désinstaller d'abord).

## Serveur en ligne (Supabase hébergé)
1. Créer un projet gratuit sur supabase.com (noter le mot de passe de la base).
2. Dans GitHub, Settings > Secrets and variables > Actions, créer `SUPABASE_ACCESS_TOKEN`,
   `SUPABASE_PROJECT_ID` et `SUPABASE_DB_PASSWORD`.
3. Lancer le workflow « Serveur en ligne » (onglet Actions) : il applique toutes les migrations.
   Il se relance tout seul à chaque nouvelle migration fusionnée dans main.
4. La résolution de minuit tourne avec pg_cron (activé par la migration, disponible sur Supabase).
5. Pour tester sans e-mail, désactiver « Confirm email » (Authentication > Providers > Email).
6. Dans le jeu : Réglages du serveur → l'URL du projet et la clé publique `anon`
   (Project Settings > API). Jamais la clé `service_role`.

## Installer sur le téléphone
Copier l'APK sur le téléphone, l'ouvrir, autoriser l'installation d'applications inconnues.

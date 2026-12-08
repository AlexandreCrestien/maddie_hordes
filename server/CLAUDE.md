# Serveur Supabase

- Schéma dans `supabase/migrations/` : une nouvelle migration par changement, jamais modifier une migration déjà appliquée.
  Créer : `npx supabase migration new <nom>`.
- RLS activé sur toutes les tables. Les joueurs lisent ; ils n'écrivent que via des fonctions
  `security definer` qui vérifient les règles (PA restants, position, vivant...).
- La résolution de minuit est une fonction SQL appelée par Supabase Cron ; elle doit être idempotente
  (rejouée deux fois pour le même jour, elle ne fait rien de plus) et couverte par des tests.
- Noms en snake_case, en français pour le domaine du jeu (expedition, camp_stock, journal...).
- Simulation de parties par des bots, temps accéléré, base locale uniquement : `sim/README.md`.
  Après un changement d'équilibrage, la lancer pour vérifier qu'une expédition reste jouable.

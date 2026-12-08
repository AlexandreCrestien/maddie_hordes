# Simulation : une partie accélérée jouée par des bots

Des bots jouent une expédition complète en quelques secondes ou minutes, contre une base **locale**,
pour voir comment une partie se déroule et repérer les problèmes d'équilibrage.

- Chaque bot est un vrai joueur pour le serveur : il appelle les mêmes fonctions que le client
  (`action_deplacer`, `action_fouiller`, `action_chantier`...), connecté comme le ferait PostgREST
  (rôle `authenticated`, `auth.uid()`), donc avec la RLS et toutes les règles du serveur.
- Le temps est accéléré avec `expeditions.day_length` (déjà prévu pour le mode test) : une journée dure
  `--jour-ms` millisecondes, et une boucle joue le rôle de Supabase Cron en appelant `resolve_due_nights()`.
- Plusieurs parties peuvent tourner en même temps (`--parties`), toutes jouées en parallèle.
- Le script refuse toute base qui n'est pas sur `localhost` : il ne touche jamais la base en ligne.

## Lancer

```bash
cd server/sim
npm install
./preparer_base.sh            # Postgres local nu : imitation minimale de Supabase + migrations
node simulation.mjs --zone les-deux --jeu tous --parties 2 --jour-ms 6000
```

Avec le Supabase local (Docker) à la place de `preparer_base.sh` :
`cd server && npx supabase db reset`, puis
`SIM_DB=postgresql://postgres:postgres@127.0.0.1:54322/postgres node sim/simulation.mjs`.

Le rapport (Markdown + JSON complet) est écrit dans `server/sim/rapports/` (ignoré par git) :
résumé des parties, équipe et sort de chaque bot, chronologie nuit par nuit (attaque, défense, gardes,
morts et cause, réserve à minuit, fouilles restantes), chantiers, fouilles, et refus du serveur.

## Options

| Option | Défaut | Effet |
| --- | --- | --- |
| `--zone foret\|mine\|les-deux` | `foret` | Zone de l'expédition |
| `--parties N` | 1 | Parties par zone, jouées en même temps |
| `--joueurs N` | 15 | Bots par partie |
| `--jours N` | 30 | Durée de l'expédition |
| `--jour-ms N` | 2000 | Durée réelle d'une journée de jeu |
| `--afk N` | 1 | Bots qui ne jouent jamais (renvoyés pour inactivité) |
| `--erreur P` | 0.02 | Risque, pour les bots « étourdis », d'oublier de rentrer au camp |
| `--jeu soude\|desuni\|mixte\|tous` | `soude` | Équipe organisée, chacun pour soi (rôles au hasard, garde ses vivres, ne construit pas), moitié-moitié, ou les trois |
| `--retraite` | non | Les bots votent la retraite quand l'attaque tuerait 40 % des vivants |
| `--depart eau=30,vivres=30` | 6 bois, 6 eau, 6 vivres | Réserve du camp au départ |
| `--equilibrage cle=valeur,...` | aucun | Valeurs de la table `balance` à tester ; remises comme avant à la fin |

## Ce que font les bots

Rôles répartis comme une vraie expédition (gardes, bâtisseurs, éclaireurs, intendants, artisans).
Chaque journée : boire et manger (sac, sinon réserve), puis le travail du rôle (chantiers par ordre
de priorité, fabrications de l'artisan, cuisine de l'intendant, garde, récolte du gisement si les PA
le permettent), fouilles sur les cases rentables avec retour au camp avant la nuit, dépôt à la réserve,
garde avec les PA restants, et fermeture de la porte. La stratégie est simple et lisible
(`class Bot` dans `simulation.mjs`) : l'améliorer pour tester d'autres façons de jouer.

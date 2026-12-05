# Maddie : règles du jeu (source de vérité)

Document de conception complet : https://claude.ai/artifact/99bxRa7PAEcCo5TG3tj6fU
Ce fichier résume les règles que le code doit appliquer. Le mettre à jour quand une règle change.

## Concept
Une guilde envoie une expédition de 10 à 15 joueurs vers un gisement rare. Elle monte un camp et doit
le tenir jusqu'à 30 jours contre des vagues nocturnes qui grossissent chaque nuit. Les survivants du
jour 30 sont rapatriés avec leur part de la ressource rare.

## Journée type
1. Matin : rapport de la nuit (morts, dégâts, défense). Les PA sont rendus.
2. Journée : explorer la carte (grille 9 × 9 autour du camp), fouiller, récolter le gisement.
3. Retour au camp : déposer à la réserve commune (tout est inscrit au journal).
4. Soir : chantiers, craft, fermer la porte.
5. Minuit : le serveur résout l'attaque (force des ennemis contre défense totale).

## Valeurs de départ (à équilibrer)
- 6 points d'action (PA) par jour.
- 1 ration et 1 eau par jour. Sans nourriture : affamé (−1 PA). Sans eau : assoiffé (−2 PA). 2 jours sans eau : mort.
- Porte ouverte à minuit : défense fortement réduite.

## Actions
| Action | Coût | Où |
| --- | --- | --- |
| Se déplacer d'une case | 1 PA | Carte |
| Fouiller | 1 PA | Carte (la case s'épuise) |
| Récolter le gisement | 2 PA | Case du gisement |
| Chasser ou cueillir | 1 PA | Carte |
| Déposer / prendre à la réserve | 0 | Camp (prise limitée par jour) |
| Participer à un chantier | 1 PA ou plus | Camp |
| Réparer une défense | 1 PA | Camp |
| Fabriquer | 1 PA | Atelier |
| Cuisiner | 1 PA | Cuisine |
| Manger / boire | 0 | Partout, 1 fois par jour chacun |
| Soigner | 1 PA | Camp |
| Monter la garde | 2 PA | Camp |
| Ouvrir / fermer la porte | 0 | Camp |

### Règles appliquées par le serveur (migration `20261205160000_actions_journee.sql`)
Fonctions appelables par le joueur connecté : `action_rejoindre`, `action_deplacer`, `action_fouiller`,
`action_recolter`, `action_deposer`, `action_prendre`, `action_manger`, `action_boire`, `action_porte`.
- Carte de -4 à +4 autour du camp (0, 0) ; déplacement d'une case, sans diagonale.
- Fouille : hors du camp, 3 fois par case, 80 % de chances de trouver un objet tiré du butin de la zone
  (mine : pierre, fer, eau, vivres ; forêt : bois, vivres, eau, tissu).
- Gisement en (3, -2) par défaut : 1 ressource rare (forêt : bois de cœur ; mine : minerai rare) pour 2 PA.
- Sac de 5 objets. Retrait de la réserve limité à 2 objets par jour et par joueur.
- Manger consomme 1 vivres, boire 1 eau, du sac.
- Dépôt, retrait et porte : au camp seulement, et inscrits au journal.

## Rôles (bonus de base, sans niveaux dans le MVP)
- Éclaireur : déplacement moins cher.
- Bâtisseur : plus de progression de chantier par PA.
- Artisan : craft plus efficace.
- Garde : plus de défense en montant la garde.
- Intendant : plus de nourriture et d'eau tirées des ressources.

## Résolution de minuit (serveur)
Fonction `resolve_night` (migration `20261205120000_resolution_minuit.sql`), lancée chaque minute par
Supabase Cron via `resolve_due_nights`. La nuit du jour N tombe à `started_at + N × day_length` ;
en journées de 24 h, le jour 1 commence au dernier minuit de Paris. Rejouer une nuit ne fait rien.

Dans l'ordre :
1. Faim et soif : sans manger ou sans boire dans la journée, le compteur augmente. 2 jours sans eau : mort (cause « soif »).
2. Un joueur hors du camp (case 0, 0) à minuit meurt (cause « dehors »).
3. Attaque : force = 10 + 4 × (N − 1) + 0,5 × (N − 1)², arrondie (nuit 1 : 10, nuit 10 : 87, nuit 30 : 547).
   Défense = défense du camp, ou un quart seulement si la porte est ouverte.
   Chaque tranche de 5 points non arrêtés fait une victime parmi les joueurs du camp (tirage déterministe).
4. Matin : 6 PA, −1 si affamé, −2 si assoiffé. Repas et eau remis à zéro.
5. Plus personne en vie : expédition anéantie. Dernière nuit passée : rapatriement des survivants. Sinon, jour suivant.

Toutes ces valeurs sont dans la table `balance`.

## Zones du MVP
- Forêt ancienne : bois de cœur ; loups, araignées géantes (grimpent), sylvains corrompus.
- Mine abandonnée : minerai ; gobelins (creusent sous les murs), kobolds, trolls des cavernes.

## Mort
Le joueur quitte l'expédition, perd sa part du butin et les objets portés. Son sac reste récupérable.
Il garde toute l'expérience gagnée, proportionnelle aux jours survécus. Inactif 2 jours : renvoyé sans récompense.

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

## Rôles (appliqués par le serveur)
- Éclaireur : 2 déplacements gratuits par jour.
- Bâtisseur : 2 points d'avancement de chantier par PA au lieu de 1.
- Artisan : fabrique sans dépenser de PA (1 PA pour les autres).
- Garde : 10 de défense en montant la garde (5 pour les autres).
- Intendant : 1 ration de plus à chaque cuisine.

## Chantiers (migration `20261205170000_regles_completes.sql`)
Le premier PA investi lance le chantier et prend ses ressources dans la réserve. On ne dépense jamais
plus de PA que le chantier n'en demande encore. Terminé, il ajoute sa défense au camp.

| Chantier | Défense | Coût | Avancement requis | Prérequis |
| --- | --- | --- | --- | --- |
| Pieux | 6 | 2 bois | 2 | |
| Palissade | 10 | 3 bois | 4 | |
| Fosse | 8 | 2 pierre | 6 | |
| Établi | 0 | 3 bois | 3 | |
| Cuisine | 0 | 2 pierre, 1 bois | 2 | |
| Puits | 0 | 3 pierre | 4 | |
| Herse | 15 | 2 fer, 2 planche | 6 | Palissade |
| Tour de guet | 2 | 3 planche, 1 corde | 6 | Palissade |
| Mur de pierre | 25 | 6 pierre, 1 fer | 10 | Palissade |

- Puits : +3 eaux dans la réserve chaque matin.
- Tour de guet : donne la force de l'attaque de la nuit (`prevision_attaque`).

## Craft (de la réserve vers la réserve, au camp)
| Recette | Atelier | Entrées | Sortie |
| --- | --- | --- | --- |
| Planche | Établi | 2 bois | 1 planche |
| Corde | Établi | 2 tissu | 1 corde |
| Piège à mâchoires | Établi | 1 fer, 1 planche | +3 défense |
| Ration | Cuisine | 1 vivres | 1 ration |
| Ragoût | Cuisine | 2 vivres, 1 eau | 3 rations |

Manger consomme une ration en priorité, sinon des vivres.

## Garde de nuit
Au camp, 2 PA, une fois par nuit. La défense des gardes vivants s'ajoute à celle du camp
(et subit aussi la réduction si la porte est ouverte).

## Fureur des morts (migration `20261205180000_fureur_des_morts.sql`)
Chaque joueur mort depuis le début de l'expédition (soif, dehors, attaque) ajoute +25 % à la force de
base de toutes les attaques suivantes : 1 mort = ×1,25, 2 morts = ×1,5, 4 morts = ×2.
Les morts de la nuit (soif, dehors) comptent déjà pour l'attaque de cette même nuit.
Les joueurs renvoyés pour inactivité ne comptent pas. La tour de guet annonce la force réelle.
Réglage : `death_attack_bonus` dans la table `balance`.

## Nuit, compléments
- Avant tout : un joueur sans aucune action depuis 2 jours est renvoyé, sans récompense.
- Après les morts : le sac de chaque joueur mort ou renvoyé est versé à la réserve.
- Au matin : gardes et déplacements gratuits remis à zéro, eau du puits ajoutée.

## Zones du MVP
- Forêt ancienne : bois de cœur ; loups, araignées géantes (grimpent), sylvains corrompus.
- Mine abandonnée : minerai ; gobelins (creusent sous les murs), kobolds, trolls des cavernes.

## Mort
Le joueur quitte l'expédition, perd sa part du butin et les objets portés. Son sac reste récupérable.
Il garde toute l'expérience gagnée, proportionnelle aux jours survécus. Inactif 2 jours : renvoyé sans récompense.

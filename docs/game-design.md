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
| Corvée d'eau | 1 PA | Camp (6 par jour pour tout le camp, 12 avec le puits) |

### Règles appliquées par le serveur (migration `20261205160000_actions_journee.sql`)
Fonctions appelables par le joueur connecté : `action_rejoindre`, `action_deplacer`, `action_fouiller`,
`action_recolter`, `action_deposer`, `action_prendre`, `action_manger`, `action_boire`, `action_porte`.
- Carte de -4 à +4 autour du camp (0, 0) ; déplacement d'une case, sans diagonale.
- Fouille : hors du camp, 5 fois par case (+1 rendue chaque nuit, voir Cohésion), 80 % de chances de trouver un objet tiré du butin de la zone
  (mine : pierre, fer, eau, vivres ; forêt : bois, vivres, eau, tissu).
- Gisement en (2, -1) par défaut (à portée d'un éclaireur ; (3, -2) avant la migration cohésion) : 1 ressource rare (forêt : bois de cœur ; mine : minerai rare) pour 2 PA.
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
Depuis la migration `20261208150000_cohesion.sql` : seuls les morts des nuits précédentes comptent
(les morts de soif d'une nuit ne gonflent plus l'attaque de cette même nuit), et le bonus est plafonné
à +100 % (`death_attack_bonus_max`). Les joueurs renvoyés pour inactivité ne comptent pas.
La tour de guet annonce la force réelle. Réglage : `death_attack_bonus` dans la table `balance`.

## Cohésion du camp (migration `20261208150000_cohesion.sql`, demandée par Rose le 2026-12-08)
Un camp organisé doit tenir longtemps ; un camp où chacun joue pour soi doit tomber vite.
Validé par simulation (`server/sim`, `--jeu tous`).
- **Cohésion d'une journée** (0 à 100 %) = 60 % × participation + 40 % × rôles tenus.
  Participation : part des joueurs présents (inactifs et morts de la journée compris) qui ont donné au camp
  ce jour-là : dépôt, chantier, garde, fabrication ou corvée d'eau. Rôles tenus : nombre de rôles différents
  parmi eux, sur 5 (ou sur le nombre de joueurs s'ils sont moins de 5). Prendre dans la réserve ne compte pas.
- **Effet** : l'attaque de la nuit est multipliée par 1,5 à 0 % de cohésion et par 0,7 à 100 %
  (`cohesion_attack_max`, `cohesion_attack_min`). Le rapport de nuit donne la cohésion ;
  `cohesion_du_jour` la montre pendant la journée.
- **Corvée d'eau** (`action_puiser`, 1 PA, au camp) : 2 eaux à la réserve, 3 pour un intendant.
  6 corvées par jour pour tout le camp, 12 avec le puits. C'est la source principale d'eau : sans elle,
  15 joueurs meurent de soif avant la nuit 4.
- **Provisions de départ** : 2 eaux et 2 vivres par joueur, en plus de ce que donnent la guilde ou le seed.
- **Rôles indispensables** : seul un bâtisseur lance un chantier (les autres aident ensuite) ;
  l'intendant rapporte plus d'eau ; seul l'éclaireur atteint le gisement dans la journée.
- **Zones** : la forêt trouve aussi de la pierre, la mine du bois. Nouvelles défenses à l'établi :
  pieux affûtés (1 planche, 1 résine : +4), éboulis piégé (2 pierres : +3).
- **Carte** : 5 fouilles par case au lieu de 3, et chaque case regagne 1 fouille par nuit.
- **Attaque** : accélération réduite (`wave_per_day_squared` 0,5 → 0,3) : 378 la nuit 30 au lieu de 547.
- **Robustesse** : une action verrouille l'expédition avant le joueur (plus d'interblocage avec la nuit),
  une expédition en erreur ne bloque plus la nuit des autres, deux lancements simultanés d'un même chantier
  ne renvoient plus d'erreur technique.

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

## Guildes, phase 1 (migration `20261205190000_guildes.sql`, validé avec Rose le 2026-12-05)
- **La guilde passe avant le joueur.** Un joueur n'est que dans une guilde. Il crée une guilde (nom unique,
  tag de 3 ou 4 lettres) et en devient chef, ou y entre par demande acceptée par un officier, ou par invitation.
  Après un départ ou une exclusion : 24 h avant d'entrer dans une autre guilde (`guild_leave_cooldown_hours`).
- **Taille** : 30 membres (`guild_base_size`), +10 par niveau de quartier général jusqu'à 70 (phase 2).
- **Rangs** : chef (promouvoir, transmettre, message du jour, exclure tout le monde), officier (accepter,
  inviter, exclure un membre, lancer une expédition), membre. Le chef ne part pas sans nommer un successeur ;
  seul, il dissout la guilde.
- **Expéditions de guilde** : un officier choisit zone, durée (7, 15, 30 jours) et taille (10 à 15).
  Inscriptions jusqu'au premier minuit (Paris) au moins 24 h plus tard (`guild_signup_hours`) ; départ si
  au moins 5 inscrits (`guild_min_players`), sinon annulée. Une expédition de guilde active à la fois
  (`guild_active_expeditions`). Les joueurs d'une autre guilde ou sans guilde y viennent en renfort.
- **Limite par joueur** : 3 expéditions actives (`player_max_expeditions`), dont une seule de guilde
  (`player_max_guild_expeditions`). Les expéditions ouvertes permettent de jouer sans la guilde.
- **Retraite** : chaque vivant vote (`action_retraite`). À minuit, si plus de la moitié des vivants a voté,
  l'expédition rentre avant l'attaque. Les votes repartent à zéro chaque matin.
- **Banque** : à la fin d'une expédition de guilde (retraite ou fin des jours), toutes les ressources du camp
  et des sacs des survivants vont à la banque. Personne ne peut les retirer ; chef et officiers les
  dépenseront (quartier général, provisions, phase 2). Expédition anéantie : tout est perdu.
- **Suivi** (`guilde_suivi`) : pour chaque expédition de la guilde, statut, jour, prochaine attaque,
  vivants, morts, ressource rare au camp, votes de retraite, et pour chacun rôle, vivant, a agi, au camp.

## Guildes, phase 2 (migration `20261205200000_guildes_phase_2.sql`)
- **Quartier général** (table `hq_levels`), amélioré par le chef avec la ressource rare de la banque
  (bois de cœur et minerai rare confondus, on puise d'abord dans la plus abondante) :

  | Niveau | Coût | Débloque |
  | --- | --- | --- |
  | 1 | 0 | 30 membres, une expédition à la fois, 15 joueurs |
  | 2 | 50 | 40 membres, provisions de départ : jusqu'à 10 vivres et 10 eau pris dans la banque |
  | 3 | 150 | 50 membres, deux expéditions en même temps, jusqu'à 20 joueurs |
  | 4 | 300 | 60 membres, palissade déjà montée au départ |
  | 5 | 600 | 70 membres, bannière de guilde : +5 de défense au départ |

  Les nouvelles zones prévues aux niveaux 4 et 5 restent à définir.
- **Succession** : un chef sans connexion depuis 7 jours (`chef_absence_days`, présence mise à jour par
  `je_suis_la`) est remplacé à minuit par l'officier le plus ancien, à défaut le membre le plus ancien.
- **Chat de guilde** : 300 caractères par message, 50 derniers messages ; le client actualise toutes
  les 10 s (la table est publiée pour Supabase Realtime, à brancher plus tard).
- **Réputation** à la fin de chaque expédition de guilde avec survivants : 10 par jour tenu + 1 par ressource
  rare rapportée + 50 si personne n'est mort. Classement : réputation des 7 derniers jours, puis totale.
- **Objets de joueur** (coffre personnel, table `player_items`) : chaque survivant d'une expédition (de guilde
  ou non) reçoit un trophée de la zone par tranche commencée de 5 jours, et une trouvaille rare s'il a tenu
  jusqu'au bout. Les objets se revendent au marchand contre des écus (`objet_vendre`) ou s'échangent avec
  n'importe quel joueur : un objet contre un objet et/ou des écus, tout est vérifié et échangé d'un coup à
  l'acceptation (`echange_proposer`, `echange_repondre`, `echange_annuler`).

## Progression entre parties (migration `20261205210000_progression.sql`, validé avec Rose le 2026-12-05)
- **XP de métier** : 10 par nuit survécue (`xp_per_night`) sur le rôle joué ; +50 % de l'XP de l'expédition
  pour qui tient jusqu'au bout ou rentre par retraite (`xp_end_bonus`). Un mort garde ses nuits ; un renvoyé
  pour inactivité perd l'XP de l'expédition. Métier de 1 à 50 : XP totale du niveau L = 40(L-1) + (L-1)L
  (niveau 10 : 450, une expédition de 30 jours ; niveau 30 : 2 030 ; niveau 50 : 4 410).
- **Renom** : la même XP + le renom des succès. Compte de 1 à 100 : renom du niveau L = 50(L-1) + 2(L-1)L.
- **Paliers de métier** (tous les 10 niveaux) :
  - Éclaireur : 3 déplacements gratuits · +10 % de trouvaille · une fouille par jour sur une case épuisée ·
    +1 place de sac · retour au camp pour 1 PA une fois par jour.
  - Bâtisseur : 1 PA de chantier offert par jour · +10 % de défense sur ses chantiers · un lancement par jour
    coûte un matériau de moins · 3 points d'avancement par PA · fortifier (+5 cette nuit, 1 PA, une fois par jour).
  - Artisan : +1 objet une fois par jour · fabrique sans l'atelier · une recette par jour coûte un matériau de
    moins · recettes avancées (barricade, conserves) · équipement pour son coffre (lame ouvragée, cape de veilleur).
  - Garde : 12 de défense de garde · garde sans PA · 15 de défense de garde · +5 de défense de garde
    (une victime de moins) · dernier rempart (+30 une nuit par expédition).
  - Intendant : +2 rations à la cuisine · nourriture hors limite de prises · le puits donne 2 eaux de plus ·
    réserves (personne n'a faim une nuit, une fois par expédition) · festin (+1 PA pour tous, une fois par expédition).
- **Améliorations du compte** : 5 titre · 10 +1 place de sac · 15 un objet de départ (eau, ration ou planche) ·
  20 une action d'éclat par expédition · 30 un second objet de départ · 40 deux actions d'éclat · 50 +1 place de
  sac · 60 +1 prise par jour dans la réserve · 75 trois actions d'éclat · 100 Légende.
- **Actions d'éclat** : second souffle (+3 PA), retour éclair (au camp), veille (garde sans PA), fouille sûre
  (fouille gratuite qui trouve à coup sûr).
- **Succès** (13, à paliers) : chaque palier donne un titre ; les deux premiers paliers donnent du renom, les
  suivants des écus. Déblocages : 20 nuits de garde → ration de départ, 100 fouilles → eau de départ,
  15 chantiers → planche de départ. Seul survivant d'une nuit : succès et +1 action d'éclat à la prochaine
  expédition. Un renvoi ou une mort ne rapportent rien.

## Ressources et crafts (migration `20261205220000_ressources_crafts.sql`)
- **Fouille** : la forêt donne aussi herbes, champignons et résine ; la mine, charbon et argile.
- **Nouveaux ateliers** (chantiers sans défense) : forge (3 pierre, 1 fer), four (2 pierre, 2 argile),
  apothicairerie (2 planche, 2 herbes). **Mur de briques** : 6 briques et 1 lingot, +30 de défense, après la palissade.
- **Recettes** : établi → torche (bois + résine) ; forge → lingot (2 fer + charbon), chausse-trapes (+5 déf.),
  lames de rempart (+12 déf.) ; four → briques (2 argile + charbon), pots de poix (+7 déf.) ; cuisine → tisane
  (herbes + eau), soupe aux champignons (3 rations) ; apothicairerie → remède (2 herbes + résine), baume (2 remèdes).
- **Objets à utiliser depuis le sac** (`action_utiliser`, table `usable_items`) : tisane (compte comme boire, +1 PA),
  remède (+3 PA, une fois par jour), torche (la prochaine fouille du jour trouve à coup sûr ; elle s'éteint la nuit),
  plus ration, vivres et eau.
- **Client** : le menu des ateliers a un onglet par atelier, montre les ingrédients avec leurs icônes, ce qui manque
  et pourquoi une recette est bloquée ; le sac a un bouton Utiliser avec l'effet de l'objet.

## Crafts du camp, repas et ateliers hors expédition

### Améliorations du camp
| Bâtiment | Coût | Effet |
|---|---|---|
| Tonneau de pluie | 2 planches, 1 corde, 3 PA | +2 eau chaque matin |
| Fumoir (requiert cuisine) | 3 bois, 2 pierres, 4 PA | chaque matin, 1 vivre devient 2 rations |
| Dortoir (requiert palissade) | 4 planches, 3 tissus, 10 PA | +1 PA chaque matin pour tous |

### Repas (cuisine ou four)
Pain, bouillon (mange et boit), plat mijoté (+1 PA), tourte (+2 PA). Un repas compte comme le repas du jour.

### Équipement emporté
Objets du coffre du joueur, un porté par expédition : sac de cuir (+1 place), bottes de marche
(1 déplacement gratuit par jour), cape de veilleur (garde à −1 PA), lame ouvragée (+3 défense au camp).
L'équipement quitte le coffre au départ, revient aux survivants, est perdu en cas de mort.

### Atelier personnel
Trophées + écus → équipement (table `player_recipes`, RPC `objet_fabriquer`).

### Atelier de guilde
Les officiers dépensent la banque de guilde (`guild_recipes`, RPC `guilde_fabriquer`) :
- objets offerts à un membre (sac, bottes ; cape et lame dès QG 2) ;
- améliorations permanentes (`guild_upgrades`) : caisse de vivres (+5 vivres au départ),
  tonneaux de guilde (+5 eau), plans d'atelier (QG 2, établi monté au départ),
  cuisine de campagne (QG 3, cuisine montée au départ).
Valeurs d'équilibrage dans `balance` (rain_barrel_water, dormitory_ap, smokehouse_rations,
equip_blade_defense, guild_provisions).

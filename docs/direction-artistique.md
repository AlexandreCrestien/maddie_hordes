# Direction artistique (low-poly, validée le 2026-12-05)

Planche et maquette : voir les rendus dans `client/assets/generes/`.

## Style
- **Low-poly à facettes**, modélisé dans Blender et rendu en 2D (PNG transparents).
- **Vue de dessus légèrement inclinée** (15° pour les tuiles, pour qu'elles se raccordent dans la grille ;
  45 à 60° pour les bâtiments et icônes, pour lire leur silhouette). Caméra orthographique.
- **Lumière de fin de jour** : soleil chaud venant du haut à gauche, ombres douces, ciel bleu-gris.
- **Nuit** : même rendu teinté bleu-violet et assombri (appliqué dans Godot, pas d'asset en plus).
  Seuls le feu, les cristaux et la magie restent lumineux : c'est ce qui guide l'œil la nuit.
- Univers médiéval fantastique original : rien de repris d'un jeu existant.

## Palette
| Rôle | Couleur |
| --- | --- |
| Herbe / feuillage | #5f7a3a, #45592c, #3f6b3a, #6f9a45 |
| Terre / bois | #8a6a45, #5e4a35, #6b4a2f, #a7774a |
| Pierre / fer | #7d8088, #565a63, #9aa3ad |
| Eau | #4d8fc4 |
| Toiles | #d9c7a0, #a8442f |
| Accents lumineux | feu #ff9a3c, cristal #7fd3ff, magie #4fb39a |

## Règles de lisibilité mobile
- Une tuile s'affiche vers 70 px : une seule idée par tuile, gros volumes, peu de petits détails.
- Les éléments importants (camp, gisement) ont une couleur qui tranche avec le sol de la zone.
- Les icônes de ressources ont chacune une couleur dominante différente.
- Au moins 3 variantes par sol de zone pour éviter l'effet papier peint.

## Pipeline
`blender --background --factory-startup --python assets-src/blender/generer_assets.py -- client/assets/generes 256`
Chaque asset est une fonction Python (formes simples, graine aléatoire fixe) : on peut en ajouter ou en
retoucher avec Claude Code, et régénérer tout le jeu d'un coup. Les fichiers .blend faits à la main
vont dans `assets-src/` (Git LFS) et sont exportés au même format.

## Contenu généré
- Tuiles : forêt et mine (3 variantes chacune), camp, gisements.
- Chantiers : les 9 (pieux, palissade, fosse, herse, mur de pierre, tour de guet, établi, cuisine, puits).
- Icônes : bois, bois de cœur, pierre, fer, minerai rare, eau, vivres, planche, corde, tissu, ration.
- Rôles : éclaireur (capuche et arc), bâtisseur (casque et marteau), artisan (tablier et outils),
  garde (lance et bouclier), intendant (marmite).
- Créatures : forêt (loup sinistre, araignée géante, sylvain corrompu), mine (gobelin, kobold, troll des cavernes).

## Intégration dans le jeu
L'écran du camp affiche les créatures de la zone, les tuiles sur la carte (variante stable par case),
les icônes des ressources et des bâtiments, et le portrait du rôle de chaque membre. Le choix du rôle
à l'inscription montre aussi les portraits. Entre 20 h et 6 h (heure du téléphone), la carte est teintée de nuit.

## À faire
- Créatures des zones à venir (marais, nécropole, terres brûlées).
- Animations simples (créatures qui avancent la nuit, feu qui vacille).

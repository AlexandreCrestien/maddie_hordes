"""Maddie : génération procédurale des assets 2D (tuiles, bâtiments, icônes) avec Blender.

Style : low-poly à facettes, vue de dessus légèrement inclinée, palette chaude de fin de jour.
Chaque asset est modélisé par une fonction, puis rendu en PNG transparent.

Lancer (Blender 4.x) :
    blender --background --factory-startup --python assets-src/blender/generer_assets.py -- <dossier_sortie> [taille]

Option : une liste de noms séparés par des virgules après la taille, pour ne générer que ceux-là.
Les rendus vont dans <dossier_sortie>/tuiles, /batiments et /icones.
"""

import math
import os
import random
import sys

import bpy
from mathutils import Vector

# --- Palette (sRGB) -----------------------------------------------------------

PALETTE = {
    "herbe": "#5f7a3a",
    "herbe_sombre": "#45592c",
    "feuillage": "#3f6b3a",
    "feuillage_clair": "#6f9a45",
    "feuillage_magique": "#4fb39a",
    "tronc": "#6b4a2f",
    "bois_clair": "#a7774a",
    "terre": "#8a6a45",
    "terre_sombre": "#5e4a35",
    "roche": "#7d8088",
    "roche_sombre": "#565a63",
    "cristal": "#7fd3ff",
    "fer": "#9aa3ad",
    "eau": "#4d8fc4",
    "toile": "#d9c7a0",
    "toile_rouge": "#a8442f",
    "feu": "#ff9a3c",
    "pain": "#c8873e",
    "pomme": "#b8402e",
    "peau": "#d9a47c",
    "cheveux": "#4a3324",
    "vert_capuche": "#3f5e34",
    "bleu_tunique": "#3d5a85",
    "gris_acier": "#b7bec6",
    "cuir": "#7a5232",
    "tablier": "#cbb894",
    "or": "#d9a93c",
    "loup": "#5d5a63",
    "araignee": "#2f2a36",
    "yeux": "#ffcf4a",
    "yeux_rouges": "#ff4a3a",
    "gobelin": "#6f8f3a",
    "kobold": "#a5553a",
    "troll": "#7b8a86",
    "ecorce_morte": "#4a3d33",
    "argile": "#b5653f",
    "charbon": "#2b2b2e",
    "resine": "#d99a2b",
    "herbes": "#6fa04a",
    "champignon": "#c9b49a",
    "chapeau": "#9a3b2a",
    "brique": "#a54a33",
    "verre": "#bfe3d8",
    "potion": "#8a4fb3",
}


def hex_to_linear(h: str) -> tuple:
    h = h.lstrip("#")
    rgb = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    lin = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in rgb]
    return (*lin, 1.0)


# --- Scène ----------------------------------------------------------------------

def reset_scene(size: int) -> None:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 48
    scene.cycles.use_denoising = False  # certaines versions de Blender n'ont pas OpenImageDenoise
    scene.render.film_transparent = True
    scene.render.resolution_x = size
    scene.render.resolution_y = size
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    scene.view_settings.view_transform = "Standard"

    world = bpy.data.worlds.new("Monde")
    scene.world = world
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs[0].default_value = hex_to_linear("#8fa3c8")
    world.node_tree.nodes["Background"].inputs[1].default_value = 0.6

    # Soleil chaud de fin de journée
    sun = bpy.data.lights.new("Soleil", "SUN")
    sun.energy = 3.2
    sun.color = (1.0, 0.86, 0.68)
    sun.angle = math.radians(8)
    sun_obj = bpy.data.objects.new("Soleil", sun)
    sun_obj.rotation_euler = (math.radians(50), math.radians(10), math.radians(-35))
    scene.collection.objects.link(sun_obj)


def camera(ortho_scale: float, tilt_deg: float = 35.0, target_z: float = 0.3) -> None:
    """Caméra orthographique, vue de dessus inclinée de tilt_deg (0 = pile au-dessus)."""
    cam = bpy.data.cameras.new("Camera")
    cam.type = "ORTHO"
    cam.ortho_scale = ortho_scale
    obj = bpy.data.objects.new("Camera", cam)
    t = math.radians(tilt_deg)
    dist = 20
    obj.location = (0, -dist * math.sin(t), target_z + dist * math.cos(t))
    obj.rotation_euler = (t, 0, 0)
    bpy.context.scene.collection.objects.link(obj)
    bpy.context.scene.camera = obj


_materials: dict = {}


def mat(name: str) -> bpy.types.Material:
    if name in _materials and _materials[name].name in bpy.data.materials:
        return _materials[name]
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    bsdf = m.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = hex_to_linear(PALETTE[name])
    bsdf.inputs["Roughness"].default_value = 0.85
    if name in ("cristal", "feu", "feuillage_magique", "yeux", "yeux_rouges"):
        bsdf.inputs["Emission Color" if "Emission Color" in bsdf.inputs else "Emission"].default_value = \
            hex_to_linear(PALETTE[name])
        bsdf.inputs["Emission Strength"].default_value = 1.5
    _materials[name] = m
    return m


def finish(obj: bpy.types.Object, material: str, flat: bool = True) -> bpy.types.Object:
    obj.data.materials.append(mat(material))
    if flat:
        for p in obj.data.polygons:
            p.use_smooth = False
    return obj


def jitter(obj: bpy.types.Object, amount: float, rng: random.Random) -> None:
    """Déforme légèrement les sommets pour l'aspect taillé à la main."""
    for v in obj.data.vertices:
        v.co += Vector((rng.uniform(-amount, amount), rng.uniform(-amount, amount), rng.uniform(-amount, amount)))


def cube(loc, scale, material, rot_z=0.0):
    bpy.ops.mesh.primitive_cube_add(location=loc, rotation=(0, 0, rot_z))
    o = bpy.context.object
    o.scale = scale
    return finish(o, material)


def cone(loc, r1, r2, depth, material, verts=6, rot=(0, 0, 0)):
    bpy.ops.mesh.primitive_cone_add(vertices=verts, radius1=r1, radius2=r2, depth=depth, location=loc, rotation=rot)
    return finish(bpy.context.object, material)


def cyl(loc, r, depth, material, verts=8, rot=(0, 0, 0)):
    bpy.ops.mesh.primitive_cylinder_add(vertices=verts, radius=r, depth=depth, location=loc, rotation=rot)
    return finish(bpy.context.object, material)


def rock(loc, size, material, rng):
    bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=1, radius=size, location=loc)
    o = bpy.context.object
    o.scale = (1, rng.uniform(0.7, 1.1), rng.uniform(0.5, 0.8))
    jitter(o, size * 0.25, rng)
    return finish(o, material)


def ground(material, rng, height=0.25):
    """Socle de tuile : un bloc 2 × 2 au relief irrégulier."""
    bpy.ops.mesh.primitive_grid_add(x_subdivisions=6, y_subdivisions=6, size=2)
    top = bpy.context.object
    for v in top.data.vertices:
        if abs(v.co.x) < 0.99 and abs(v.co.y) < 0.99:
            v.co.z += rng.uniform(-0.015, 0.025)
    finish(top, material)
    cube((0, 0, -height / 2 - 0.005), (1, 1, height / 2), "terre_sombre")


def tree(loc, rng, magic=False, scale=1.0):
    h = rng.uniform(0.9, 1.3) * scale
    cyl((loc[0], loc[1], h * 0.2), 0.07 * scale, h * 0.4, "tronc", verts=6)
    leaf = "feuillage_magique" if magic else rng.choice(["feuillage", "feuillage_clair"])
    for i, (r, z) in enumerate([(0.42, 0.45), (0.33, 0.75), (0.22, 1.0)]):
        c = cone((loc[0], loc[1], h * z), r * scale, 0, h * 0.45, leaf, verts=7,
                 rot=(0, 0, rng.uniform(0, math.pi)))
        jitter(c, 0.03 * scale, rng)


# --- Tuiles -----------------------------------------------------------------------

def tuile_foret(rng):
    ground("herbe", rng)
    for _ in range(4):
        tree((rng.uniform(-0.55, 0.55), rng.uniform(-0.6, 0.15), 0), rng, scale=rng.uniform(0.6, 0.85))
    for _ in range(3):
        rock((rng.uniform(-0.8, 0.8), rng.uniform(-0.8, 0.8), 0.03), 0.07, "roche", rng)


def tuile_mine(rng, rails=True):
    ground("terre", rng)
    for _ in range(rng.randint(3, 6)):
        rock((rng.uniform(-0.75, 0.75), rng.uniform(-0.75, 0.75), 0.08),
             rng.uniform(0.12, 0.28), rng.choice(["roche", "roche_sombre"]), rng)
    if not rails:
        return
    # Rails abandonnés
    for x in (-0.12, 0.12):
        cube((x, 0, 0.03), (0.02, 0.9, 0.02), "fer")
    for y in [-0.7 + 0.28 * i for i in range(6)]:
        cube((0, y, 0.015), (0.2, 0.04, 0.015), "bois_clair")


def tuile_mine_variante(rng):
    tuile_mine(rng, rails=False)


def tuile_foret_clairsemee(rng):
    ground("herbe", rng)
    for _ in range(rng.randint(1, 2)):
        tree((rng.uniform(-0.5, 0.5), rng.uniform(-0.55, 0.15), 0), rng, scale=rng.uniform(0.55, 0.8))
    for _ in range(5):
        rock((rng.uniform(-0.8, 0.8), rng.uniform(-0.8, 0.8), 0.03), rng.uniform(0.05, 0.1), "roche", rng)


def tuile_camp(rng):
    ground("herbe_sombre", rng)
    # Feu de camp
    for a in range(7):
        ang = a / 7 * math.tau
        rock((0.22 * math.cos(ang), 0.22 * math.sin(ang), 0.04), 0.06, "roche", rng)
    for a in range(3):
        cyl((0, 0, 0.06), 0.03, 0.35, "tronc", rot=(math.radians(70), 0, a * math.tau / 3))
    c = cone((0, 0, 0.18), 0.12, 0, 0.3, "feu", verts=5)
    jitter(c, 0.02, rng)
    # Tentes
    for (x, y, rz, cloth) in [(-0.55, 0.45, 0.4, "toile"), (0.55, 0.5, -0.5, "toile_rouge"), (0.0, -0.6, 0.1, "toile")]:
        cone((x, y, 0.22), 0.32, 0, 0.45, cloth, verts=4, rot=(0, 0, rz + math.pi / 4))


def tuile_gisement_mine(rng):
    tuile_mine(rng)
    for _ in range(5):
        c = cone((rng.uniform(-0.35, 0.35), rng.uniform(-0.35, 0.35), 0.2), rng.uniform(0.06, 0.1), 0,
                 rng.uniform(0.35, 0.6), "cristal", verts=5,
                 rot=(rng.uniform(-0.4, 0.4), rng.uniform(-0.4, 0.4), 0))
        jitter(c, 0.01, rng)


def tuile_gisement_foret(rng):
    ground("herbe", rng)
    tree((0, -0.2, 0), rng, magic=True, scale=0.95)
    for _ in range(4):
        rock((rng.uniform(-0.8, 0.8), rng.uniform(-0.8, 0.8), 0.03), 0.08, "roche", rng)


# --- Bâtiments ----------------------------------------------------------------------

def palissade(rng):
    for i in range(9):
        x = -0.8 + i * 0.2
        h = rng.uniform(0.75, 0.95)
        cyl((x, 0, h / 2), 0.09, h, "tronc", verts=6)
        cone((x, 0, h + 0.08), 0.09, 0, 0.16, "bois_clair", verts=6)
    cube((0, 0.1, 0.45), (0.9, 0.03, 0.04), "bois_clair")


def tour_de_guet(rng):
    for x in (-0.35, 0.35):
        for y in (-0.35, 0.35):
            cyl((x, y, 0.8), 0.06, 1.6, "tronc", verts=6)
    cube((0, 0, 1.6), (0.5, 0.5, 0.05), "bois_clair")
    for (x, y, sx, sy) in [(0, -0.48, 0.5, 0.03), (0, 0.48, 0.5, 0.03), (-0.48, 0, 0.03, 0.5), (0.48, 0, 0.03, 0.5)]:
        cube((x, y, 1.78), (sx, sy, 0.13), "tronc")
    cone((0, 0, 2.2), 0.72, 0, 0.55, "toile_rouge", verts=4, rot=(0, 0, math.pi / 4))


def puits(rng):
    for a in range(10):
        ang = a / 10 * math.tau
        rock((0.42 * math.cos(ang), 0.42 * math.sin(ang), 0.2), 0.16, "roche", rng)
    cyl((0, 0, 0.3), 0.32, 0.05, "eau", verts=12)
    for x in (-0.45, 0.45):
        cyl((x, 0, 0.6), 0.04, 1.0, "tronc", verts=6)
    cyl((0, 0, 1.05), 0.04, 1.0, "tronc", verts=6, rot=(0, math.radians(90), 0))
    cone((0, 0, 1.25), 0.65, 0, 0.35, "bois_clair", verts=4, rot=(0, 0, math.pi / 4))


# --- Icônes -------------------------------------------------------------------------

def icone_bois(rng):
    for i, (x, z) in enumerate([(-0.18, 0.15), (0.18, 0.15), (0, 0.45)]):
        cyl((x, 0, z), 0.17, 0.9, "tronc", verts=8, rot=(0, math.radians(90), math.radians(20)))


def icone_pierre(rng):
    rock((-0.15, 0, 0.2), 0.3, "roche", rng)
    rock((0.25, 0.05, 0.15), 0.2, "roche_sombre", rng)


def icone_fer(rng):
    """Pile de trois lingots."""
    for (x, z, rz) in [(-0.24, 0.1, 0.0), (0.24, 0.1, 0.0), (0.0, 0.3, 0.08)]:
        bpy.ops.mesh.primitive_cube_add(location=(x, 0, z), rotation=(0, 0, rz))
        o = bpy.context.object
        o.scale = (0.22, 0.42, 0.09)
        # Dessus plus petit que le dessous : forme de lingot
        for v in o.data.vertices:
            if v.co.z > 0:
                v.co.x *= 0.75
                v.co.y *= 0.85
        finish(o, "fer")


def icone_eau(rng):
    cyl((0, 0, 0.3), 0.3, 0.6, "tronc", verts=10)
    cyl((0, 0, 0.61), 0.27, 0.02, "eau", verts=10)
    for z in (0.12, 0.48):
        cyl((0, 0, z), 0.31, 0.05, "fer", verts=10)


def icone_vivres(rng):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=8, ring_count=5, radius=0.3, location=(-0.1, 0, 0.2))
    o = bpy.context.object
    o.scale = (1.4, 0.9, 0.7)
    finish(o, "pain")
    bpy.ops.mesh.primitive_uv_sphere_add(segments=8, ring_count=6, radius=0.18, location=(0.35, -0.15, 0.17))
    finish(bpy.context.object, "pomme")


def icone_minerai_rare(rng):
    rock((0, 0, 0.12), 0.28, "roche_sombre", rng)
    for _ in range(4):
        cone((rng.uniform(-0.15, 0.15), rng.uniform(-0.1, 0.1), 0.35), 0.08, 0, 0.45, "cristal", verts=5,
             rot=(rng.uniform(-0.5, 0.5), rng.uniform(-0.5, 0.5), 0))



def rotate_all(angle_z: float) -> None:
    """Tourne tout le modèle autour de l'axe vertical (à appeler avant la caméra)."""
    for o in bpy.context.scene.objects:
        if o.type == "MESH":
            o.location.rotate(__import__("mathutils").Euler((0, 0, angle_z)))
            o.rotation_euler.z += angle_z


def icone_bois_de_coeur(rng):
    icone_bois(rng)
    for (x, z) in [(-0.18, 0.15), (0.18, 0.15), (0, 0.45)]:
        cyl((x, 0, z), 0.08, 0.92, "feuillage_magique", verts=8, rot=(0, math.radians(90), math.radians(20)))


# --- Personnages des rôles -------------------------------------------------------------

def sphere(loc, r, material, scale=(1, 1, 1), segments=8, rings=6):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=segments, ring_count=rings, radius=r, location=loc)
    o = bpy.context.object
    o.scale = scale
    return finish(o, material)


def humain(tunique, capuche=None, casque=False):
    """Silhouette commune : jambes, tunique, bras, tête. Hauteur environ 1,6."""
    for x in (-0.11, 0.11):
        cyl((x, 0, 0.25), 0.08, 0.5, "cuir", verts=6)
    cone((0, 0, 0.75), 0.3, 0.2, 0.6, tunique, verts=8)
    for x in (-0.3, 0.3):
        cyl((x, 0, 0.8), 0.06, 0.5, tunique, verts=6, rot=(0, math.radians(15 if x > 0 else -15), 0))
        sphere((x * 1.1, 0, 0.53), 0.07, "peau")
    sphere((0, 0, 1.25), 0.2, "peau")
    sphere((0, 0.02, 1.33), 0.205, "cheveux", scale=(1, 1, 0.6))
    for x in (-0.07, 0.07):
        sphere((x, -0.18, 1.27), 0.025, "araignee")
    if capuche:
        cone((0, 0.03, 1.42), 0.25, 0, 0.45, capuche, verts=8)
    if casque:
        sphere((0, 0, 1.36), 0.23, "gris_acier", scale=(1, 1, 0.75))
        cyl((0, 0, 1.3), 0.25, 0.04, "gris_acier", verts=10)


def perso_eclaireur(rng):
    humain("vert_capuche", capuche="vert_capuche")
    # Arc dans le dos et carquois
    bpy.ops.mesh.primitive_torus_add(major_radius=0.45, minor_radius=0.025, location=(0.0, 0.25, 0.9),
                                     rotation=(0, math.radians(90), 0))
    finish(bpy.context.object, "bois_clair")
    cyl((-0.15, 0.25, 0.95), 0.08, 0.45, "cuir", verts=6, rot=(0, math.radians(-20), 0))


def perso_batisseur(rng):
    humain("terre", casque=True)
    cyl((0.35, -0.05, 0.75), 0.03, 0.6, "bois_clair", verts=6, rot=(math.radians(-30), 0, 0))
    cube((0.35, -0.2, 1.02), (0.12, 0.06, 0.06), "fer", rot_z=0)


def perso_artisan(rng):
    humain("bleu_tunique")
    cone((0, -0.12, 0.7), 0.26, 0.2, 0.5, "tablier", verts=8)
    cube((0.38, -0.05, 0.55), (0.04, 0.2, 0.04), "fer")  # tenaille
    cube((-0.38, -0.05, 0.6), (0.12, 0.03, 0.08), "bois_clair")  # rabot


def perso_garde(rng):
    humain("toile_rouge", casque=True)
    cyl((0.36, 0, 0.95), 0.025, 1.7, "bois_clair", verts=6)
    cone((0.36, 0, 1.9), 0.06, 0, 0.2, "gris_acier", verts=4)
    bpy.ops.mesh.primitive_cylinder_add(vertices=6, radius=0.3, depth=0.06, location=(-0.32, -0.12, 0.8),
                                        rotation=(math.radians(90), 0, 0))
    finish(bpy.context.object, "toile_rouge")
    sphere((-0.32, -0.17, 0.8), 0.07, "or")


def perso_intendant(rng):
    humain("tablier")
    cyl((-0.36, -0.1, 0.55), 0.17, 0.22, "fer", verts=8)  # marmite
    cyl((-0.36, -0.1, 0.67), 0.15, 0.02, "pain", verts=8)
    sphere((0.38, -0.05, 0.6), 0.1, "pomme")


# --- Créatures ---------------------------------------------------------------------------

def creature_loup(rng):
    sphere((0, 0, 0.55), 0.35, "loup", scale=(0.75, 1.6, 0.85))
    sphere((0, -0.6, 0.72), 0.22, "loup", scale=(0.9, 1.1, 0.9))
    cone((0, -0.85, 0.68), 0.1, 0.02, 0.3, "loup", verts=5, rot=(math.radians(90), 0, 0))
    for x in (-0.1, 0.1):
        cone((x, -0.55, 0.95), 0.07, 0, 0.18, "loup", verts=4)
        sphere((x, -0.78, 0.78), 0.035, "yeux")
    for (x, y) in [(-0.15, -0.35), (0.15, -0.35), (-0.15, 0.35), (0.15, 0.35)]:
        cyl((x, y, 0.22), 0.06, 0.44, "loup", verts=5)
    cone((0, 0.7, 0.6), 0.1, 0.02, 0.5, "loup", verts=5, rot=(math.radians(-60), 0, 0))
    rotate_all(math.radians(-55))  # de trois quarts, pour lire la silhouette


def creature_araignee(rng):
    sphere((0, 0.25, 0.45), 0.35, "araignee", scale=(1, 1.2, 0.85))
    sphere((0, -0.2, 0.4), 0.2, "araignee")
    for x in (-0.06, 0.06, -0.12, 0.12):
        sphere((x, -0.38, 0.45 + (0.05 if abs(x) < 0.1 else 0)), 0.035, "yeux_rouges")
    for side in (-1, 1):
        for i in range(4):
            ang = math.radians(-50 + i * 30)
            dx, dy = math.cos(ang) * side, math.sin(ang)
            cyl((side * 0.3 + dx * 0.15, dy * 0.25, 0.5), 0.03, 0.5, "araignee", verts=5,
                rot=(0, math.radians(60 * side), ang * side))
            cyl((side * 0.55 + dx * 0.25, dy * 0.4, 0.22), 0.025, 0.5, "araignee", verts=5,
                rot=(0, math.radians(-20 * side), ang * side))


def creature_sylvain(rng):
    cyl((0, 0, 0.6), 0.18, 1.2, "ecorce_morte", verts=6)
    jitter(bpy.context.object, 0.03, rng)
    for side in (-1, 1):
        cyl((side * 0.35, 0, 1.0), 0.06, 0.8, "ecorce_morte", verts=5, rot=(0, math.radians(50 * side), 0))
        cone((side * 0.65, 0, 1.3), 0.05, 0, 0.3, "ecorce_morte", verts=4, rot=(0, math.radians(30 * side), 0))
    for _ in range(3):
        c = cone((rng.uniform(-0.2, 0.2), rng.uniform(-0.1, 0.1), 1.35), 0.3, 0, 0.5, "feuillage_magique", verts=6)
        jitter(c, 0.05, rng)
    for x in (-0.07, 0.07):
        sphere((x, -0.17, 1.05), 0.04, "feuillage_magique")


def petit_humanoide(peau, oreilles=True):
    for x in (-0.09, 0.09):
        cyl((x, 0, 0.17), 0.06, 0.34, peau, verts=5)
    cone((0, 0, 0.5), 0.22, 0.16, 0.4, "cuir", verts=6)
    for x in (-0.22, 0.22):
        cyl((x, 0, 0.5), 0.045, 0.35, peau, verts=5)
    sphere((0, 0, 0.85), 0.2, peau, scale=(1.1, 1, 0.95))
    if oreilles:
        for side in (-1, 1):
            cone((side * 0.28, 0, 0.9), 0.07, 0, 0.3, peau, verts=4, rot=(0, math.radians(80 * side), 0))
    for x in (-0.07, 0.07):
        sphere((x, -0.17, 0.88), 0.035, "yeux")


def creature_gobelin(rng):
    petit_humanoide("gobelin")
    cone((0.25, -0.1, 0.42), 0.04, 0, 0.3, "gris_acier", verts=4, rot=(math.radians(-30), 0, 0))


def creature_kobold(rng):
    petit_humanoide("kobold", oreilles=False)
    cone((0, -0.18, 0.82), 0.09, 0.03, 0.2, "kobold", verts=5, rot=(math.radians(90), 0, 0))
    cone((0, 0.3, 0.2), 0.08, 0.01, 0.6, "kobold", verts=5, rot=(math.radians(-70), 0, 0))
    for side in (-1, 1):
        cone((side * 0.1, 0.05, 1.05), 0.04, 0, 0.18, "os" if False else "tablier", verts=4)
    cyl((-0.27, -0.05, 0.55), 0.025, 0.6, "bois_clair", verts=5, rot=(0, math.radians(-20), 0))
    cube((-0.37, -0.05, 0.85), (0.15, 0.03, 0.03), "fer")


def creature_troll(rng):
    for x in (-0.22, 0.22):
        cyl((x, 0, 0.35), 0.14, 0.7, "troll", verts=6)
    sphere((0, 0, 1.0), 0.5, "troll", scale=(1.1, 0.8, 0.9))
    jitter(bpy.context.object, 0.04, rng)
    sphere((0, -0.25, 1.4), 0.2, "troll")
    for x in (-0.07, 0.07):
        sphere((x, -0.42, 1.43), 0.035, "yeux")
    for side in (-1, 1):
        cyl((side * 0.6, -0.05, 0.85), 0.11, 0.8, "troll", verts=6, rot=(0, math.radians(15 * side), 0))
    cone((0.72, -0.2, 0.55), 0.18, 0.06, 0.9, "tronc", verts=6, rot=(math.radians(30), 0, 0))  # massue


# --- Chantiers restants -------------------------------------------------------------------

def pieux(rng):
    for i in range(5):
        x = -0.6 + i * 0.3
        cone((x, 0, 0.35), 0.07, 0, 0.9, "bois_clair", verts=5, rot=(math.radians(-35), 0, 0))
    cyl((0, 0.15, 0.1), 0.05, 1.4, "tronc", verts=6, rot=(0, math.radians(90), 0))


def fosse(rng):
    bpy.ops.mesh.primitive_cylinder_add(vertices=10, radius=0.7, depth=0.05, location=(0, 0, 0.01))
    o = bpy.context.object
    o.scale = (1.3, 0.6, 1)
    finish(o, "terre_sombre")
    for i in range(6):
        cone((-0.6 + i * 0.24, rng.uniform(-0.1, 0.1), 0.15), 0.04, 0, 0.35, "bois_clair", verts=4)
    for _ in range(6):
        ang = rng.uniform(0, math.tau)
        rock((math.cos(ang) * 0.95, math.sin(ang) * 0.45, 0.05), 0.09, "terre", rng)


def herse(rng):
    for x in (-0.6, 0.6):
        cube((x, 0, 0.7), (0.15, 0.15, 0.7), "roche")
    cube((0, 0, 1.4), (0.75, 0.15, 0.12), "roche_sombre")
    for i in range(5):
        cyl((-0.36 + i * 0.18, 0, 0.65), 0.025, 1.2, "fer", verts=5)
    for z in (0.3, 0.7, 1.05):
        cube((0, 0, z), (0.45, 0.02, 0.025), "fer")


def mur_de_pierre(rng):
    for row in range(4):
        for i in range(5):
            x = -0.8 + i * 0.4 + (0.2 if row % 2 else 0)
            if abs(x) > 0.9:
                continue
            c = cube((x, 0, 0.12 + row * 0.24), (0.19, 0.18, 0.11), rng.choice(["roche", "roche_sombre"]))
            jitter(c, 0.015, rng)
    for x in (-0.75, -0.25, 0.25, 0.75):
        cube((x, 0, 1.06), (0.12, 0.18, 0.1), "roche")


def etabli(rng):
    cube((0, 0, 0.55), (0.6, 0.3, 0.05), "bois_clair")
    for x in (-0.5, 0.5):
        for y in (-0.22, 0.22):
            cyl((x, y, 0.27), 0.04, 0.55, "tronc", verts=5)
    cube((-0.2, 0, 0.65), (0.2, 0.05, 0.04), "bois_clair")
    cube((0.3, -0.05, 0.63), (0.05, 0.12, 0.03), "fer")
    cyl((0.3, 0.12, 0.63), 0.025, 0.2, "tronc", verts=5, rot=(math.radians(90), 0, 0))


def cuisine(rng):
    for a in range(8):
        ang = a / 8 * math.tau
        rock((0.35 * math.cos(ang), 0.35 * math.sin(ang), 0.06), 0.08, "roche", rng)
    cone((0, 0, 0.12), 0.15, 0, 0.25, "feu", verts=5)
    for x in (-0.45, 0.45):
        cyl((x, 0, 0.45), 0.03, 0.9, "tronc", verts=5)
    cyl((0, 0, 0.88), 0.025, 1.0, "tronc", verts=5, rot=(0, math.radians(90), 0))
    cyl((0, 0, 0.48), 0.22, 0.3, "araignee", verts=10)


# --- Icônes manquantes --------------------------------------------------------------------

def icone_planche(rng):
    for i, z in enumerate((0.05, 0.16, 0.27)):
        cube((0.03 * i, 0, z), (0.6, 0.16, 0.05), "bois_clair", rot_z=0.15 * i)


def icone_corde(rng):
    for i in range(3):
        bpy.ops.mesh.primitive_torus_add(major_radius=0.32 - i * 0.02, minor_radius=0.05,
                                         location=(0, 0, 0.05 + i * 0.08))
        finish(bpy.context.object, "toile")


def icone_tissu(rng):
    for i, c in enumerate(("toile", "toile_rouge")):
        cube((0.05 * i, 0.05 * i, 0.05 + i * 0.1), (0.4, 0.3, 0.05), c, rot_z=0.2 * i)
    cyl((0.0, 0.0, 0.3), 0.1, 0.4, "toile", verts=8, rot=(0, math.radians(90), 0.3))


def icone_ration(rng):
    cube((0, 0, 0.12), (0.35, 0.25, 0.12), "tablier")
    cube((0, 0, 0.12), (0.36, 0.04, 0.125), "cuir")
    cube((0, 0, 0.12), (0.04, 0.26, 0.125), "cuir")


# --- Ressources et crafts ----------------------------------------------------------------

def icone_herbes(rng):
    for i in range(7):
        a = i / 7 * math.tau
        cone((0.12 * math.cos(a), 0.12 * math.sin(a), 0.25), 0.07, 0, 0.55, "herbes", verts=4,
             rot=(0.35 * math.sin(a), 0.35 * math.cos(a), 0))
    cyl((0, 0, 0.12), 0.11, 0.06, "toile", verts=8)


def icone_champignons(rng):
    for (x, y, h, r) in [(-0.15, 0, 0.3, 0.2), (0.2, 0.05, 0.22, 0.15)]:
        cyl((x, y, h / 2), 0.06, h, "champignon", verts=8)
        sphere((x, y, h), r, "chapeau", scale=(1, 1, 0.5))


def icone_resine(rng):
    for (x, z, r) in [(0, 0.2, 0.22), (0.18, 0.12, 0.13), (-0.16, 0.1, 0.11)]:
        sphere((x, 0, z), r, "resine", scale=(1, 1, 1.25))


def icone_charbon(rng):
    for _ in range(5):
        rock((rng.uniform(-0.25, 0.25), rng.uniform(-0.1, 0.1), 0.12), rng.uniform(0.12, 0.2), "charbon", rng)


def icone_argile(rng):
    sphere((0, 0, 0.18), 0.32, "argile", scale=(1.2, 1, 0.6))
    sphere((0.25, -0.1, 0.12), 0.15, "argile", scale=(1, 1, 0.7))


def icone_lingot(rng):
    bpy.ops.mesh.primitive_cube_add(location=(0, 0, 0.12))
    o = bpy.context.object
    o.scale = (0.4, 0.2, 0.11)
    for v in o.data.vertices:
        if v.co.z > 0:
            v.co.x *= 0.8
            v.co.y *= 0.75
    finish(o, "gris_acier")


def icone_brique(rng):
    for (x, z) in [(-0.2, 0.1), (0.2, 0.1), (0, 0.3)]:
        cube((x, 0, z), (0.19, 0.12, 0.09), "brique")


def icone_tisane(rng):
    cyl((0, 0, 0.2), 0.2, 0.4, "argile", verts=10)
    cyl((0, 0, 0.41), 0.17, 0.02, "herbes", verts=10)
    bpy.ops.mesh.primitive_torus_add(major_radius=0.1, minor_radius=0.03, location=(0.24, 0, 0.22),
                                     rotation=(math.radians(90), 0, 0))
    finish(bpy.context.object, "argile")


def icone_remede(rng):
    sphere((0, 0, 0.25), 0.25, "verre")
    sphere((0, 0, 0.22), 0.2, "potion")
    cyl((0, 0, 0.55), 0.07, 0.2, "verre", verts=8)
    cyl((0, 0, 0.68), 0.08, 0.06, "cuir", verts=8)


def icone_torche(rng):
    cyl((0, 0, 0.3), 0.05, 0.6, "tronc", verts=6, rot=(0, math.radians(25), 0))
    cyl((0.13, 0, 0.58), 0.09, 0.14, "toile", verts=6, rot=(0, math.radians(25), 0))
    cone((0.17, 0, 0.72), 0.1, 0, 0.25, "feu", verts=5)


def forge(rng):
    cube((0, 0, 0.35), (0.45, 0.35, 0.35), "roche_sombre")
    cube((0, -0.36, 0.25), (0.22, 0.02, 0.15), "feu")
    cyl((0.3, 0.2, 0.95), 0.1, 0.6, "roche", verts=6)
    cube((-0.75, 0, 0.3), (0.15, 0.1, 0.06), "gris_acier")
    cyl((-0.75, 0, 0.12), 0.08, 0.24, "tronc", verts=6)


def four(rng):
    sphere((0, 0, 0.2), 0.55, "brique", scale=(1, 1, 0.9))
    cube((0, -0.5, 0.2), (0.18, 0.08, 0.14), "charbon")
    cone((0, -0.5, 0.12), 0.08, 0, 0.15, "feu", verts=5)
    cyl((0.2, 0.2, 0.7), 0.07, 0.3, "roche", verts=6)


def apothicairerie(rng):
    cube((0, 0, 0.45), (0.5, 0.25, 0.04), "bois_clair")
    for x in (-0.42, 0.42):
        cyl((x, 0, 0.22), 0.04, 0.45, "tronc", verts=5)
    for i, c in enumerate(("potion", "herbes", "verre", "resine")):
        sphere((-0.3 + i * 0.2, 0, 0.58), 0.08, c, scale=(1, 1, 1.3))
    cube((0, 0.2, 0.85), (0.5, 0.03, 0.4), "tronc")
    for x in (-0.3, 0, 0.3):
        cone((x, 0.15, 0.95), 0.05, 0, 0.2, "herbes", verts=4)


def mur_de_briques(rng):
    for row in range(5):
        for i in range(6):
            x = -0.85 + i * 0.34 + (0.17 if row % 2 else 0)
            if abs(x) > 0.95:
                continue
            c = cube((x, 0, 0.09 + row * 0.18), (0.16, 0.16, 0.08), rng.choice(["brique", "brique", "argile"]))
            jitter(c, 0.01, rng)


# --- Camp, repas et équipement ------------------------------------------------------------

def tonneau_de_pluie(rng):
    cyl((0, 0, 0.35), 0.35, 0.7, "tronc", verts=12)
    for z in (0.12, 0.58):
        cyl((0, 0, z), 0.37, 0.06, "fer", verts=12)
    cyl((0, 0, 0.71), 0.31, 0.02, "eau", verts=12)
    cube((0.45, 0, 0.9), (0.04, 0.3, 0.02), "bois_clair", rot_z=0.0)
    cyl((0.45, 0, 0.45), 0.03, 0.9, "tronc", verts=5)


def fumoir(rng):
    cube((0, 0, 0.45), (0.35, 0.35, 0.45), "bois_clair")
    cone((0, 0, 1.05), 0.55, 0, 0.35, "tronc", verts=4, rot=(0, 0, math.radians(45)))
    cube((0, -0.36, 0.25), (0.15, 0.02, 0.15), "feu")
    for i in range(3):
        sphere((0.1 * i - 0.1, 0.1, 1.35 + i * 0.15), 0.08 + 0.03 * i, "roche", scale=(1, 1, 0.8))


def dortoir(rng):
    for x in (-0.55, 0.55):
        cone((x, 0, 0.35), 0.5, 0, 0.7, "toile", verts=4, rot=(0, 0, math.radians(45)))
    cube((0, 0, 0.05), (1.0, 0.45, 0.05), "terre")
    cube((0, -0.55, 0.12), (0.25, 0.08, 0.05), "toile_rouge")


def icone_pain(rng):
    sphere((0, 0, 0.15), 0.32, "pain", scale=(1.4, 0.9, 0.6))
    for x in (-0.2, 0, 0.2):
        cube((x, 0, 0.32), (0.03, 0.2, 0.01), "tablier", rot_z=0.4)


def icone_bouillon(rng):
    cyl((0, 0, 0.15), 0.35, 0.3, "argile", verts=12)
    cyl((0, 0, 0.31), 0.31, 0.02, "herbes", verts=12)


def icone_plat_mijote(rng):
    cyl((0, 0, 0.18), 0.35, 0.36, "araignee", verts=10)
    cyl((0, 0, 0.37), 0.31, 0.02, "pain", verts=10)
    for (x, y) in [(-0.1, 0.05), (0.12, -0.05)]:
        sphere((x, y, 0.4), 0.08, "chapeau", scale=(1, 1, 0.5))


def icone_tourte(rng):
    cyl((0, 0, 0.1), 0.4, 0.2, "pain", verts=12)
    sphere((0, 0, 0.2), 0.38, "pain", scale=(1, 1, 0.35))
    for a in range(5):
        ang = a / 5 * math.tau
        cube((0.18 * math.cos(ang), 0.18 * math.sin(ang), 0.33), (0.08, 0.02, 0.01), "tablier", rot_z=ang)


def icone_sac_de_cuir(rng):
    sphere((0, 0, 0.3), 0.35, "cuir", scale=(1, 0.8, 1))
    cyl((0, 0, 0.62), 0.12, 0.1, "cuir", verts=8)
    bpy.ops.mesh.primitive_torus_add(major_radius=0.2, minor_radius=0.03, location=(0, 0, 0.72),
                                     rotation=(math.radians(90), 0, 0))
    finish(bpy.context.object, "tronc")


def icone_bottes_de_marche(rng):
    for x in (-0.2, 0.2):
        cyl((x, 0, 0.3), 0.12, 0.5, "cuir", verts=8)
        cube((x, -0.1, 0.06), (0.12, 0.22, 0.06), "cuir")


def icone_cape_de_veilleur(rng):
    cone((0, 0, 0.4), 0.45, 0.12, 0.8, "bleu_tunique", verts=8)
    sphere((0, 0, 0.82), 0.08, "or")


def icone_lame_ouvragee(rng):
    cube((0, 0, 0.55), (0.05, 0.015, 0.4), "gris_acier")
    cube((0, 0, 0.13), (0.18, 0.04, 0.03), "or")
    cyl((0, 0, 0.02), 0.03, 0.2, "cuir", verts=6)


# --- Programme ----------------------------------------------------------------------

ASSETS = [
    # (dossier, nom, fonction, ortho_scale, inclinaison, hauteur visée)
    # Tuiles : cadrées au ras du socle 2 × 2 pour se raccorder dans la grille.
    ("tuiles", "foret", tuile_foret, 2.1, 15, 0.25),
    ("tuiles", "foret_2", tuile_foret_clairsemee, 2.1, 15, 0.15),
    ("tuiles", "foret_3", tuile_foret_clairsemee, 2.1, 15, 0.15),
    ("tuiles", "mine", tuile_mine, 2.1, 15, 0.1),
    ("tuiles", "mine_2", tuile_mine_variante, 2.1, 15, 0.1),
    ("tuiles", "mine_3", tuile_mine_variante, 2.1, 15, 0.1),
    ("tuiles", "camp", tuile_camp, 2.1, 15, 0.1),
    ("tuiles", "gisement_mine", tuile_gisement_mine, 2.1, 15, 0.15),
    ("tuiles", "gisement_foret", tuile_gisement_foret, 2.1, 15, 0.35),
    # Bâtiments : vue plus de côté pour lire la silhouette.
    ("batiments", "palissade", palissade, 2.2, 60, 0.5),
    ("batiments", "tour_de_guet", tour_de_guet, 3.0, 60, 1.25),
    ("batiments", "puits", puits, 2.0, 55, 0.65),
    ("icones", "bois", icone_bois, 1.5, 50, 0.3),
    ("icones", "pierre", icone_pierre, 1.3, 50, 0.2),
    ("icones", "fer", icone_fer, 1.2, 55, 0.2),
    ("icones", "eau", icone_eau, 1.2, 45, 0.3),
    ("icones", "vivres", icone_vivres, 1.3, 50, 0.2),
    ("icones", "minerai_rare", icone_minerai_rare, 1.0, 45, 0.3),
    ("icones", "bois_de_coeur", icone_bois_de_coeur, 1.5, 50, 0.3),
    ("icones", "planche", icone_planche, 1.4, 55, 0.15),
    ("icones", "corde", icone_corde, 1.0, 50, 0.15),
    ("icones", "tissu", icone_tissu, 1.2, 50, 0.2),
    ("icones", "ration", icone_ration, 1.1, 50, 0.12),
    ("batiments", "pieux", pieux, 2.0, 55, 0.35),
    ("batiments", "fosse", fosse, 2.4, 45, 0.1),
    ("batiments", "herse", herse, 2.0, 70, 0.75),
    ("batiments", "mur_de_pierre", mur_de_pierre, 2.1, 65, 0.55),
    ("batiments", "etabli", etabli, 1.7, 55, 0.4),
    ("batiments", "cuisine", cuisine, 1.6, 55, 0.45),
    ("batiments", "forge", forge, 2.0, 55, 0.45),
    ("batiments", "four", four, 1.8, 55, 0.35),
    ("batiments", "apothicairerie", apothicairerie, 1.8, 55, 0.5),
    ("batiments", "mur_de_briques", mur_de_briques, 2.1, 65, 0.45),
    ("icones", "herbes", icone_herbes, 1.1, 50, 0.25),
    ("icones", "champignons", icone_champignons, 1.0, 50, 0.2),
    ("icones", "resine", icone_resine, 0.9, 50, 0.2),
    ("icones", "charbon", icone_charbon, 1.0, 50, 0.1),
    ("icones", "argile", icone_argile, 1.1, 50, 0.15),
    ("icones", "lingot", icone_lingot, 1.0, 55, 0.12),
    ("icones", "brique", icone_brique, 1.0, 55, 0.2),
    ("icones", "tisane", icone_tisane, 0.9, 45, 0.22),
    ("icones", "remede", icone_remede, 1.0, 40, 0.38),
    ("icones", "torche", icone_torche, 1.0, 45, 0.4),
    ("batiments", "tonneau_de_pluie", tonneau_de_pluie, 1.6, 55, 0.45),
    ("batiments", "fumoir", fumoir, 2.0, 55, 0.7),
    ("batiments", "dortoir", dortoir, 2.3, 55, 0.3),
    ("icones", "pain", icone_pain, 1.0, 50, 0.15),
    ("icones", "bouillon", icone_bouillon, 1.0, 50, 0.15),
    ("icones", "plat_mijote", icone_plat_mijote, 1.0, 50, 0.2),
    ("icones", "tourte", icone_tourte, 1.0, 50, 0.15),
    ("icones", "sac_de_cuir", icone_sac_de_cuir, 1.0, 45, 0.35),
    ("icones", "bottes_de_marche", icone_bottes_de_marche, 1.0, 45, 0.25),
    ("icones", "cape_de_veilleur", icone_cape_de_veilleur, 1.1, 40, 0.4),
    ("icones", "lame_ouvragee", icone_lame_ouvragee, 1.1, 35, 0.45),
    # Personnages et créatures : vue de trois quarts face
    ("roles", "eclaireur", perso_eclaireur, 2.1, 70, 0.95),
    ("roles", "batisseur", perso_batisseur, 2.1, 70, 0.95),
    ("roles", "artisan", perso_artisan, 2.1, 70, 0.9),
    ("roles", "garde", perso_garde, 2.3, 70, 1.0),
    ("roles", "intendant", perso_intendant, 2.1, 70, 0.9),
    ("creatures", "loup_sinistre", creature_loup, 2.1, 60, 0.55),
    ("creatures", "araignee_geante", creature_araignee, 2.0, 55, 0.4),
    ("creatures", "sylvain_corrompu", creature_sylvain, 2.2, 70, 0.9),
    ("creatures", "gobelin", creature_gobelin, 1.5, 70, 0.55),
    ("creatures", "kobold", creature_kobold, 1.5, 70, 0.55),
    ("creatures", "troll_des_cavernes", creature_troll, 2.4, 70, 0.95),
]


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    out = os.path.abspath(argv[0] if argv else "rendus")
    size = int(argv[1]) if len(argv) > 1 else 256
    only = set(argv[2].split(",")) if len(argv) > 2 else None  # noms à générer, sinon tout
    for folder, name, build, scale, tilt, target in ASSETS:
        if only and name not in only:
            continue
        reset_scene(size)
        _materials.clear()
        build(random.Random(name))  # graine fixe : même asset à chaque génération
        camera(scale, tilt, target)
        path = os.path.join(out, folder, name + ".png")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        bpy.context.scene.render.filepath = path
        bpy.ops.render.render(write_still=True)
        print("Rendu :", path)


main()

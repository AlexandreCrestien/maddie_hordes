"""Maddie : génération procédurale des assets 2D (tuiles, bâtiments, icônes) avec Blender.

Style : low-poly à facettes, vue de dessus légèrement inclinée, palette chaude de fin de jour.
Chaque asset est modélisé par une fonction, puis rendu en PNG transparent.

Lancer (Blender 4.x) :
    blender --background --factory-startup --python assets-src/blender/generer_assets.py -- <dossier_sortie> [taille]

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
    if name in ("cristal", "feu", "feuillage_magique"):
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
]


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    out = os.path.abspath(argv[0] if argv else "rendus")
    size = int(argv[1]) if len(argv) > 1 else 256
    for folder, name, build, scale, tilt, target in ASSETS:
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

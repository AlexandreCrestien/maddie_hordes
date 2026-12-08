#!/usr/bin/env node
// Maddie : partie accélérée jouée par des bots.
//
// Chaque bot est un joueur : il appelle les mêmes fonctions serveur que le client (action_*),
// connecté comme le ferait PostgREST (rôle authenticated + auth.uid()), donc avec la RLS et
// toutes les règles du serveur. Le temps est accéléré avec la colonne day_length des expéditions
// (prévue pour ça) : une journée dure quelques secondes, et une boucle joue le rôle de Supabase Cron
// en appelant resolve_due_nights() plusieurs fois par seconde.
//
// Base locale uniquement (voir preparer_base.sh). Usage :
//   node simulation.mjs --zone foret --parties 3 --jour-ms 2000
// Options : --zone foret|mine|les-deux  --joueurs 15  --jours 30  --jour-ms 2000  --parties 1
//           --afk 1 (joueurs qui ne jouent jamais)  --erreur 0.02 (risque d'oublier de rentrer)
//           --jeu soude|desuni|mixte|tous (équipe organisée, chacun pour soi, moitié-moitié, ou les trois)
//           --retraite (les bots votent la retraite quand l'attaque devient intenable)
//           --equilibrage thirst_death_days=3,tile_searches=5 (valeurs de la table balance, base locale)
//           --depart eau=15,vivres=15 (réserve du camp au départ ; défaut : 6 bois, 6 eau, 6 vivres)
//           --sortie rapports
import fs from 'node:fs';
import path from 'node:path';
import pg from 'pg';

// ---------------------------------------------------------------- options

// "eau=20,vivres=10" -> { eau: 20, vivres: 10 }
function parsePairs(txt) {
  return Object.fromEntries(txt.split(',').map((p) => {
    const [k, v] = p.split('=');
    if (!k || v === undefined || Number.isNaN(Number(v))) throw new Error(`Valeur invalide : ${p}`);
    return [k.trim(), Number(v)];
  }));
}

function parseArgs(argv) {
  const o = {
    zone: 'foret', joueurs: 15, jours: 30, jourMs: 2000, parties: 1, afk: 1, erreur: 0.02,
    retraite: false, jeu: 'soude', sortie: 'rapports', equilibrage: {}, depart: { bois: 6, eau: 6, vivres: 6 },
    db: process.env.SIM_DB || 'postgresql://postgres:postgres@localhost:5432/maddie_sim',
  };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    const next = () => argv[++i];
    switch (a) {
      case '--zone': o.zone = next(); break;
      case '--joueurs': o.joueurs = Number(next()); break;
      case '--jours': o.jours = Number(next()); break;
      case '--jour-ms': o.jourMs = Number(next()); break;
      case '--parties': o.parties = Number(next()); break;
      case '--afk': o.afk = Number(next()); break;
      case '--erreur': o.erreur = Number(next()); break;
      case '--retraite': o.retraite = true; break;
      case '--jeu': o.jeu = next(); break;
      case '--sortie': o.sortie = next(); break;
      case '--db': o.db = next(); break;
      case '--equilibrage': Object.assign(o.equilibrage, parsePairs(next())); break;
      case '--depart': Object.assign(o.depart, parsePairs(next())); break;
      default: throw new Error(`Option inconnue : ${a}`);
    }
  }
  if (!/@(localhost|127\.0\.0\.1)[:/]/.test(o.db)) {
    throw new Error(`Refusé : ${o.db} n'est pas une base locale. La simulation ne touche jamais la base en ligne.`);
  }
  if (!['soude', 'desuni', 'mixte', 'tous'].includes(o.jeu)) throw new Error('--jeu : soude, desuni, mixte ou tous');
  if (o.joueurs < 1 || o.joueurs > 20) throw new Error('--joueurs : de 1 à 20');
  if (o.jours < 1 || o.jours > 30) throw new Error('--jours : de 1 à 30');
  return o;
}

const OPTS = parseArgs(process.argv);
const pool = new pg.Pool({ connectionString: OPTS.db, max: 40 });

// ---------------------------------------------------------------- accès base

const admin = async (sql, params = []) => (await pool.query(sql, params)).rows;

// Comme PostgREST : une transaction par appel, rôle authenticated, identité dans les claims.
async function asPlayer(uid, sql, params = []) {
  const c = await pool.connect();
  try {
    await c.query('begin');
    await c.query('set local role authenticated');
    await c.query(
      `select set_config('request.jwt.claim.sub', $1, true),
              set_config('request.jwt.claims', json_build_object('sub', $1::text, 'role', 'authenticated')::text, true)`,
      [uid]);
    const r = await c.query(sql, params);
    await c.query('commit');
    return r.rows;
  } catch (e) {
    await c.query('rollback').catch(() => {});
    throw e;
  } finally {
    c.release();
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const rand = (n) => Math.floor(Math.random() * n);
const shuffle = (a) => { for (let i = a.length - 1; i > 0; i--) { const j = rand(i + 1); [a[i], a[j]] = [a[j], a[i]]; } return a; };

// ---------------------------------------------------------------- stratégie

const ROLES = ['eclaireur', 'batisseur', 'artisan', 'garde', 'intendant'];
const ROLE_ORDER = ['garde', 'batisseur', 'eclaireur', 'intendant', 'artisan', 'garde', 'batisseur', 'eclaireur',
  'intendant', 'garde', 'eclaireur', 'batisseur', 'artisan', 'garde', 'eclaireur', 'intendant', 'batisseur',
  'garde', 'eclaireur', 'artisan'];
const NAMES = ['Aubin', 'Bertille', 'Corentin', 'Daphne', 'Elouan', 'Fanchon', 'Gaspard', 'Hermine', 'Isaure',
  'Josselin', 'Katell', 'Lothaire', 'Maelle', 'Norbert', 'Oriane', 'Perrine', 'Quentin', 'Roseline', 'Sixtine', 'Tanguy'];

// Ordre dans lequel les bâtisseurs lancent les chantiers (on saute ceux qu'on ne peut pas payer).
const CHANTIERS = ['pieux', 'palissade', 'puits', 'cuisine', 'etabli', 'fosse', 'herse', 'mur_de_pierre', 'forge',
  'four', 'mur_de_briques', 'tonneau_de_pluie', 'tour_de_guet', 'apothicairerie', 'fumoir', 'dortoir'];

const RAYON = 4;
const BOISSONS = ['tisane', 'bouillon', 'eau'];
const REPAS = ['tourte', 'plat_mijote', 'ration', 'pain', 'vivres'];
const REPAS_ACTION = { ration: 'action_manger', vivres: 'action_manger', eau: 'action_boire' };

const dist = (x, y) => Math.abs(x) + Math.abs(y);
const qty = (obj, k) => (obj && obj[k]) || 0;

class Bot {
  constructor(game, uid, pseudo, role, profil) {
    Object.assign(this, { game, uid, pseudo, role, profil });
    this.prises = 0;
    this.priseJour = 0;
  }

  async rpc(fn, ...args) {
    const ph = args.map((_, i) => `$${i + 2}`);
    const sql = `select public.${fn}($1${ph.length ? ', ' + ph.join(', ') : ''})::text as r`;
    try {
      const rows = await asPlayer(this.uid, sql, [this.game.expId, ...args]);
      this.game.stats.actions++;
      return { ok: true, r: rows[0].r ? JSON.parse(rows[0].r) : null };
    } catch (e) {
      const key = `${fn} : ${e.message}`;
      this.game.stats.refus[key] = (this.game.stats.refus[key] || 0) + 1;
      return { ok: false, err: e.message };
    }
  }

  // Ce que le joueur voit sur son écran (lecture soumise à la RLS).
  async state() {
    const [row] = await asPlayer(this.uid, `
      select json_build_object(
        'exp', (select row_to_json(e) from public.expeditions e where id = $1),
        'me', (select row_to_json(m) from public.expedition_members m where expedition_id = $1 and player_id = auth.uid()),
        'stock', (select coalesce(json_object_agg(resource, quantity) filter (where quantity > 0), '{}') from public.camp_stock where expedition_id = $1),
        'bag', (select coalesce(json_object_agg(resource, quantity) filter (where quantity > 0), '{}') from public.inventory where expedition_id = $1 and player_id = auth.uid()),
        'built', (select coalesce(json_object_agg(code, json_build_object('progress', progress, 'built', built)), '{}') from public.buildings where expedition_id = $1),
        'tiles', (select coalesce(json_object_agg(x || ',' || y, searches_left), '{}') from public.tiles where expedition_id = $1),
        'alive', (select count(*) from public.expedition_members where expedition_id = $1 and alive),
        'dead', (select count(*) from public.journal where expedition_id = $1 and kind = 'mort'),
        'guards', (select count(*) from public.expedition_members where expedition_id = $1 and alive and on_guard)
      ) as s`, [this.game.expId]);
    return row.s;
  }

  get playing() { return this.profil !== 'afk'; }

  bagCount(s) { return Object.values(s.bag).reduce((a, b) => a + b, 0); }

  freeMovesTotal() { return this.role === 'eclaireur' ? 2 : 0; }

  async prendre(res, s) {
    if (this.priseJour !== s.exp.day) { this.priseJour = s.exp.day; this.prises = 0; }
    if (this.prises >= 2 || qty(s.stock, res) < 1) return false;
    const r = await this.rpc('action_prendre', res, 1);
    if (r.ok) this.prises++;
    return r.ok;
  }

  async consommer(item) {
    const fn = REPAS_ACTION[item];
    if (fn) return (await this.rpc(fn)).ok;
    return (await this.rpc('action_utiliser', item)).ok;
  }

  // Boire puis manger : d'abord le sac, sinon la réserve (si au camp).
  async nourrir() {
    let s = await this.state();
    if (!s.me.alive) return;
    const atCamp = s.me.pos_x === 0 && s.me.pos_y === 0;
    if (!s.me.drank_today) {
      let item = BOISSONS.find((b) => qty(s.bag, b) > 0);
      if (!item && atCamp) {
        item = BOISSONS.find((b) => qty(s.stock, b) > 0);
        if (item && !(await this.prendre(item, s))) item = null;
      }
      if (item && (await this.consommer(item))) this.game.stats.boissons++;
      s = await this.state();
    }
    if (!s.me.ate_today) {
      let item = REPAS.find((b) => qty(s.bag, b) > 0);
      if (!item && atCamp) {
        item = REPAS.find((b) => qty(s.stock, b) > 0);
        if (item && !(await this.prendre(item, s))) item = null;
      }
      if (item && (await this.consommer(item))) this.game.stats.repas++;
    }
  }

  async deposerTout() {
    const s = await this.state();
    for (const [res, n] of Object.entries(s.bag)) {
      if (n <= 0) continue;
      // Chacun pour soi : on garde à boire et à manger, et on ne dépose le reste qu'une fois sur quatre.
      if (this.egoiste && (BOISSONS.includes(res) || REPAS.includes(res) || Math.random() > 0.25)) continue;
      await this.rpc('action_deposer', res, n);
    }
  }

  get egoiste() { return this.profil === 'egoiste'; }

  // Corvées d'eau à la source tant que la réserve n'a pas de quoi faire boire tout le monde demain.
  async puiser(maxPa) {
    for (let n = 0; n < maxPa; n++) {
      const s = await this.state();
      if (s.me.action_points < 1) break;
      if (qty(s.stock, 'eau') >= Number(s.alive) + 4) break;
      if (!(await this.rpc('action_puiser')).ok) break;
    }
  }

  chantierPossible(s) {
    for (const code of CHANTIERS) {
      const t = this.game.types[code];
      const b = s.built[code];
      if (b && b.built) continue;
      if (b) return code; // déjà lancé : il reste de l'avancement
      if (this.role !== 'batisseur' && this.game.balance.launch_requires_builder) continue;
      if (t.requires && !(s.built[t.requires] && s.built[t.requires].built)) continue;
      if (Object.entries(t.cost).every(([r, n]) => qty(s.stock, r) >= n)) return code;
    }
    return null;
  }

  async construire(maxPa) {
    let spent = 0;
    for (let guard = 0; guard < 10 && spent < maxPa; guard++) {
      const s = await this.state();
      const pa = Math.min(s.me.action_points, maxPa - spent);
      if (pa <= 0) break;
      const code = this.chantierPossible(s);
      if (!code) break;
      const r = await this.rpc('action_chantier', code, pa);
      if (!r.ok) break;
      spent += s.me.action_points - r.r.pa;
      if (r.r.termine) this.game.event(s.exp.day, `${this.pseudo} termine le chantier ${this.game.types[code].nom}`);
    }
  }

  // Fabrications de l'artisan (gratuites pour lui) : matériaux d'abord, défense ensuite.
  async fabriquer() {
    for (let n = 0; n < 25; n++) {
      const s = await this.state();
      const st = s.stock;
      const built = (c) => s.built[c] && s.built[c].built;
      const choix = [
        ['lingot', built('forge') && qty(st, 'fer') >= 2 && qty(st, 'charbon') >= 1 && qty(st, 'lingot') < 3],
        ['brique', built('four') && qty(st, 'argile') >= 2 && qty(st, 'charbon') >= 1 && !built('mur_de_briques') && qty(st, 'brique') < 6],
        ['planche', built('etabli') && qty(st, 'bois') >= 2 && qty(st, 'planche') < 6],
        ['corde', built('etabli') && qty(st, 'tissu') >= 2 && qty(st, 'corde') < 2],
        ['lames_de_rempart', built('forge') && qty(st, 'lingot') >= 2 && qty(st, 'planche') >= 1],
        ['chausse_trapes', built('forge') && qty(st, 'lingot') >= 1 && qty(st, 'bois') >= 1],
        ['piege', built('etabli') && qty(st, 'fer') >= 1 && qty(st, 'planche') >= 1
          && ((built('herse') && built('mur_de_pierre')) || qty(st, 'fer') >= 4)],
        ['pieux_affutes', built('etabli') && qty(st, 'planche') >= 3 && qty(st, 'resine') >= 1],
        ['eboulis', built('etabli') && qty(st, 'pierre') >= (built('puits') && built('cuisine') ? 2 : 5)],
        ['pot_de_poix', built('four') && qty(st, 'resine') >= 2 && qty(st, 'charbon') >= 1],
      ].find(([, ok]) => ok);
      if (!choix) break;
      const r = await this.rpc('action_fabriquer', choix[0]);
      if (!r.ok) break;
      if (r.r.produit === 'defense') this.game.event(s.exp.day, `${this.pseudo} fabrique ${choix[0]} (+${r.r.quantite} défense)`);
    }
  }

  // Cuisine de l'intendant : au plus maxPa fabrications (1 PA chacune).
  async cuisiner(maxPa) {
    for (let n = 0; n < maxPa; n++) {
      const s = await this.state();
      if (s.me.action_points < 1) break;
      const st = s.stock;
      const cuisine = s.built.cuisine && s.built.cuisine.built;
      const choix = [
        ['tisane', cuisine && qty(st, 'eau') >= 1 && qty(st, 'herbes') >= 1],
        ['ration', cuisine && qty(st, 'vivres') >= 1],
        ['soupe_champignons', cuisine && qty(st, 'champignons') >= 2 && qty(st, 'eau') >= 3],
      ].find(([, ok]) => ok);
      if (!choix) break;
      if (!(await this.rpc('action_fabriquer', choix[0])).ok) break;
    }
  }

  // Un pas vers (tx, ty), d'abord en x.
  async pas(s, tx, ty) {
    const dx = Math.sign(tx - s.me.pos_x);
    const dy = dx === 0 ? Math.sign(ty - s.me.pos_y) : 0;
    const r = await this.rpc('action_deplacer', dx, dy);
    if (r.ok) { s.me.pos_x = r.r.x; s.me.pos_y = r.r.y; s.me.action_points = r.r.pa; }
    return r.ok;
  }

  async marcher(tx, ty) {
    let s = await this.state();
    while (s.me.pos_x !== tx || s.me.pos_y !== ty) {
      if (!(await this.pas(s, tx, ty))) return false;
      s = await this.state();
    }
    return true;
  }

  // Coût en PA d'un trajet de n cases, avec les déplacements gratuits restants.
  coutTrajet(n, gratuits) { return Math.max(0, n - gratuits); }

  // Sortie de fouille : enchaîne les cases rentables, puis rentre au camp.
  async sortir() {
    let s = await this.state();
    const oublie = this.profil === 'etourdi' && Math.random() < OPTS.erreur;
    for (let trip = 0; trip < 8; trip++) {
      const pa = s.me.action_points;
      const gratuits = Math.max(0, this.freeMovesTotal() - s.me.free_moves_used);
      const place = 5 - this.bagCount(s);
      if (place <= 0) break;
      let best = null;
      for (let x = -RAYON; x <= RAYON; x++) {
        for (let y = -RAYON; y <= RAYON; y++) {
          if (x === 0 && y === 0) continue;
          const key = `${x},${y}`;
          const left = (s.tiles[key] ?? this.game.balance.tile_searches) - (this.game.reserve.get(key) || 0);
          if (left <= 0) continue;
          const aller = dist(x - s.me.pos_x, y - s.me.pos_y);
          const coutMarche = this.coutTrajet(aller + dist(x, y), gratuits);
          const n = Math.min(left, place, pa - coutMarche);
          if (n < 1) continue;
          const score = n * 10 - aller - Math.random();
          if (!best || score > best.score) best = { x, y, n, score, key };
        }
      }
      if (!best) break;
      this.game.reserve.set(best.key, (this.game.reserve.get(best.key) || 0) + best.n);
      if (!(await this.marcher(best.x, best.y))) {
        this.game.reserve.set(best.key, Math.max(0, (this.game.reserve.get(best.key) || 0) - best.n));
        break;
      }
      for (let i = 0; i < best.n; i++) {
        const r = await this.rpc('action_fouiller');
        if (!r.ok) break;
        this.game.stats.fouilles++;
        if (r.r.trouve) this.game.stats.trouve[r.r.trouve] = (this.game.stats.trouve[r.r.trouve] || 0) + 1;
      }
      // La case est à jour dans la base : on libère la réservation faite pour les autres bots.
      this.game.reserve.set(best.key, Math.max(0, (this.game.reserve.get(best.key) || 0) - best.n));
      s = await this.state();
    }
    if (oublie && (s.me.pos_x !== 0 || s.me.pos_y !== 0)) {
      this.game.event(s.exp.day, `${this.pseudo} s'attarde dehors à la tombée de la nuit`);
      return;
    }
    await this.marcher(0, 0);
    await this.nourrir();
    await this.deposerTout();
  }

  // Le gisement est à 5 cases : il faut au moins 10 déplacements et 2 PA de récolte.
  async recolter() {
    const s = await this.state();
    const ex = s.exp.deposit_x, ey = s.exp.deposit_y;
    const d = dist(ex, ey);
    const gratuits = Math.max(0, this.freeMovesTotal() - s.me.free_moves_used);
    if (s.me.action_points - this.coutTrajet(2 * d, gratuits) < 2) return false;
    if (!(await this.marcher(ex, ey))) return false;
    const r = await this.rpc('action_recolter');
    if (r.ok) { this.game.stats.rare++; this.game.event(s.exp.day, `${this.pseudo} récolte au gisement`); }
    await this.marcher(0, 0);
    await this.deposerTout();
    return true;
  }

  async matin() {
    if (!this.playing) return;
    await this.nourrir();
  }

  async journee() {
    if (!this.playing) return;
    const s = await this.state();
    if (!s.me.alive) return;
    if (this.egoiste) { if (s.me.action_points >= 3) await this.sortir(); return; }
    switch (this.role) {
      case 'batisseur':
        await this.construire(99);
        break;
      case 'artisan':
        await this.fabriquer();
        break;
      case 'intendant':
        await this.puiser(3);
        await this.cuisiner(3);
        break;
      case 'garde':
        await this.rpc('action_garde');
        break;
      case 'eclaireur':
        await this.recolter();
        break;
    }
    const s2 = await this.state();
    if (s2.me.alive && s2.me.action_points >= 3) await this.sortir();
  }

  async soir() {
    if (!this.playing) return;
    const s = await this.state();
    if (!s.me.alive || s.me.pos_x !== 0 || s.me.pos_y !== 0) return;
    await this.nourrir();
    if (this.egoiste) return;
    await this.puiser(2);
    if (this.role === 'artisan') await this.fabriquer();
    if (this.role === 'intendant') await this.cuisiner(1);
    await this.construire(99);
    const s2 = await this.state();
    if (!s2.me.on_guard && s2.me.action_points >= 2) await this.rpc('action_garde');
  }

  // Vote de retraite si l'attaque de cette nuit tuerait au moins 40 % des vivants.
  async voter() {
    if (!this.playing || !OPTS.retraite) return;
    const s = await this.state();
    if (!s.me.alive) return;
    const attaque = Math.round(this.game.attackStrength(s.exp.day) * (1 + 0.25 * Number(s.dead)));
    const def = s.exp.defense + s.guards * 5;
    const victimes = Math.ceil(Math.max(0, attaque - def) / 5);
    if (victimes >= Math.ceil(Number(s.alive) * 0.4)) {
      const r = await this.rpc('action_retraite', true);
      if (r.ok) this.game.stats.votes++;
    }
  }
}

// ---------------------------------------------------------------- une partie

class Game {
  constructor(index, zone, jeu) {
    this.index = index;
    this.zone = zone;
    this.jeu = jeu;
    this.events = [];
    this.days = new Map();
    this.reserve = new Map();
    this.stats = { actions: 0, fouilles: 0, trouve: {}, rare: 0, repas: 0, boissons: 0, votes: 0, refus: {}, retards: [] };
  }

  event(day, text) { this.events.push({ day, text }); }

  attackStrength(d) {
    const b = this.balance;
    return b.wave_base + b.wave_per_day * (d - 1) + b.wave_per_day_squared * (d - 1) * (d - 1);
  }

  async setup() {
    const types = await admin('select code, nom, defense, cost, ap_required, requires from public.building_types');
    this.types = Object.fromEntries(types.map((t) => [t.code, t]));
    this.balance = Object.fromEntries((await admin('select key, value from public.balance')).map((r) => [r.key, Number(r.value)]));

    const [{ id }] = await admin(
      `insert into public.expeditions (zone, status, max_days, max_players, day_length)
       values ($1, 'inscription', $2, $3, make_interval(secs => $4::float / 1000)) returning id`,
      [this.zone, OPTS.jours, Math.min(OPTS.joueurs, 20), OPTS.jourMs]);
    this.expId = id;
    // Provisions de départ, comme dans seed.sql.
    for (const [res, n] of Object.entries(OPTS.depart)) {
      if (n > 0) await admin('insert into public.camp_stock (expedition_id, resource, quantity) values ($1, $2, $3)', [id, res, n]);
    }

    this.bots = [];
    const tag = id.slice(0, 4);
    for (let i = 0; i < OPTS.joueurs; i++) {
      const [{ uid }] = await admin('insert into auth.users (id) values (gen_random_uuid()) returning id as uid');
      const pseudo = `${NAMES[i]}_${tag}`;
      await admin('insert into public.profiles (id, pseudo) values ($1, $2)', [uid, pseudo]);
      let profil = i >= OPTS.joueurs - OPTS.afk ? 'afk' : (i % 5 === 2 ? 'etourdi' : 'normal');
      if (profil !== 'afk' && (this.jeu === 'desuni' || (this.jeu === 'mixte' && i % 2 === 1))) profil = 'egoiste';
      // Désunie, l'équipe ne se répartit pas les rôles : chacun prend celui qu'il veut.
      const role = this.jeu === 'desuni' ? ROLES[rand(ROLES.length)] : ROLE_ORDER[i];
      const bot = new Bot(this, uid, NAMES[i], role, profil);
      const r = await asPlayer(uid, 'select public.action_rejoindre($1, $2)', [id, bot.role]).then(() => true, (e) => e.message);
      if (r !== true) throw new Error(`${bot.pseudo} ne peut pas rejoindre : ${r}`);
      this.bots.push(bot);
    }
    await admin('select public.start_expedition($1)', [id]);
    this.startedAt = Date.now();
  }

  async snapshot() {
    const [row] = await admin(`
      select json_build_object(
        'exp', (select row_to_json(e) from public.expeditions e where id = $1),
        'stock', (select coalesce(json_object_agg(resource, quantity) filter (where quantity > 0), '{}') from public.camp_stock where expedition_id = $1),
        'built', (select coalesce(json_agg(code order by code) filter (where built), '[]') from public.buildings where expedition_id = $1),
        'alive', (select count(*) from public.expedition_members where expedition_id = $1 and alive),
        'guards', (select count(*) from public.expedition_members where expedition_id = $1 and alive and on_guard),
        'dehors', (select coalesce(json_agg(player_id), '[]') from public.expedition_members where expedition_id = $1 and alive and (pos_x, pos_y) <> (0, 0)),
        'fouilles_restantes', 80 * public.balance_value('tile_searches')::int - (select coalesce(sum(public.balance_value('tile_searches')::int - searches_left), 0) from public.tiles where expedition_id = $1)
      ) as s`, [this.expId]);
    return row.s;
  }

  async waitDayChange(day) {
    for (;;) {
      const [e] = await admin('select day, status from public.expeditions where id = $1', [this.expId]);
      if (e.status !== 'en_cours' || e.day !== day) return e;
      await sleep(20);
    }
  }

  async play() {
    let day = 1;
    for (;;) {
      const t0 = Date.now();
      const matin = await this.snapshot();
      const alive = () => this.bots;
      await Promise.all(alive().map((b) => b.matin()));
      await Promise.all(alive().map((b) => b.journee()));
      await Promise.all(alive().map((b) => b.soir()));
      // Le premier vivant au camp ferme la porte (la journée 1 commence porte ouverte).
      for (const b of shuffle([...this.bots])) {
        if (!b.playing) continue;
        const s = await b.state();
        if (s.me.alive && s.me.pos_x === 0 && s.me.pos_y === 0) {
          if (s.exp.gate_open) await b.rpc('action_porte', false);
          break;
        }
      }
      await Promise.all(alive().map((b) => b.voter()));
      const veille = await this.snapshot();
      const ms = Date.now() - t0;
      if (ms > OPTS.jourMs * 0.8) this.stats.retards.push({ day, ms });
      this.days.set(day, { matin, veille, ms });
      process.stdout.write(`  [${this.zone} ${this.jeu} #${this.index}] jour ${day} : ${veille.alive} vivants, défense ${veille.exp.defense}, joué en ${ms} ms\n`);
      const e = await this.waitDayChange(day);
      if (e.status !== 'en_cours') break;
      day = e.day;
    }
    this.final = await this.snapshot();
    this.journal = await admin('select day, kind, details, player_id from public.journal where expedition_id = $1 order by id', [this.expId]);
    this.members = await admin(`select m.player_id, p.pseudo, m.role, m.alive, m.died_on_day, m.xp_earned
                                from public.expedition_members m join public.profiles p on p.id = m.player_id
                                where expedition_id = $1`, [this.expId]);
  }
}

// ---------------------------------------------------------------- rapport

function nomDe(game, pid) {
  const m = game.members.find((x) => x.player_id === pid);
  return m ? m.pseudo.replace(/_[0-9a-f]{4}$/, '') : '?';
}

const JEU_NOM = { soude: 'soudée', mixte: 'à moitié soudée', desuni: 'désunie' };
const RES_COLS = ['eau', 'vivres', 'ration', 'bois', 'planche', 'pierre', 'fer'];
const fmtStock = (st) => RES_COLS.map((r) => `${r} ${qty(st, r)}`).join(', ');

function gameSummary(g) {
  const fin = g.journal.filter((j) => j.kind === 'fin').pop();
  const morts = g.journal.filter((j) => j.kind === 'mort');
  const renvois = g.journal.filter((j) => j.kind === 'renvoi');
  const causes = {};
  for (const m of morts) causes[m.details.cause] = (causes[m.details.cause] || 0) + 1;
  const firstDeath = morts.length ? morts[0].day : null;
  const exhaustedDay = [...g.days.entries()].find(([, d]) => d.veille.fouilles_restantes === 0)?.[0] ?? null;
  return {
    zone: g.zone, index: g.index, jeu: g.jeu,
    cohesion: (() => {
      const c = g.journal.filter((j) => j.kind === 'attaque' && j.details.cohesion).map((j) => Number(j.details.cohesion.score));
      return c.length ? Math.round((c.reduce((a, b) => a + b, 0) / c.length) * 100) : null;
    })(),
    fin: fin ? fin.details.raison : 'inconnue', jour: fin ? fin.day : null,
    survivants: g.members.filter((m) => m.alive).length, joueurs: g.members.length,
    causes, renvois: renvois.length, firstDeath, exhaustedDay,
    defenseMax: Math.max(...[...g.days.values()].map((d) => d.veille.exp.defense)),
    rare: g.stats.rare, fouilles: g.stats.fouilles,
  };
}

function gameReport(g) {
  const sum = gameSummary(g);
  const L = [];
  L.push(`## Partie ${g.index} : ${g.zone === 'foret' ? 'Forêt ancienne' : 'Mine abandonnée'}, équipe ${JEU_NOM[g.jeu]}`);
  L.push('');
  L.push(`**Résultat** : ${sum.fin === 'aneantie' ? 'expédition anéantie' : sum.fin === 'retraite' ? 'retraite votée' : 'rapatriement'} `
    + `la nuit ${sum.jour}, ${sum.survivants} survivant(s) sur ${sum.joueurs}. `
    + `Morts : ${Object.entries(sum.causes).map(([c, n]) => `${n} ${c}`).join(', ') || 'aucune'}`
    + `${sum.renvois ? `, ${sum.renvois} renvoi(s) pour inactivité` : ''}. `
    + `Défense maximale : ${sum.defenseMax}. Ressource rare récoltée : ${sum.rare}.`);
  L.push('');
  L.push('### Équipe');
  L.push('');
  L.push('| Bot | Rôle | Profil | Sort | XP |');
  L.push('| --- | --- | --- | --- | --- |');
  for (const b of g.bots) {
    const m = g.members.find((x) => x.player_id === b.uid);
    const j = g.journal.find((x) => x.player_id === b.uid && (x.kind === 'mort' || x.kind === 'renvoi'));
    const sort = m.alive ? 'survivant' : j ? `${j.kind === 'renvoi' ? 'renvoyé' : 'mort'} nuit ${j.day} (${j.details.cause})` : `sorti nuit ${m.died_on_day}`;
    L.push(`| ${b.pseudo} | ${b.role} | ${b.profil} | ${sort} | ${m.xp_earned} |`);
  }
  L.push('');
  L.push('### Chronologie');
  L.push('');
  L.push('| Nuit | Attaque | Cohésion | Défense | Gardes | Morts de la nuit | Vivants | Réserve à minuit | Fouilles restantes |');
  L.push('| --- | --- | --- | --- | --- | --- | --- | --- | --- |');
  for (const [day, d] of g.days) {
    const att = g.journal.find((j) => j.kind === 'attaque' && j.day === day);
    const morts = g.journal.filter((j) => (j.kind === 'mort' || j.kind === 'renvoi') && j.day === day)
      .map((j) => `${nomDe(g, j.player_id)} (${j.kind === 'renvoi' ? 'renvoi' : j.details.cause})`).join(', ');
    const ret = g.journal.find((j) => j.kind === 'fin' && j.day === day && j.details.raison === 'retraite');
    const coh = att && att.details.cohesion ? `${Math.round(att.details.cohesion.score * 100)} %` : '-';
    L.push(`| ${day} | ${att ? att.details.attaque : ret ? 'retraite' : '-'} | ${coh} | ${att ? att.details.defense + (att.details.porte_ouverte ? ' (porte ouverte)' : '') : '-'} `
      + `| ${d.veille.guards} | ${morts || '-'} | ${att ? att.details.survivants : d.veille.alive} | ${fmtStock(d.veille.stock)} | ${d.veille.fouilles_restantes} |`);
  }
  L.push('');
  L.push('### Événements');
  L.push('');
  for (const e of g.events) L.push(`- Jour ${e.day} : ${e.text}`);
  const built = g.journal.filter((j) => j.kind === 'construction');
  if (!built.length) L.push('- Aucun chantier terminé');
  L.push('');
  L.push(`Chantiers terminés : ${built.map((j) => `${g.types[j.details.chantier].nom} (jour ${j.day}, +${j.details.defense})`).join(', ') || 'aucun'}.`);
  L.push('');
  L.push(`Fouilles : ${g.stats.fouilles} ; trouvé : ${Object.entries(g.stats.trouve).sort((a, b) => b[1] - a[1]).map(([r, n]) => `${r} ${n}`).join(', ')}.`);
  L.push(`Repas pris : ${g.stats.repas}, boissons : ${g.stats.boissons}. Appels serveur réussis : ${g.stats.actions}.`);
  L.push('');
  const refus = Object.entries(g.stats.refus).sort((a, b) => b[1] - a[1]);
  if (refus.length) {
    L.push('### Refus du serveur (actions tentées par les bots et rejetées par les règles)');
    L.push('');
    for (const [k, n] of refus.slice(0, 12)) L.push(`- ${n} × ${k}`);
    L.push('');
  }
  if (g.stats.retards.length) {
    L.push(`Attention : ${g.stats.retards.length} journée(s) jouée(s) en plus de 80 % du temps imparti (bots trop lents pour --jour-ms).`);
    L.push('');
  }
  return L.join('\n');
}

// ---------------------------------------------------------------- lancement

const cronErrors = [];
async function cron(stop) {
  while (!stop.done) {
    try {
      await admin('select public.resolve_due_nights()');
    } catch (e) {
      cronErrors.push(e.message);
    }
    await sleep(50);
  }
}

async function main() {
  const zones = OPTS.zone === 'les-deux' ? ['foret', 'mine'] : [OPTS.zone];
  const [{ v }] = await admin('select count(*)::int as v from public.balance');
  if (!v) throw new Error('Table balance vide : lancer preparer_base.sh');
  // Réglages d'équilibrage à tester : appliqués à la base locale, remis comme avant à la fin.
  const avant = await admin('select key, value from public.balance');
  for (const [k, v] of Object.entries(OPTS.equilibrage)) {
    const r = await admin('update public.balance set value = $2 where key = $1 returning key', [k, v]);
    if (!r.length) throw new Error(`Clé d'équilibrage inconnue : ${k}`);
  }
  try {
    await runAll(zones);
  } finally {
    for (const r of avant) await admin('update public.balance set value = $2 where key = $1', [r.key, r.value]);
  }
}

async function runAll(zones) {
  const games = [];
  let idx = 1;
  const jeux = OPTS.jeu === 'tous' ? ['soude', 'mixte', 'desuni'] : [OPTS.jeu];
  for (const j of jeux) for (const z of zones) for (let i = 0; i < OPTS.parties; i++) games.push(new Game(idx++, z, j));

  console.log(`Simulation : ${games.length} partie(s), ${OPTS.joueurs} bots chacune, ${OPTS.jours} jours de ${OPTS.jourMs} ms.`);
  for (const g of games) await g.setup();
  const stop = { done: false };
  const c = cron(stop);
  const t0 = Date.now();
  await Promise.all(games.map((g) => g.play()));
  stop.done = true;
  await c;
  const secs = ((Date.now() - t0) / 1000).toFixed(1);

  const sums = games.map(gameSummary);
  const L = [];
  L.push(`# Maddie : parties simulées par des bots`);
  L.push('');
  L.push(`${new Date().toISOString().slice(0, 16).replace('T', ' ')} UTC. ${games.length} partie(s) jouée(s) en même temps en ${secs} s `
    + `(1 jour de jeu = ${OPTS.jourMs / 1000} s), ${OPTS.joueurs} bots par partie dont ${OPTS.afk} inactif(s), `
    + `${OPTS.retraite ? 'retraite votée quand l\'attaque devient intenable' : 'sans retraite'}. `
    + `Réserve de départ : ${Object.entries(OPTS.depart).map(([k, v]) => `${v} ${k}`).join(', ')}. `
    + `Équilibrage modifié : ${Object.entries(OPTS.equilibrage).map(([k, v]) => `${k} = ${v}`).join(', ') || 'aucun (valeurs des migrations)'}.`);
  L.push('');
  L.push('| Partie | Zone | Équipe | Cohésion moyenne | Fin | Nuit | Survivants | Morts par cause | Premier mort | Carte épuisée | Défense max | Rare récoltée |');
  L.push('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |');
  for (const s of sums) {
    L.push(`| ${s.index} | ${s.zone} | ${JEU_NOM[s.jeu]} | ${s.cohesion === null ? '-' : s.cohesion + ' %'} | ${s.fin} | ${s.jour} | ${s.survivants}/${s.joueurs} | ${Object.entries(s.causes).map(([c, n]) => `${c} ${n}`).join(', ') || '-'} `
      + `| ${s.firstDeath ?? '-'} | ${s.exhaustedDay ? 'jour ' + s.exhaustedDay : 'non'} | ${s.defenseMax} | ${s.rare} |`);
  }
  L.push('');
  if (cronErrors.length) L.push(`Erreurs de la résolution de minuit : ${cronErrors.length} (${[...new Set(cronErrors)].join(' ; ')}).`, '');
  for (const g of games) L.push(gameReport(g), '');

  fs.mkdirSync(OPTS.sortie, { recursive: true });
  const stamp = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
  const file = path.join(OPTS.sortie, `partie-${OPTS.zone}-${stamp}.md`);
  fs.writeFileSync(file, L.join('\n'));
  fs.writeFileSync(file.replace(/\.md$/, '.json'), JSON.stringify(games.map((g) => ({
    resume: gameSummary(g), stats: g.stats, jours: Object.fromEntries(g.days), journal: g.journal, membres: g.members,
  })), null, 1));
  console.log(`\nRapport : ${file}`);
  for (const s of sums) console.log(`  partie ${s.index} (${s.zone}, ${s.jeu}, cohésion ${s.cohesion} %) : ${s.fin} nuit ${s.jour}, ${s.survivants}/${s.joueurs} survivants`);
}

main().then(() => pool.end(), async (e) => { console.error(e); await pool.end(); process.exit(1); });

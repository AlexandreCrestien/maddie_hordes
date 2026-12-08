-- Maddie : cohésion du camp et rééquilibrage (validé par simulation, server/sim).
-- Un camp soudé (tout le monde contribue, tous les rôles tiennent leur poste) affronte des attaques
-- plus faibles ; un camp désuni des attaques plus fortes. Les simulations montraient aussi qu'aucune
-- expédition ne passait la nuit 4 : l'eau manquait dès le premier jour.

-- 1. Valeurs d'équilibrage.
insert into public.balance (key, value, description) values
  ('cohesion_attack_min', 0.7, 'Multiplicateur d''attaque pour un camp parfaitement soudé (cohésion 100 %)'),
  ('cohesion_attack_max', 1.5, 'Multiplicateur d''attaque pour un camp sans aucune cohésion (0 %)'),
  ('cohesion_participation_weight', 0.6, 'Part de la participation dans la cohésion (le reste : rôles tenus)'),
  ('start_water_per_player', 2, 'Eau mise dans la réserve au départ, par joueur'),
  ('start_food_per_player', 2, 'Vivres mis dans la réserve au départ, par joueur'),
  ('draw_water_cost', 1, 'PA pour une corvée d''eau'),
  ('draw_water_qty', 2, 'Eau rapportée par corvée'),
  ('draw_water_qty_intendant', 3, 'Intendant : eau rapportée par corvée'),
  ('well_draw_limit', 6, 'Corvées d''eau possibles par jour à la source du camp, pour tout le camp'),
  ('well_draw_limit_puits', 6, 'Corvées d''eau en plus par jour quand le puits est construit'),
  ('death_attack_bonus_max', 1, 'Plafond de la fureur des morts (1 = attaque au plus doublée)'),
  ('tile_regen_per_night', 1, 'Fouilles rendues à chaque case chaque nuit (jusqu''au maximum tile_searches)'),
  ('launch_requires_builder', 1, 'Seul un bâtisseur lance un chantier (1 = oui, 0 = tout le monde)');

update public.balance set value = 0.3,
  description = 'Force ajoutée selon le carré du nombre de nuits passées (accélération)'
where key = 'wave_per_day_squared';

-- 2. Chaque zone trouve un peu de ce qui lui manquait : pierre en forêt (puits, cuisine), bois en mine.
insert into public.zone_loot (zone, resource, weight) values ('foret', 'pierre', 2), ('mine', 'bois', 2);

-- Les cases proches du camp, les seules à portée avec 6 PA aller-retour compris, s'épuisaient en
-- deux jours pour toute la partie : elles ont plus de fouilles et se reconstituent chaque nuit.
update public.balance set value = 5 where key = 'tile_searches';

create function public._tiles_regen()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.tiles
  set searches_left = least(searches_left + public.balance_value('tile_regen_per_night')::int,
                            public.balance_value('tile_searches')::int)
  where expedition_id = new.id;
  return new;
end;
$$;

create trigger expedition_cases_regen
  after update of day on public.expeditions
  for each row when (new.day > old.day)
  execute function public._tiles_regen();

-- Des défenses à fabriquer sans fer ni charbon : la forêt n'en avait aucune, et la pierre restait sans usage.
insert into public.recipes (code, nom, workshop, inputs, output, quantity, artisan_level) values
  ('pieux_affutes', 'Pieux affûtés', 'etabli', '{"planche": 1, "resine": 1}', 'defense', 4, 0),
  ('eboulis', 'Éboulis piégé', 'etabli', '{"pierre": 2}', 'defense', 3, 0);

-- 3. Le gisement des nouvelles expéditions est à 3 cases du camp (6 déplacements + 2 PA de récolte) :
-- à portée d'un éclaireur (2 déplacements gratuits), pas des autres.
alter table public.expeditions alter column deposit_x set default 2;
alter table public.expeditions alter column deposit_y set default -1;

-- 4. Cohésion d'une journée : participation (part des joueurs présents qui ont donné au camp :
-- dépôt, chantier, garde, fabrication, corvée d'eau) et rôles tenus (rôles différents parmi eux,
-- sur les 5 rôles ou sur le nombre de joueurs s'ils sont moins de 5). Les inactifs et les joueurs
-- morts dans la journée comptent comme présents.
create function public.cohesion(p_expedition_id uuid, p_day int)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_present int;
  v_contrib int;
  v_roles int;
  v_participation numeric;
  v_coverage numeric;
  v_score numeric;
  v_w numeric := public.balance_value('cohesion_participation_weight');
begin
  select count(*) into v_present
  from public.expedition_members
  where expedition_id = p_expedition_id and (alive or died_on_day >= p_day);

  select count(distinct m.player_id), count(distinct m.role) into v_contrib, v_roles
  from public.expedition_members m
  join public.journal j on j.expedition_id = m.expedition_id and j.player_id = m.player_id
  where m.expedition_id = p_expedition_id and j.day = p_day
    and (m.alive or m.died_on_day >= p_day)
    and j.kind in ('depot', 'chantier', 'chantier_lance', 'construction', 'garde', 'fabrication', 'puiser');

  if v_present = 0 then
    return jsonb_build_object('participation', 0, 'roles', 0, 'score', 0);
  end if;
  v_participation := v_contrib::numeric / v_present;
  v_coverage := v_roles::numeric / least(5, v_present);
  v_score := round(v_w * v_participation + (1 - v_w) * v_coverage, 2);
  return jsonb_build_object('participation', round(v_participation, 2), 'roles', v_roles, 'score', v_score);
end;
$$;

-- Multiplicateur d'attaque de la cohésion : de cohesion_attack_max (0 %) à cohesion_attack_min (100 %).
create function public.cohesion_factor(p_score numeric)
returns numeric
language sql
stable
set search_path = ''
as $$
  select public.balance_value('cohesion_attack_max')
         - (public.balance_value('cohesion_attack_max') - public.balance_value('cohesion_attack_min'))
           * least(greatest(p_score, 0), 1);
$$;

-- 5. Force de l'attaque : vague × fureur × cohésion.
-- La fureur ne compte plus que les morts des nuits précédentes (les morts de soif d'une nuit
-- ne gonflent plus l'attaque de cette même nuit, ce qui changeait chaque mauvaise nuit en massacre),
-- et elle est plafonnée.
create or replace function public.attack_for(p_expedition_id uuid, p_day int)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select round(public.attack_strength(p_day)
    * (1 + least(public.balance_value('death_attack_bonus')
                 * (select count(*) from public.journal
                    where expedition_id = p_expedition_id and kind = 'mort' and day < p_day),
                 public.balance_value('death_attack_bonus_max')))
    * public.cohesion_factor((public.cohesion(p_expedition_id, p_day) ->> 'score')::numeric))::int;
$$;

-- Le rapport de la nuit indique la cohésion qui a compté.
create function public._journal_cohesion()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.kind = 'attaque' then
    new.details := new.details || jsonb_build_object('cohesion', public.cohesion(new.expedition_id, new.day));
  end if;
  return new;
end;
$$;

create trigger journal_cohesion
  before insert on public.journal
  for each row when (new.kind = 'attaque')
  execute function public._journal_cohesion();

-- Pendant la journée : la cohésion en cours, pour l'afficher au camp.
create function public.cohesion_du_jour(p_expedition_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_day int;
begin
  if not public.is_member(p_expedition_id) then
    raise exception 'Vous ne faites pas partie de cette expédition';
  end if;
  select day into v_day from public.expeditions where id = p_expedition_id;
  return public.cohesion(p_expedition_id, v_day)
         || jsonb_build_object('multiplicateur_attaque',
              round(public.cohesion_factor((public.cohesion(p_expedition_id, v_day) ->> 'score')::numeric), 2));
end;
$$;

-- 6. Provisions de départ proportionnelles à l'équipe.
create function public._expedition_provisions()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  select count(*) into v_n from public.expedition_members where expedition_id = new.id;
  if v_n * public.balance_value('start_water_per_player') > 0 then
    perform public._stock_add(new.id, 'eau', (v_n * public.balance_value('start_water_per_player'))::int);
  end if;
  if v_n * public.balance_value('start_food_per_player') > 0 then
    perform public._stock_add(new.id, 'vivres', (v_n * public.balance_value('start_food_per_player'))::int);
  end if;
  return new;
end;
$$;

create trigger expedition_provisions
  after update of status on public.expeditions
  for each row when (new.status = 'en_cours' and old.status = 'inscription')
  execute function public._expedition_provisions();

-- 7. Corvée d'eau : le camp est monté près d'une source. Puiser coûte des PA au profit de tous,
-- l'eau devient un travail d'équipe. Le puits double les corvées possibles.
create function public.action_puiser(p_expedition_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  v_day int;
  v_done int;
  v_limit numeric;
  v_qty int;
  v_ap int;
begin
  m := public._acting_member(p_expedition_id);
  perform public._require_camp(m);
  -- Une corvée à la fois par camp, pour que la limite du jour soit respectée.
  perform pg_advisory_xact_lock(hashtext('puits:' || p_expedition_id::text));
  select day into v_day from public.expeditions where id = p_expedition_id;
  select count(*) into v_done from public.journal
  where expedition_id = p_expedition_id and day = v_day and kind = 'puiser';
  v_limit := public.balance_value('well_draw_limit');
  if public._is_built(p_expedition_id, 'puits') then
    v_limit := v_limit + public.balance_value('well_draw_limit_puits');
  end if;
  if v_done >= v_limit then
    raise exception 'La source est à sec pour aujourd''hui';
  end if;
  v_ap := public._spend_ap(m, public.balance_value('draw_water_cost')::int);
  v_qty := case when m.role = 'intendant' then public.balance_value('draw_water_qty_intendant')
                else public.balance_value('draw_water_qty') end;
  perform public._stock_add(p_expedition_id, 'eau', v_qty);
  perform public._log(m, 'puiser', jsonb_build_object('quantite', v_qty));
  return jsonb_build_object('eau', v_qty, 'pa', v_ap);
end;
$$;

-- 8. Chantiers : seul un bâtisseur lance un chantier ; chaque participation est inscrite au journal
-- (elle compte pour la cohésion) ; deux lancements simultanés du même chantier ne font plus remonter
-- une erreur de clé en double.
create or replace function public.action_chantier(p_expedition_id uuid, p_code text, p_pa integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  t public.building_types%rowtype;
  b public.buildings%rowtype;
  v_per_ap int;
  v_progress int;
  v_built boolean;
  v_ap int;
  v_cost jsonb;
  v_free int := 0;
  v_defense int;
begin
  m := public._acting_member(p_expedition_id);
  perform public._require_camp(m);
  if p_pa <= 0 then
    raise exception 'Quantité invalide';
  end if;

  select * into t from public.building_types where code = p_code;
  if not found then
    raise exception 'Chantier inconnu : %', p_code;
  end if;

  perform pg_advisory_xact_lock(hashtext('chantier:' || p_expedition_id::text || ':' || p_code));
  select * into b from public.buildings
  where expedition_id = p_expedition_id and code = p_code
  for update;

  if found and b.built then
    raise exception 'Ce chantier est déjà terminé';
  end if;

  if not found then
    if public.balance_value('launch_requires_builder') > 0 and m.role <> 'batisseur' then
      raise exception 'Seul un bâtisseur peut lancer un chantier';
    end if;
    if t.requires is not null and not public._is_built(p_expedition_id, t.requires) then
      raise exception 'Il faut d''abord construire : %', t.requires;
    end if;
    v_cost := t.cost;
    if public._perk(m, 'batisseur', 30) and public._perk_free(m, 'chantier_econome') then
      v_cost := public._cost_minus_one(v_cost);
      perform public._use_perk(m, 'chantier_econome', true);
      select * into m from public.expedition_members where expedition_id = m.expedition_id and player_id = m.player_id;
    end if;
    perform public._stock_consume(p_expedition_id, v_cost);
    insert into public.buildings (expedition_id, code) values (p_expedition_id, p_code);
    b.progress := 0;
    perform public._log(m, 'chantier_lance', jsonb_build_object('chantier', p_code));
  end if;

  v_per_ap := case when public._perk(m, 'batisseur', 40) then 3
                   when m.role = 'batisseur' then public.balance_value('builder_progress_per_ap')
                   else public.balance_value('progress_per_ap') end;
  p_pa := least(p_pa, ceil((t.ap_required - b.progress)::numeric / v_per_ap)::int);
  if public._perk(m, 'batisseur', 10) and public._perk_free(m, 'pa_chantier') then
    v_free := 1;
    perform public._use_perk(m, 'pa_chantier', true);
  end if;
  v_ap := public._spend_ap(m, p_pa - v_free);
  v_progress := least(b.progress + p_pa * v_per_ap, t.ap_required);
  v_built := v_progress >= t.ap_required;

  update public.buildings
  set progress = v_progress, built = v_built
  where expedition_id = p_expedition_id and code = p_code;
  perform public._log(m, 'chantier', jsonb_build_object('chantier', p_code, 'pa', p_pa));

  if v_built then
    v_defense := case when public._perk(m, 'batisseur', 20) then ceil(t.defense * 1.1)::int else t.defense end;
    update public.expeditions set defense = defense + v_defense where id = p_expedition_id;
    perform public._log(m, 'construction', jsonb_build_object('chantier', p_code, 'defense', v_defense));
  end if;

  return jsonb_build_object('progression', v_progress, 'requis', t.ap_required, 'termine', v_built, 'pa', v_ap);
end;
$$;

-- 9. Robustesse de minuit (trouvé par la simulation : bots qui jouent pendant la résolution).
-- Une action verrouillait le joueur puis l'expédition, la nuit l'expédition puis les joueurs : interblocage.
-- Désormais une action verrouille d'abord l'expédition (sans bloquer les lectures), comme la nuit.
create or replace function public._acting_member(p_expedition_id uuid)
returns public.expedition_members
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  v_status text;
  v_day int;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;

  select status, day into v_status, v_day from public.expeditions where id = p_expedition_id
  for no key update;
  if v_status is distinct from 'en_cours' then
    raise exception 'L''expédition n''est pas en cours';
  end if;

  select * into m
  from public.expedition_members
  where expedition_id = p_expedition_id and player_id = auth.uid()
  for update;

  if not found then
    raise exception 'Vous ne faites pas partie de cette expédition';
  end if;
  if not m.alive then
    raise exception 'Vous êtes mort';
  end if;

  update public.expedition_members set last_action_day = v_day
  where expedition_id = p_expedition_id and player_id = m.player_id;
  m.last_action_day := v_day;
  return m;
end;
$$;

-- Une expédition en erreur ne bloque plus la nuit des autres : elle sera retentée à la minute suivante.
create or replace function public.resolve_due_nights()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  n int := 0;
begin
  for r in
    select id, day
    from public.expeditions
    where status = 'en_cours'
      and started_at is not null
      and now() >= started_at + day_length * day
    order by started_at
  loop
    begin
      if public.resolve_night(r.id, r.day) is not null then
        n := n + 1;
      end if;
    exception when others then
      raise warning 'Nuit % de l''expédition % non résolue : %', r.day, r.id, sqlerrm;
    end;
  end loop;
  perform public.start_due_guild_expeditions();
  perform public._guild_successions();
  return n;
end;
$$;

-- Fonctions réservées au serveur.
revoke execute on function public.cohesion(uuid, int) from public;
revoke execute on function public._expedition_provisions() from public;
revoke execute on function public._journal_cohesion() from public;
revoke execute on function public._tiles_regen() from public;
revoke execute on function public._acting_member(uuid) from public;
revoke execute on function public.resolve_due_nights() from public;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke execute on function public.cohesion(uuid, int) from anon, authenticated;
    revoke execute on function public._acting_member(uuid) from anon, authenticated;
    revoke execute on function public.resolve_due_nights() from anon, authenticated;
    grant execute on function public.action_puiser(uuid) to authenticated;
    grant execute on function public.cohesion_du_jour(uuid) to authenticated;
    grant execute on function public.action_chantier(uuid, text, int) to authenticated;
  end if;
end;
$$;

-- Maddie : règles complètes du MVP.
-- Chantiers et ateliers, craft, bonus des rôles, garde de nuit, sac des morts versé à la
-- réserve, renvoi des joueurs inactifs, eau du puits.

insert into public.balance (key, value, description) values
  ('progress_per_ap', 1, 'Avancement d''un chantier par PA investi'),
  ('builder_progress_per_ap', 2, 'Bâtisseur : avancement d''un chantier par PA investi'),
  ('craft_cost', 1, 'PA pour fabriquer un objet'),
  ('artisan_craft_cost', 0, 'Artisan : PA pour fabriquer un objet'),
  ('scout_free_moves', 2, 'Éclaireur : déplacements gratuits chaque jour'),
  ('steward_ration_bonus', 1, 'Intendant : rations en plus à chaque cuisine'),
  ('guard_cost', 2, 'PA pour monter la garde'),
  ('guard_defense', 5, 'Défense ajoutée par un joueur de garde'),
  ('guard_defense_garde', 10, 'Défense ajoutée par un Garde de garde'),
  ('well_water_per_day', 3, 'Eau ajoutée à la réserve chaque matin par le puits'),
  ('inactivity_days', 2, 'Jours sans aucune action avant d''être renvoyé de l''expédition');

alter table public.expedition_members
  add column on_guard boolean not null default false,
  add column free_moves_used int not null default 0,
  add column last_action_day int not null default 0;

-- Chantiers ---------------------------------------------------------------

create table public.building_types (
  code text primary key,
  nom text not null,
  defense int not null default 0,
  cost jsonb not null,          -- ressources prises dans la réserve au lancement
  ap_required int not null check (ap_required > 0),
  requires text references public.building_types (code)
);

insert into public.building_types (code, nom, defense, cost, ap_required, requires) values
  ('pieux', 'Pieux', 6, '{"bois": 2}', 2, null),
  ('palissade', 'Palissade', 10, '{"bois": 3}', 4, null),
  ('fosse', 'Fosse', 8, '{"pierre": 2}', 6, null),
  ('etabli', 'Établi', 0, '{"bois": 3}', 3, null),
  ('cuisine', 'Cuisine', 0, '{"pierre": 2, "bois": 1}', 2, null),
  ('puits', 'Puits', 0, '{"pierre": 3}', 4, null),
  ('herse', 'Herse', 15, '{"fer": 2, "planche": 2}', 6, 'palissade'),
  ('tour_de_guet', 'Tour de guet', 2, '{"planche": 3, "corde": 1}', 6, 'palissade'),
  ('mur_de_pierre', 'Mur de pierre', 25, '{"pierre": 6, "fer": 1}', 10, 'palissade');

create table public.buildings (
  expedition_id uuid not null references public.expeditions (id) on delete cascade,
  code text not null references public.building_types (code),
  progress int not null default 0,
  built boolean not null default false,
  primary key (expedition_id, code)
);

-- Recettes ----------------------------------------------------------------

create table public.recipes (
  code text primary key,
  nom text not null,
  workshop text not null references public.building_types (code),
  inputs jsonb not null,        -- pris dans la réserve
  output text not null,         -- 'defense' = défense ajoutée au camp
  quantity int not null check (quantity > 0)
);

insert into public.recipes (code, nom, workshop, inputs, output, quantity) values
  ('planche', 'Planche', 'etabli', '{"bois": 2}', 'planche', 1),
  ('corde', 'Corde', 'etabli', '{"tissu": 2}', 'corde', 1),
  ('piege', 'Piège à mâchoires', 'etabli', '{"fer": 1, "planche": 1}', 'defense', 3),
  ('ration', 'Ration', 'cuisine', '{"vivres": 1}', 'ration', 1),
  ('ragout', 'Ragoût', 'cuisine', '{"vivres": 2, "eau": 1}', 'ration', 3);

alter table public.building_types enable row level security;
alter table public.buildings enable row level security;
alter table public.recipes enable row level security;

create policy "types de chantiers lisibles" on public.building_types for select to authenticated using (true);
create policy "recettes lisibles" on public.recipes for select to authenticated using (true);
create policy "chantiers visibles par l'expédition" on public.buildings for select to authenticated
  using (public.is_member(expedition_id));

-- Outils internes ---------------------------------------------------------

create function public._is_built(p_expedition_id uuid, p_code text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.buildings
    where expedition_id = p_expedition_id and code = p_code and built
  );
$$;

-- Retire de la réserve les ressources listées ({"bois": 2, ...}), ou lève une erreur.
create function public._stock_consume(p_expedition_id uuid, p_cost jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_have int;
begin
  for r in select key, value::int as qty from jsonb_each_text(p_cost) loop
    select quantity into v_have
    from public.camp_stock
    where expedition_id = p_expedition_id and resource = r.key
    for update;
    if coalesce(v_have, 0) < r.qty then
      raise exception 'La réserve n''a pas assez de %', r.key;
    end if;
  end loop;

  update public.camp_stock s
  set quantity = s.quantity - c.value::int
  from jsonb_each_text(p_cost) c
  where s.expedition_id = p_expedition_id and s.resource = c.key;
end;
$$;

create function public._stock_add(p_expedition_id uuid, p_resource text, p_qty int)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.camp_stock (expedition_id, resource, quantity)
  values (p_expedition_id, p_resource, p_qty)
  on conflict (expedition_id, resource)
  do update set quantity = public.camp_stock.quantity + p_qty;
$$;

-- Toute action compte comme activité du jour (contre le renvoi pour inactivité).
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

  select status, day into v_status, v_day from public.expeditions where id = p_expedition_id;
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

-- Actions -----------------------------------------------------------------

-- Se déplacer : l'Éclaireur a des déplacements gratuits chaque jour.
create or replace function public.action_deplacer(p_expedition_id uuid, p_dx int, p_dy int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  v_x int;
  v_y int;
  v_radius int := public.balance_value('map_radius');
  v_ap int;
  v_free boolean;
begin
  m := public._acting_member(p_expedition_id);
  if abs(p_dx) + abs(p_dy) <> 1 then
    raise exception 'Déplacement d''une seule case à la fois';
  end if;
  v_x := m.pos_x + p_dx;
  v_y := m.pos_y + p_dy;
  if abs(v_x) > v_radius or abs(v_y) > v_radius then
    raise exception 'Hors de la carte';
  end if;

  v_free := m.role = 'eclaireur' and m.free_moves_used < public.balance_value('scout_free_moves');
  if v_free then
    v_ap := m.action_points;
  else
    v_ap := public._spend_ap(m, public.balance_value('move_cost')::int);
  end if;

  update public.expedition_members
  set pos_x = v_x,
      pos_y = v_y,
      free_moves_used = free_moves_used + case when v_free then 1 else 0 end
  where expedition_id = p_expedition_id and player_id = m.player_id;

  return jsonb_build_object('x', v_x, 'y', v_y, 'pa', v_ap);
end;
$$;

-- Manger : une ration si possible, sinon des vivres crus.
create or replace function public.action_manger(p_expedition_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
begin
  m := public._acting_member(p_expedition_id);
  if m.ate_today then
    raise exception 'Vous avez déjà mangé aujourd''hui';
  end if;
  if exists (select 1 from public.inventory
             where expedition_id = p_expedition_id and player_id = m.player_id
               and resource = 'ration' and quantity > 0) then
    perform public._bag_add(m, 'ration', -1);
  else
    perform public._bag_add(m, 'vivres', -1);
  end if;
  update public.expedition_members set ate_today = true
  where expedition_id = p_expedition_id and player_id = m.player_id;
end;
$$;

-- Participer à un chantier : le premier PA lance le chantier et prend ses ressources dans la réserve.
create function public.action_chantier(p_expedition_id uuid, p_code text, p_pa int)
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

  select * into b from public.buildings
  where expedition_id = p_expedition_id and code = p_code
  for update;

  if found and b.built then
    raise exception 'Ce chantier est déjà terminé';
  end if;

  if not found then
    if t.requires is not null and not public._is_built(p_expedition_id, t.requires) then
      raise exception 'Il faut d''abord construire : %', t.requires;
    end if;
    perform public._stock_consume(p_expedition_id, t.cost);
    insert into public.buildings (expedition_id, code) values (p_expedition_id, p_code);
    b.progress := 0;
    perform public._log(m, 'chantier_lance', jsonb_build_object('chantier', p_code));
  end if;

  v_per_ap := case when m.role = 'batisseur'
                then public.balance_value('builder_progress_per_ap')
                else public.balance_value('progress_per_ap') end;
  -- On ne dépense pas plus de PA que le chantier n'en demande encore.
  p_pa := least(p_pa, ceil((t.ap_required - b.progress)::numeric / v_per_ap)::int);
  v_ap := public._spend_ap(m, p_pa);
  v_progress := least(b.progress + p_pa * v_per_ap, t.ap_required);
  v_built := v_progress >= t.ap_required;

  update public.buildings
  set progress = v_progress, built = v_built
  where expedition_id = p_expedition_id and code = p_code;

  if v_built then
    update public.expeditions set defense = defense + t.defense where id = p_expedition_id;
    perform public._log(m, 'construction', jsonb_build_object('chantier', p_code, 'defense', t.defense));
  end if;

  return jsonb_build_object('progression', v_progress, 'requis', t.ap_required, 'termine', v_built, 'pa', v_ap);
end;
$$;

-- Fabriquer une recette dans un atelier construit, à partir de la réserve et vers la réserve.
create function public.action_fabriquer(p_expedition_id uuid, p_recipe text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  r public.recipes%rowtype;
  v_qty int;
  v_cost int;
  v_ap int;
begin
  m := public._acting_member(p_expedition_id);
  perform public._require_camp(m);

  select * into r from public.recipes where code = p_recipe;
  if not found then
    raise exception 'Recette inconnue : %', p_recipe;
  end if;
  if not public._is_built(p_expedition_id, r.workshop) then
    raise exception 'Il faut d''abord construire : %', r.workshop;
  end if;

  v_cost := case when m.role = 'artisan'
              then public.balance_value('artisan_craft_cost')
              else public.balance_value('craft_cost') end;
  perform public._stock_consume(p_expedition_id, r.inputs);
  v_ap := public._spend_ap(m, v_cost);

  v_qty := r.quantity;
  if r.output = 'ration' and m.role = 'intendant' then
    v_qty := v_qty + public.balance_value('steward_ration_bonus')::int;
  end if;

  if r.output = 'defense' then
    update public.expeditions set defense = defense + v_qty where id = p_expedition_id;
  else
    perform public._stock_add(p_expedition_id, r.output, v_qty);
  end if;

  perform public._log(m, 'fabrication', jsonb_build_object('recette', p_recipe, 'quantite', v_qty));
  return jsonb_build_object('produit', r.output, 'quantite', v_qty, 'pa', v_ap);
end;
$$;

-- Monter la garde cette nuit, au camp.
create function public.action_garde(p_expedition_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
begin
  m := public._acting_member(p_expedition_id);
  perform public._require_camp(m);
  if m.on_guard then
    raise exception 'Vous montez déjà la garde';
  end if;
  perform public._spend_ap(m, public.balance_value('guard_cost')::int);
  update public.expedition_members set on_guard = true
  where expedition_id = p_expedition_id and player_id = m.player_id;
  perform public._log(m, 'garde', '{}'::jsonb);
end;
$$;

-- Prévision de l'attaque de la nuit, si la tour de guet est construite.
create function public.prevision_attaque(p_expedition_id uuid)
returns int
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
  if not public._is_built(p_expedition_id, 'tour_de_guet') then
    raise exception 'Il faut d''abord construire : tour_de_guet';
  end if;
  select day into v_day from public.expeditions where id = p_expedition_id;
  return public.attack_strength(v_day);
end;
$$;

-- Résolution de minuit, complétée ------------------------------------------
-- Ordre : inactifs renvoyés, soif, joueurs dehors, attaque (défense du camp + gardes),
-- sacs des morts versés à la réserve, matin (PA, puits, remises à zéro), suite.
create or replace function public.resolve_night(p_expedition_id uuid, p_day int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  exp public.expeditions%rowtype;
  v_attack int;
  v_guard int;
  v_defense int;
  v_overflow int;
  v_victims int := 0;
  v_kicked int;
  v_dead_thirst int;
  v_dead_outside int;
  v_dead_attack int := 0;
  v_alive int;
  v_status text;
  v_summary jsonb;
begin
  select * into exp
  from public.expeditions
  where id = p_expedition_id
  for update;

  if not found or exp.status <> 'en_cours' or exp.day <> p_day then
    return null;
  end if;

  -- 0. Renvoi des joueurs inactifs, sans récompense.
  with kicked as (
    update public.expedition_members
    set alive = false, died_on_day = p_day
    where expedition_id = p_expedition_id and alive
      and last_action_day <= p_day - public.balance_value('inactivity_days')
    returning player_id
  ), logged as (
    insert into public.journal (expedition_id, player_id, day, kind, details)
    select p_expedition_id, player_id, p_day, 'renvoi', jsonb_build_object('cause', 'inactivite')
    from kicked
    returning 1
  )
  select count(*) into v_kicked from logged;

  -- 1. Faim et soif de la journée écoulée.
  update public.expedition_members
  set days_without_food = case when ate_today then 0 else days_without_food + 1 end,
      days_without_water = case when drank_today then 0 else days_without_water + 1 end
  where expedition_id = p_expedition_id and alive;

  with dead as (
    update public.expedition_members
    set alive = false, died_on_day = p_day
    where expedition_id = p_expedition_id and alive
      and days_without_water >= public.balance_value('thirst_death_days')
    returning player_id
  ), logged as (
    insert into public.journal (expedition_id, player_id, day, kind, details)
    select p_expedition_id, player_id, p_day, 'mort', jsonb_build_object('cause', 'soif')
    from dead
    returning 1
  )
  select count(*) into v_dead_thirst from logged;

  -- 2. Les joueurs hors du camp à minuit ne survivent pas.
  with dead as (
    update public.expedition_members
    set alive = false, died_on_day = p_day
    where expedition_id = p_expedition_id and alive
      and (pos_x, pos_y) <> (0, 0)
    returning player_id
  ), logged as (
    insert into public.journal (expedition_id, player_id, day, kind, details)
    select p_expedition_id, player_id, p_day, 'mort', jsonb_build_object('cause', 'dehors')
    from dead
    returning 1
  )
  select count(*) into v_dead_outside from logged;

  -- 3. L'attaque contre la défense du camp et des gardes encore en vie.
  select coalesce(sum(case when role = 'garde'
                        then public.balance_value('guard_defense_garde')
                        else public.balance_value('guard_defense') end), 0)::int
  into v_guard
  from public.expedition_members
  where expedition_id = p_expedition_id and alive and on_guard;

  v_attack := public.attack_strength(p_day);
  v_defense := exp.defense + v_guard;
  if exp.gate_open then
    v_defense := floor(v_defense * public.balance_value('gate_open_defense_factor'))::int;
  end if;
  v_overflow := greatest(v_attack - v_defense, 0);

  if v_overflow > 0 then
    v_victims := ceil(v_overflow / public.balance_value('overflow_per_victim'))::int;

    with victims as (
      select player_id
      from public.expedition_members
      where expedition_id = p_expedition_id and alive
      order by md5(p_expedition_id::text || ':' || p_day || ':' || player_id::text)
      limit v_victims
    ), dead as (
      update public.expedition_members m
      set alive = false, died_on_day = p_day
      from victims v
      where m.expedition_id = p_expedition_id and m.player_id = v.player_id
      returning m.player_id
    ), logged as (
      insert into public.journal (expedition_id, player_id, day, kind, details)
      select p_expedition_id, player_id, p_day, 'mort', jsonb_build_object('cause', 'attaque')
      from dead
      returning 1
    )
    select count(*) into v_dead_attack from logged;
  end if;

  -- 4. Les sacs des joueurs sortis cette nuit sont versés à la réserve.
  insert into public.camp_stock (expedition_id, resource, quantity)
  select i.expedition_id, i.resource, sum(i.quantity)
  from public.inventory i
  join public.expedition_members m
    on m.expedition_id = i.expedition_id and m.player_id = i.player_id
  where i.expedition_id = p_expedition_id and not m.alive and m.died_on_day = p_day and i.quantity > 0
  group by i.expedition_id, i.resource
  on conflict (expedition_id, resource)
  do update set quantity = public.camp_stock.quantity + excluded.quantity;

  delete from public.inventory i
  using public.expedition_members m
  where i.expedition_id = p_expedition_id
    and m.expedition_id = i.expedition_id and m.player_id = i.player_id
    and not m.alive and m.died_on_day = p_day;

  -- 5. Matin : PA, remises à zéro, eau du puits.
  update public.expedition_members
  set action_points = greatest(
        public.balance_value('ap_per_day')
        - case when days_without_food > 0 then public.balance_value('hunger_ap_malus') else 0 end
        - case when days_without_water > 0 then public.balance_value('thirst_ap_malus') else 0 end,
        0)::int,
      ate_today = false,
      drank_today = false,
      on_guard = false,
      free_moves_used = 0
  where expedition_id = p_expedition_id and alive;

  if public._is_built(p_expedition_id, 'puits') then
    perform public._stock_add(p_expedition_id, 'eau', public.balance_value('well_water_per_day')::int);
  end if;

  select count(*) into v_alive
  from public.expedition_members
  where expedition_id = p_expedition_id and alive;

  v_summary := jsonb_build_object(
    'attaque', v_attack,
    'defense', v_defense,
    'defense_gardes', v_guard,
    'porte_ouverte', exp.gate_open,
    'renvoyes', v_kicked,
    'morts_soif', v_dead_thirst,
    'morts_dehors', v_dead_outside,
    'morts_attaque', v_dead_attack,
    'survivants', v_alive
  );

  insert into public.journal (expedition_id, day, kind, details)
  values (p_expedition_id, p_day, 'attaque', v_summary);

  -- 6. Jour suivant, ou fin de l'expédition.
  if v_alive = 0 then
    v_status := 'terminee';
    insert into public.journal (expedition_id, day, kind, details)
    values (p_expedition_id, p_day, 'fin', jsonb_build_object('raison', 'aneantie'));
  elsif p_day >= exp.max_days then
    v_status := 'terminee';
    insert into public.journal (expedition_id, day, kind, details)
    values (p_expedition_id, p_day, 'fin', jsonb_build_object('raison', 'rapatriement', 'survivants', v_alive));
  else
    v_status := 'en_cours';
  end if;

  update public.expeditions
  set day = case when v_status = 'en_cours' then p_day + 1 else p_day end,
      status = v_status
  where id = p_expedition_id;

  return v_summary || jsonb_build_object('statut', v_status);
end;
$$;

-- Droits ------------------------------------------------------------------

revoke execute on function public._is_built(uuid, text) from public;
revoke execute on function public._stock_consume(uuid, jsonb) from public;
revoke execute on function public._stock_add(uuid, text, int) from public;
revoke execute on function public.action_chantier(uuid, text, int) from public;
revoke execute on function public.action_fabriquer(uuid, text) from public;
revoke execute on function public.action_garde(uuid) from public;
revoke execute on function public.prevision_attaque(uuid) from public;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke execute on function public._is_built(uuid, text) from anon, authenticated;
    revoke execute on function public._stock_consume(uuid, jsonb) from anon, authenticated;
    revoke execute on function public._stock_add(uuid, text, int) from anon, authenticated;

    revoke execute on function public.action_chantier(uuid, text, int) from anon;
    revoke execute on function public.action_fabriquer(uuid, text) from anon;
    revoke execute on function public.action_garde(uuid) from anon;
    revoke execute on function public.prevision_attaque(uuid) from anon;

    grant execute on function public.action_chantier(uuid, text, int) to authenticated;
    grant execute on function public.action_fabriquer(uuid, text) to authenticated;
    grant execute on function public.action_garde(uuid) to authenticated;
    grant execute on function public.prevision_attaque(uuid) to authenticated;
  end if;
end;
$$;

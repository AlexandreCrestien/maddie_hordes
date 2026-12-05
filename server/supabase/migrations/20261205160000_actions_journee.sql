-- Maddie : actions de la journée.
-- Chaque action est une fonction appelée par le joueur connecté (auth.uid()). Elle vérifie
-- que l'expédition est en cours, que le joueur en fait partie et est vivant, sa position
-- et ses PA, puis applique l'effet. Le camp est la case (0, 0).

-- Nouvelles valeurs d'équilibrage
insert into public.balance (key, value, description) values
  ('map_radius', 4, 'La carte va de -rayon à +rayon autour du camp (4 = grille 9 × 9)'),
  ('move_cost', 1, 'PA pour se déplacer d''une case'),
  ('search_cost', 1, 'PA pour fouiller une case'),
  ('search_find_chance', 0.8, 'Probabilité de trouver quelque chose en fouillant'),
  ('tile_searches', 3, 'Fouilles possibles sur une case avant qu''elle soit épuisée'),
  ('harvest_cost', 2, 'PA pour récolter le gisement'),
  ('bag_capacity', 5, 'Nombre d''objets qu''un joueur peut porter'),
  ('take_limit_per_day', 2, 'Objets qu''un joueur peut prendre dans la réserve par jour');

-- Position du gisement de l'expédition
alter table public.expeditions
  add column deposit_x int not null default 3,
  add column deposit_y int not null default -2;

-- Ressource rare et butin de fouille de chaque zone
create table public.zones (
  zone text primary key,
  rare_resource text not null
);

insert into public.zones (zone, rare_resource) values
  ('foret', 'bois_de_coeur'),
  ('mine', 'minerai_rare');

create table public.zone_loot (
  zone text not null references public.zones (zone),
  resource text not null,
  weight int not null check (weight > 0),
  primary key (zone, resource)
);

insert into public.zone_loot (zone, resource, weight) values
  ('foret', 'bois', 5),
  ('foret', 'vivres', 3),
  ('foret', 'eau', 2),
  ('foret', 'tissu', 1),
  ('mine', 'pierre', 4),
  ('mine', 'fer', 3),
  ('mine', 'eau', 2),
  ('mine', 'vivres', 1);

-- État des cases (créé à la première fouille)
create table public.tiles (
  expedition_id uuid not null references public.expeditions (id) on delete cascade,
  x int not null,
  y int not null,
  searches_left int not null check (searches_left >= 0),
  primary key (expedition_id, x, y)
);

-- Sac de chaque joueur
create table public.inventory (
  expedition_id uuid not null references public.expeditions (id) on delete cascade,
  player_id uuid not null references public.profiles (id) on delete cascade,
  resource text not null,
  quantity int not null default 0 check (quantity >= 0),
  primary key (expedition_id, player_id, resource)
);

alter table public.zones enable row level security;
alter table public.zone_loot enable row level security;
alter table public.tiles enable row level security;
alter table public.inventory enable row level security;

create policy "zones lisibles" on public.zones for select to authenticated using (true);
create policy "butin lisible" on public.zone_loot for select to authenticated using (true);
create policy "cases visibles par l'expédition" on public.tiles for select to authenticated
  using (public.is_member(expedition_id));
create policy "chacun voit son sac" on public.inventory for select to authenticated
  using (player_id = auth.uid());

-- Outils internes ----------------------------------------------------------

-- Ligne du joueur connecté dans l'expédition, verrouillée. Lève une erreur si l'action est impossible.
create function public._acting_member(p_expedition_id uuid)
returns public.expedition_members
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  v_status text;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;

  select status into v_status from public.expeditions where id = p_expedition_id;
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
  return m;
end;
$$;

create function public._spend_ap(p_member public.expedition_members, p_cost int)
returns int
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_member.action_points < p_cost then
    raise exception 'Pas assez de points d''action';
  end if;
  update public.expedition_members
  set action_points = action_points - p_cost
  where expedition_id = p_member.expedition_id and player_id = p_member.player_id;
  return p_member.action_points - p_cost;
end;
$$;

create function public._require_camp(p_member public.expedition_members)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if (p_member.pos_x, p_member.pos_y) <> (0, 0) then
    raise exception 'Il faut être au camp';
  end if;
end;
$$;

create function public._bag_count(p_member public.expedition_members)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(quantity), 0)::int
  from public.inventory
  where expedition_id = p_member.expedition_id and player_id = p_member.player_id;
$$;

-- Ajoute (p_qty > 0) ou retire (p_qty < 0) une ressource du sac.
create function public._bag_add(p_member public.expedition_members, p_resource text, p_qty int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_have int;
begin
  if p_qty > 0 then
    if public._bag_count(p_member) + p_qty > public.balance_value('bag_capacity') then
      raise exception 'Votre sac est plein';
    end if;
    insert into public.inventory (expedition_id, player_id, resource, quantity)
    values (p_member.expedition_id, p_member.player_id, p_resource, p_qty)
    on conflict (expedition_id, player_id, resource)
    do update set quantity = public.inventory.quantity + p_qty;
  elsif p_qty < 0 then
    select quantity into v_have
    from public.inventory
    where expedition_id = p_member.expedition_id and player_id = p_member.player_id
      and resource = p_resource
    for update;
    if coalesce(v_have, 0) < -p_qty then
      raise exception 'Vous n''avez pas assez de %', p_resource;
    end if;
    update public.inventory set quantity = quantity + p_qty
    where expedition_id = p_member.expedition_id and player_id = p_member.player_id
      and resource = p_resource;
  end if;
end;
$$;

create function public._log(p_member public.expedition_members, p_kind text, p_details jsonb)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.journal (expedition_id, player_id, day, kind, details)
  select p_member.expedition_id, p_member.player_id, e.day, p_kind, p_details
  from public.expeditions e
  where e.id = p_member.expedition_id;
$$;

-- Actions ------------------------------------------------------------------

-- Rejoindre une expédition en inscription, avec un rôle.
create function public.action_rejoindre(p_expedition_id uuid, p_role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  exp public.expeditions%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  select * into exp from public.expeditions where id = p_expedition_id for update;
  if not found or exp.status <> 'inscription' then
    raise exception 'Inscriptions fermées pour cette expédition';
  end if;
  if (select count(*) from public.expedition_members where expedition_id = p_expedition_id) >= exp.max_players then
    raise exception 'Expédition complète';
  end if;
  if exists (select 1 from public.expedition_members
             where expedition_id = p_expedition_id and player_id = auth.uid()) then
    raise exception 'Vous êtes déjà inscrit';
  end if;

  insert into public.expedition_members (expedition_id, player_id, role)
  values (p_expedition_id, auth.uid(), p_role);
end;
$$;

-- Se déplacer d'une case (haut, bas, gauche, droite).
create function public.action_deplacer(p_expedition_id uuid, p_dx int, p_dy int)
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

  v_ap := public._spend_ap(m, public.balance_value('move_cost')::int);
  update public.expedition_members
  set pos_x = v_x, pos_y = v_y
  where expedition_id = p_expedition_id and player_id = m.player_id;

  return jsonb_build_object('x', v_x, 'y', v_y, 'pa', v_ap);
end;
$$;

-- Fouiller la case où l'on se trouve (pas au camp).
create function public.action_fouiller(p_expedition_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  v_zone text;
  v_left int;
  v_total int;
  v_roll numeric;
  v_found text;
  v_ap int;
begin
  m := public._acting_member(p_expedition_id);
  if (m.pos_x, m.pos_y) = (0, 0) then
    raise exception 'Rien à fouiller au camp';
  end if;
  if public._bag_count(m) >= public.balance_value('bag_capacity') then
    raise exception 'Votre sac est plein';
  end if;

  insert into public.tiles (expedition_id, x, y, searches_left)
  values (p_expedition_id, m.pos_x, m.pos_y, public.balance_value('tile_searches')::int)
  on conflict do nothing;

  select searches_left into v_left
  from public.tiles
  where expedition_id = p_expedition_id and x = m.pos_x and y = m.pos_y
  for update;
  if v_left <= 0 then
    raise exception 'Cette case est épuisée';
  end if;

  v_ap := public._spend_ap(m, public.balance_value('search_cost')::int);
  update public.tiles set searches_left = searches_left - 1
  where expedition_id = p_expedition_id and x = m.pos_x and y = m.pos_y;

  if random() < public.balance_value('search_find_chance') then
    select zone into v_zone from public.expeditions where id = p_expedition_id;
    select sum(weight) into v_total from public.zone_loot where zone = v_zone;
    v_roll := random() * v_total;
    select resource into v_found
    from (
      select resource, sum(weight) over (order by resource) as cumul
      from public.zone_loot
      where zone = v_zone
    ) t
    where cumul > v_roll
    order by cumul
    limit 1;
    perform public._bag_add(m, v_found, 1);
  end if;

  return jsonb_build_object('trouve', v_found, 'fouilles_restantes', v_left - 1, 'pa', v_ap);
end;
$$;

-- Récolter la ressource rare, sur la case du gisement.
create function public.action_recolter(p_expedition_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  exp public.expeditions%rowtype;
  v_rare text;
  v_ap int;
begin
  m := public._acting_member(p_expedition_id);
  select * into exp from public.expeditions where id = p_expedition_id;
  if (m.pos_x, m.pos_y) <> (exp.deposit_x, exp.deposit_y) then
    raise exception 'Il faut être sur la case du gisement';
  end if;
  select rare_resource into v_rare from public.zones where zone = exp.zone;

  perform public._bag_add(m, v_rare, 1);
  v_ap := public._spend_ap(m, public.balance_value('harvest_cost')::int);

  return jsonb_build_object('recolte', v_rare, 'pa', v_ap);
end;
$$;

-- Déposer une ressource du sac dans la réserve du camp.
create function public.action_deposer(p_expedition_id uuid, p_resource text, p_qty int)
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
  if p_qty <= 0 then
    raise exception 'Quantité invalide';
  end if;

  perform public._bag_add(m, p_resource, -p_qty);
  insert into public.camp_stock (expedition_id, resource, quantity)
  values (p_expedition_id, p_resource, p_qty)
  on conflict (expedition_id, resource)
  do update set quantity = public.camp_stock.quantity + p_qty;

  perform public._log(m, 'depot', jsonb_build_object('ressource', p_resource, 'quantite', p_qty));
end;
$$;

-- Prendre une ressource dans la réserve, dans la limite quotidienne. Inscrit au journal.
create function public.action_prendre(p_expedition_id uuid, p_resource text, p_qty int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
  v_day int;
  v_taken int;
  v_stock int;
begin
  m := public._acting_member(p_expedition_id);
  perform public._require_camp(m);
  if p_qty <= 0 then
    raise exception 'Quantité invalide';
  end if;

  select day into v_day from public.expeditions where id = p_expedition_id;
  select coalesce(sum((details->>'quantite')::int), 0) into v_taken
  from public.journal
  where expedition_id = p_expedition_id and player_id = m.player_id
    and day = v_day and kind = 'retrait';
  if v_taken + p_qty > public.balance_value('take_limit_per_day') then
    raise exception 'Limite de retrait du jour atteinte';
  end if;

  select quantity into v_stock
  from public.camp_stock
  where expedition_id = p_expedition_id and resource = p_resource
  for update;
  if coalesce(v_stock, 0) < p_qty then
    raise exception 'La réserve n''a pas assez de %', p_resource;
  end if;

  perform public._bag_add(m, p_resource, p_qty);
  update public.camp_stock set quantity = quantity - p_qty
  where expedition_id = p_expedition_id and resource = p_resource;

  perform public._log(m, 'retrait', jsonb_build_object('ressource', p_resource, 'quantite', p_qty));
end;
$$;

-- Manger : consomme des vivres du sac, une fois par jour.
create function public.action_manger(p_expedition_id uuid)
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
  perform public._bag_add(m, 'vivres', -1);
  update public.expedition_members set ate_today = true
  where expedition_id = p_expedition_id and player_id = m.player_id;
end;
$$;

-- Boire : consomme une eau du sac, une fois par jour.
create function public.action_boire(p_expedition_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype;
begin
  m := public._acting_member(p_expedition_id);
  if m.drank_today then
    raise exception 'Vous avez déjà bu aujourd''hui';
  end if;
  perform public._bag_add(m, 'eau', -1);
  update public.expedition_members set drank_today = true
  where expedition_id = p_expedition_id and player_id = m.player_id;
end;
$$;

-- Ouvrir ou fermer la porte du camp.
create function public.action_porte(p_expedition_id uuid, p_ouverte boolean)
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
  update public.expeditions set gate_open = p_ouverte where id = p_expedition_id;
  perform public._log(m, 'porte', jsonb_build_object('ouverte', p_ouverte));
end;
$$;

-- Droits : les outils internes ne sont pas appelables par les clients ;
-- les actions sont réservées aux joueurs connectés.
revoke execute on function public._acting_member(uuid) from public;
revoke execute on function public._spend_ap(public.expedition_members, int) from public;
revoke execute on function public._require_camp(public.expedition_members) from public;
revoke execute on function public._bag_count(public.expedition_members) from public;
revoke execute on function public._bag_add(public.expedition_members, text, int) from public;
revoke execute on function public._log(public.expedition_members, text, jsonb) from public;
revoke execute on function public.action_rejoindre(uuid, text) from public;
revoke execute on function public.action_deplacer(uuid, int, int) from public;
revoke execute on function public.action_fouiller(uuid) from public;
revoke execute on function public.action_recolter(uuid) from public;
revoke execute on function public.action_deposer(uuid, text, int) from public;
revoke execute on function public.action_prendre(uuid, text, int) from public;
revoke execute on function public.action_manger(uuid) from public;
revoke execute on function public.action_boire(uuid) from public;
revoke execute on function public.action_porte(uuid, boolean) from public;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke execute on function public._acting_member(uuid) from anon, authenticated;
    revoke execute on function public._spend_ap(public.expedition_members, int) from anon, authenticated;
    revoke execute on function public._require_camp(public.expedition_members) from anon, authenticated;
    revoke execute on function public._bag_count(public.expedition_members) from anon, authenticated;
    revoke execute on function public._bag_add(public.expedition_members, text, int) from anon, authenticated;
    revoke execute on function public._log(public.expedition_members, text, jsonb) from anon, authenticated;

    revoke execute on function public.action_rejoindre(uuid, text) from anon;
    revoke execute on function public.action_deplacer(uuid, int, int) from anon;
    revoke execute on function public.action_fouiller(uuid) from anon;
    revoke execute on function public.action_recolter(uuid) from anon;
    revoke execute on function public.action_deposer(uuid, text, int) from anon;
    revoke execute on function public.action_prendre(uuid, text, int) from anon;
    revoke execute on function public.action_manger(uuid) from anon;
    revoke execute on function public.action_boire(uuid) from anon;
    revoke execute on function public.action_porte(uuid, boolean) from anon;

    grant execute on function public.action_rejoindre(uuid, text) to authenticated;
    grant execute on function public.action_deplacer(uuid, int, int) to authenticated;
    grant execute on function public.action_fouiller(uuid) to authenticated;
    grant execute on function public.action_recolter(uuid) to authenticated;
    grant execute on function public.action_deposer(uuid, text, int) to authenticated;
    grant execute on function public.action_prendre(uuid, text, int) to authenticated;
    grant execute on function public.action_manger(uuid) to authenticated;
    grant execute on function public.action_boire(uuid) to authenticated;
    grant execute on function public.action_porte(uuid, boolean) to authenticated;
  end if;
end;
$$;

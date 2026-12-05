-- Maddie : progression entre parties.
-- XP de métier (1 à 50) et renom du compte (1 à 100), succès à paliers (titres, renom, écus,
-- déblocages), bonus des paliers de métier, améliorations du compte et actions d'éclat.
-- Voir docs/game-design.md, section Progression.

insert into public.balance (key, value, description) values
  ('xp_per_night', 10, 'XP de métier et renom par nuit survécue'),
  ('xp_end_bonus', 0.5, 'XP en plus (part de l''XP de l''expédition) pour qui tient jusqu''au bout ou rentre par retraite'),
  ('role_xp_base', 40, 'XP du niveau de métier L à L+1 : base + pente × L'),
  ('role_xp_slope', 2, 'Pente de la courbe d''XP de métier'),
  ('account_xp_base', 50, 'Renom du niveau de compte L à L+1 : base + pente × L'),
  ('account_xp_slope', 4, 'Pente de la courbe de renom'),
  ('fury_deaths', 3, 'Morts cumulés pour qu''une nuit compte comme « face à la fureur »'),
  ('fortify_defense', 5, 'Bâtisseur niveau 50 : défense de « fortifier » pour la nuit'),
  ('fortify_cost', 1, 'PA pour fortifier'),
  ('rampart_defense', 30, 'Garde niveau 50 : défense du dernier rempart'),
  ('second_wind_ap', 3, 'Action d''éclat « second souffle » : PA rendus');

-- ---------------------------------------------------------------------------
-- Données de progression

alter table public.profiles
  add column renom int not null default 0 check (renom >= 0),
  add column title text,
  add column depart text[] not null default '{}',   -- objets de départ choisis
  add column bonus_eclat int not null default 0;     -- actions d'éclat en plus pour la prochaine expédition

create table public.player_roles (
  player_id uuid not null references public.profiles (id) on delete cascade,
  role text not null check (role in ('eclaireur', 'batisseur', 'artisan', 'garde', 'intendant')),
  xp int not null default 0 check (xp >= 0),
  primary key (player_id, role)
);

alter table public.expedition_members
  add column xp_earned int not null default 0,
  add column perks_day text[] not null default '{}',   -- compétences utilisées aujourd'hui
  add column perks_exp text[] not null default '{}',   -- compétences utilisées dans l'expédition
  add column eclats_left int not null default 0;

alter table public.expeditions
  add column night_defense int not null default 0,     -- défense en plus pour la nuit qui vient
  add column no_hunger_tonight boolean not null default false;

-- Niveaux --------------------------------------------------------------------

-- XP totale pour atteindre le niveau L : somme des marches base + pente × k, k de 1 à L-1.
create function public.role_xp_for(p_level int)
returns int
language sql
immutable
set search_path = ''
as $$
  select (40 * (p_level - 1) + (p_level - 1) * p_level)::int;
$$;

create function public.account_xp_for(p_level int)
returns int
language sql
immutable
set search_path = ''
as $$
  select (50 * (p_level - 1) + 2 * (p_level - 1) * p_level)::int;
$$;

create function public.role_level_of(p_xp int)
returns int
language sql
immutable
set search_path = ''
as $$
  select max(l)::int from generate_series(1, 50) l where public.role_xp_for(l) <= p_xp;
$$;

create function public.account_level_of(p_renom int)
returns int
language sql
immutable
set search_path = ''
as $$
  select max(l)::int from generate_series(1, 100) l where public.account_xp_for(l) <= p_renom;
$$;

create function public.role_level(p_player_id uuid, p_role text)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select public.role_level_of(coalesce(
    (select xp from public.player_roles where player_id = p_player_id and role = p_role), 0));
$$;

create function public.account_level(p_player_id uuid)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select public.account_level_of(coalesce((select renom from public.profiles where id = p_player_id), 0));
$$;

-- Vrai si le membre joue ce rôle à ce niveau ou plus.
create function public._perk(p_member public.expedition_members, p_role text, p_level int)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_member.role = p_role and public.role_level(p_member.player_id, p_role) >= p_level;
$$;

-- Note une compétence à usage limité (par jour ou par expédition), ou lève une erreur si déjà utilisée.
create function public._use_perk(p_member public.expedition_members, p_code text, p_per_day boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_per_day and p_code = any (p_member.perks_day) then
    raise exception 'Déjà utilisé aujourd''hui';
  end if;
  if not p_per_day and p_code = any (p_member.perks_exp) then
    raise exception 'Déjà utilisé dans cette expédition';
  end if;
  update public.expedition_members
  set perks_day = case when p_per_day then perks_day || p_code else perks_day end,
      perks_exp = case when p_per_day then perks_exp else perks_exp || p_code end
  where expedition_id = p_member.expedition_id and player_id = p_member.player_id;
end;
$$;

-- Vrai si la compétence n'a pas encore servi (sans la consommer).
create function public._perk_free(p_member public.expedition_members, p_code text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select not (p_code = any (p_member.perks_day));
$$;

-- ---------------------------------------------------------------------------
-- Succès

create table public.achievements (
  code text primary key,
  nom text not null,
  description text not null,
  sort int not null
);

create table public.achievement_tiers (
  code text not null references public.achievements (code),
  tier int not null check (tier between 1 and 4),
  threshold int not null check (threshold > 0),
  title text not null,
  renom int not null default 0,
  ecus int not null default 0,
  unlock text,               -- amélioration débloquée (objet de départ en plus)
  primary key (code, tier)
);

insert into public.achievements (code, nom, description, sort) values
  ('nuits', 'Nuits survécues', 'Survivre à une nuit', 1),
  ('jusqu_au_bout', 'Jusqu''au bout', 'Tenir une expédition jusqu''à son dernier jour', 2),
  ('retraites', 'Repli en ordre', 'Rentrer par une retraite', 3),
  ('gardes', 'Rempart vivant', 'Survivre à une nuit de garde', 4),
  ('chantiers', 'Maître d''œuvre', 'Terminer un chantier', 5),
  ('fouilles', 'Fouineur', 'Fouiller une case', 6),
  ('rare', 'Cœur du gisement', 'Récolter la ressource rare', 7),
  ('sans_perte', 'Aucune perte', 'Finir une expédition sans aucun mort', 8),
  ('fureur', 'Face à la fureur', 'Survivre à une nuit avec au moins 3 morts dans le camp', 9),
  ('dernier_debout', 'Dernier debout', 'Être le seul survivant d''une nuit', 10),
  ('collection', 'Collectionneur', 'Posséder tous les trophées d''une zone', 11),
  ('fondateur', 'Fondateur', 'Diriger une guilde qui atteint 10 membres', 12),
  ('metiers', 'Les cinq voies', 'Monter un métier au niveau 10', 13);

insert into public.achievement_tiers (code, tier, threshold, title, renom, ecus, unlock) values
  ('nuits', 1, 1, 'Rescapé', 20, 0, null),
  ('nuits', 2, 10, 'Endurci', 50, 0, null),
  ('nuits', 3, 50, 'Vétéran des nuits', 0, 50, null),
  ('nuits', 4, 200, 'Celui qui ne dort pas', 0, 100, null),
  ('jusqu_au_bout', 1, 1, 'Tenace', 50, 20, null),
  ('jusqu_au_bout', 2, 5, 'Inébranlable', 100, 50, null),
  ('jusqu_au_bout', 3, 20, 'Pilier des expéditions', 0, 150, null),
  ('retraites', 1, 1, 'Prudent', 20, 0, null),
  ('retraites', 2, 5, 'Stratège du repli', 50, 30, null),
  ('retraites', 3, 20, 'Maître du repli', 0, 80, null),
  ('gardes', 1, 1, 'Sentinelle', 20, 0, null),
  ('gardes', 2, 5, 'Veilleur', 50, 0, null),
  ('gardes', 3, 20, 'Rempart vivant', 0, 50, 'ration_depart'),
  ('gardes', 4, 100, 'Mur de chair', 0, 100, null),
  ('chantiers', 1, 1, 'Manœuvre', 20, 0, null),
  ('chantiers', 2, 5, 'Charpentier', 50, 0, null),
  ('chantiers', 3, 15, 'Maître d''œuvre', 0, 50, 'planche_depart'),
  ('chantiers', 4, 50, 'Bâtisseur de bastions', 0, 100, null),
  ('fouilles', 1, 10, 'Curieux', 20, 0, null),
  ('fouilles', 2, 100, 'Fouineur', 50, 0, 'eau_depart'),
  ('fouilles', 3, 500, 'Pilleur de ruines', 0, 50, null),
  ('fouilles', 4, 2000, 'Rien ne m''échappe', 0, 100, null),
  ('rare', 1, 1, 'Prospecteur', 20, 0, null),
  ('rare', 2, 20, 'Mineur de fond', 50, 0, null),
  ('rare', 3, 100, 'Cœur du gisement', 0, 80, null),
  ('sans_perte', 1, 1, 'Sans perte', 50, 20, null),
  ('sans_perte', 2, 3, 'Gardien des siens', 100, 50, null),
  ('sans_perte', 3, 10, 'Nul ne reste en arrière', 0, 150, null),
  ('fureur', 1, 1, 'Face à la fureur', 30, 0, null),
  ('fureur', 2, 5, 'Insoumis', 60, 30, null),
  ('fureur', 3, 20, 'Défi aux morts', 0, 100, null),
  ('dernier_debout', 1, 1, 'Dernier debout', 50, 30, null),
  ('dernier_debout', 2, 3, 'Increvable', 100, 60, null),
  ('dernier_debout', 3, 10, 'Légende des ruines', 0, 150, null),
  ('collection', 1, 1, 'Collectionneur', 50, 30, null),
  ('collection', 2, 2, 'Conservateur', 100, 60, null),
  ('fondateur', 1, 1, 'Fondateur', 100, 50, null),
  ('metiers', 1, 1, 'Spécialiste', 50, 0, null),
  ('metiers', 2, 3, 'Polyvalent', 100, 30, null),
  ('metiers', 3, 5, 'Les cinq voies', 200, 100, null);

create table public.player_counters (
  player_id uuid not null references public.profiles (id) on delete cascade,
  counter text not null references public.achievements (code),
  value int not null default 0,
  primary key (player_id, counter)
);

create table public.player_achievements (
  player_id uuid not null references public.profiles (id) on delete cascade,
  code text not null,
  tier int not null,
  obtained_at timestamptz not null default now(),
  primary key (player_id, code, tier),
  foreign key (code, tier) references public.achievement_tiers (code, tier)
);

-- Fait avancer un compteur de succès et donne les paliers atteints (titre, renom, écus).
create function public._progress(p_player_id uuid, p_counter text, p_n int default 1)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old int;
  v_new int;
  t record;
begin
  if p_player_id is null or p_n <= 0 then
    return;
  end if;
  insert into public.player_counters (player_id, counter, value) values (p_player_id, p_counter, p_n)
  on conflict (player_id, counter) do update set value = public.player_counters.value + p_n
  returning value into v_new;
  v_old := v_new - p_n;

  for t in
    select * from public.achievement_tiers
    where code = p_counter and threshold > v_old and threshold <= v_new
    order by tier
  loop
    insert into public.player_achievements (player_id, code, tier) values (p_player_id, t.code, t.tier)
    on conflict do nothing;
    update public.profiles set renom = renom + t.renom, ecus = ecus + t.ecus where id = p_player_id;
  end loop;
end;
$$;

-- Ajoute de l'XP au métier joué et au renom (ou en retire, pour un renvoi).
create function public._add_xp(p_player_id uuid, p_role text, p_amount int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before int;
  v_after int;
begin
  if p_amount = 0 then
    return;
  end if;
  v_before := public.role_level(p_player_id, p_role);
  insert into public.player_roles (player_id, role, xp) values (p_player_id, p_role, greatest(p_amount, 0))
  on conflict (player_id, role) do update set xp = greatest(public.player_roles.xp + p_amount, 0);
  update public.profiles set renom = greatest(renom + p_amount, 0) where id = p_player_id;
  v_after := public.role_level(p_player_id, p_role);
  if v_before < 10 and v_after >= 10 then
    perform public._progress(p_player_id, 'metiers');
  end if;
end;
$$;

-- Chantier terminé : compté par le journal.
create function public._journal_progress()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.kind = 'construction' then
    perform public._progress(new.player_id, 'chantiers');
  end if;
  return new;
end;
$$;

create trigger journal_succes
  after insert on public.journal
  for each row
  when (new.kind = 'construction')
  execute function public._journal_progress();

-- ---------------------------------------------------------------------------
-- Améliorations du compte

create function public._bag_capacity(p_member public.expedition_members)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select (public.balance_value('bag_capacity')
          + case when public.account_level(p_member.player_id) >= 10 then 1 else 0 end
          + case when public.account_level(p_member.player_id) >= 50 then 1 else 0 end
          + case when public._perk(p_member, 'eclaireur', 40) then 1 else 0 end)::int;
$$;

create function public._account_eclats(p_player_id uuid)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select case when public.account_level(p_player_id) >= 75 then 3
              when public.account_level(p_player_id) >= 40 then 2
              when public.account_level(p_player_id) >= 20 then 1 else 0 end;
$$;

-- Objets de départ : ceux choisis (1 au niveau 15, 2 au niveau 30) et ceux des succès.
create function public._starting_items(p_player_id uuid)
returns text[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select (p.depart)[1:case when public.account_level(p.id) >= 30 then 2
                                            when public.account_level(p.id) >= 15 then 1 else 0 end]
                   from public.profiles p where p.id = p_player_id), '{}')
         || coalesce((select array_agg(replace(t.unlock, '_depart', '') order by t.unlock)
                      from public.player_achievements a
                      join public.achievement_tiers t on t.code = a.code and t.tier = a.tier
                      where a.player_id = p_player_id and t.unlock is not null), '{}');
$$;

-- Au départ d'une expédition : objets de départ dans le sac, actions d'éclat.
create function public._expedition_departure()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_item text;
begin
  for r in select player_id from public.expedition_members where expedition_id = new.id loop
    foreach v_item in array public._starting_items(r.player_id) loop
      insert into public.inventory (expedition_id, player_id, resource, quantity)
      values (new.id, r.player_id, v_item, 1)
      on conflict (expedition_id, player_id, resource) do update set quantity = public.inventory.quantity + 1;
    end loop;
    update public.expedition_members
    set eclats_left = public._account_eclats(r.player_id)
                      + (select bonus_eclat from public.profiles where id = r.player_id)
    where expedition_id = new.id and player_id = r.player_id;
    update public.profiles set bonus_eclat = 0 where id = r.player_id;
  end loop;
  return new;
end;
$$;

create trigger expedition_depart
  after update of status on public.expeditions
  for each row
  when (new.status = 'en_cours' and old.status = 'inscription')
  execute function public._expedition_departure();

-- Le joueur choisit son titre (parmi ses succès, ou « Légende » au niveau 100).
create function public.profil_choisir_titre(p_title text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  if public.account_level(auth.uid()) < 5 then
    raise exception 'Les titres se débloquent au niveau 5 du compte';
  end if;
  if p_title is not null
     and not exists (select 1 from public.player_achievements a
                     join public.achievement_tiers t on t.code = a.code and t.tier = a.tier
                     where a.player_id = auth.uid() and t.title = p_title)
     and not (p_title = 'Légende' and public.account_level(auth.uid()) >= 100) then
    raise exception 'Titre non obtenu';
  end if;
  update public.profiles set title = p_title where id = auth.uid();
end;
$$;

-- Le joueur choisit ses objets de départ.
create function public.profil_choisir_depart(p_items text[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_slots int;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  v_slots := case when public.account_level(auth.uid()) >= 30 then 2
                  when public.account_level(auth.uid()) >= 15 then 1 else 0 end;
  if coalesce(array_length(p_items, 1), 0) > v_slots then
    raise exception 'Vous avez droit à % objet(s) de départ', v_slots;
  end if;
  if exists (select 1 from unnest(p_items) i where i not in ('eau', 'ration', 'planche')) then
    raise exception 'Objets de départ possibles : eau, ration, planche';
  end if;
  update public.profiles set depart = coalesce(p_items, '{}') where id = auth.uid();
end;
$$;

-- ---------------------------------------------------------------------------
-- Actions de la journée, avec les bonus de métier

create or replace function public._bag_add(p_member public.expedition_members, p_resource text, p_qty int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_have int;
begin
  if p_qty > 0 then
    if public._bag_count(p_member) + p_qty > public._bag_capacity(p_member) then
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

-- Éclaireur : 2 déplacements gratuits, 3 au niveau 10.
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

  v_free := m.role = 'eclaireur' and m.free_moves_used < public.balance_value('scout_free_moves')
            + case when public._perk(m, 'eclaireur', 10) then 1 else 0 end;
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

-- Fouille commune : coût en PA, chance de trouver, case épuisée permise (éclaireur 30, une fois par jour).
create function public._fouiller(m public.expedition_members, p_cost int, p_chance numeric)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_zone text;
  v_left int;
  v_total int;
  v_roll numeric;
  v_found text;
  v_ap int;
begin
  if (m.pos_x, m.pos_y) = (0, 0) then
    raise exception 'Rien à fouiller au camp';
  end if;
  if public._bag_count(m) >= public._bag_capacity(m) then
    raise exception 'Votre sac est plein';
  end if;

  insert into public.tiles (expedition_id, x, y, searches_left)
  values (m.expedition_id, m.pos_x, m.pos_y, public.balance_value('tile_searches')::int)
  on conflict do nothing;

  select searches_left into v_left
  from public.tiles
  where expedition_id = m.expedition_id and x = m.pos_x and y = m.pos_y
  for update;
  if v_left <= 0 then
    if public._perk(m, 'eclaireur', 30) and public._perk_free(m, 'case_epuisee') then
      perform public._use_perk(m, 'case_epuisee', true);
      v_left := 1;
    else
      raise exception 'Cette case est épuisée';
    end if;
  else
    update public.tiles set searches_left = searches_left - 1
    where expedition_id = m.expedition_id and x = m.pos_x and y = m.pos_y;
  end if;

  v_ap := public._spend_ap(m, p_cost);

  if random() < p_chance then
    select zone into v_zone from public.expeditions where id = m.expedition_id;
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

  perform public._progress(m.player_id, 'fouilles');
  return jsonb_build_object('trouve', v_found, 'fouilles_restantes', greatest(v_left - 1, 0), 'pa', v_ap);
end;
$$;

-- Éclaireur 20 : +10 % de chance de trouver.
create or replace function public.action_fouiller(p_expedition_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype := public._acting_member(p_expedition_id);
begin
  return public._fouiller(m, public.balance_value('search_cost')::int,
    least(public.balance_value('search_find_chance')
          + case when public._perk(m, 'eclaireur', 20) then 0.1 else 0 end, 1));
end;
$$;

create or replace function public.action_recolter(p_expedition_id uuid)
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
  perform public._progress(m.player_id, 'rare');

  return jsonb_build_object('recolte', v_rare, 'pa', v_ap);
end;
$$;

-- Prendre dans la réserve. Intendant 20 : vivres, eau et rations ne comptent pas dans la limite.
-- Compte niveau 60 : une prise de plus par jour.
create or replace function public.action_prendre(p_expedition_id uuid, p_resource text, p_qty int)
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
  v_free boolean;
begin
  m := public._acting_member(p_expedition_id);
  perform public._require_camp(m);
  if p_qty <= 0 then
    raise exception 'Quantité invalide';
  end if;

  v_free := p_resource in ('vivres', 'eau', 'ration') and public._perk(m, 'intendant', 20);
  if not v_free then
    select day into v_day from public.expeditions where id = p_expedition_id;
    select coalesce(sum((details->>'quantite')::int), 0) into v_taken
    from public.journal
    where expedition_id = p_expedition_id and player_id = m.player_id
      and day = v_day and kind = 'retrait' and not coalesce((details->>'libre')::boolean, false);
    if v_taken + p_qty > (public.balance_value('take_limit_per_day')
                          + (case when public.account_level(m.player_id) >= 60 then 1 else 0 end)) then
      raise exception 'Limite de retrait du jour atteinte';
    end if;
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

  perform public._log(m, 'retrait', jsonb_build_object('ressource', p_resource, 'quantite', p_qty, 'libre', v_free));
end;
$$;

-- Retire un matériau de la ressource la plus coûteuse d'une liste de coûts.
create function public._cost_minus_one(p_cost jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    (select case when c.value::int <= 1 then p_cost - c.key
                 else jsonb_set(p_cost, array[c.key], to_jsonb(c.value::int - 1)) end
     from jsonb_each_text(p_cost) c order by c.value::int desc, c.key limit 1),
    p_cost);
$$;

-- Chantiers. Bâtisseur 10 : 1 PA offert par jour. 20 : +10 % de défense. 30 : un lancement par jour
-- coûte un matériau de moins. 40 : 3 points d'avancement par PA.
create or replace function public.action_chantier(p_expedition_id uuid, p_code text, p_pa int)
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

  if v_built then
    v_defense := case when public._perk(m, 'batisseur', 20) then ceil(t.defense * 1.1)::int else t.defense end;
    update public.expeditions set defense = defense + v_defense where id = p_expedition_id;
    perform public._log(m, 'construction', jsonb_build_object('chantier', p_code, 'defense', v_defense));
  end if;

  return jsonb_build_object('progression', v_progress, 'requis', t.ap_required, 'termine', v_built, 'pa', v_ap);
end;
$$;

-- Recettes avancées (artisan 40) et équipement (artisan 50, va au coffre du joueur).
alter table public.recipes add column artisan_level int not null default 0;
alter table public.item_types drop constraint item_types_kind_check;
alter table public.item_types add constraint item_types_kind_check
  check (kind in ('trophee', 'trouvaille', 'equipement'));

insert into public.item_types (code, nom, kind, zone, value) values
  ('lame_ouvragee', 'Lame ouvragée', 'equipement', null, 40),
  ('cape_de_veilleur', 'Cape de veilleur', 'equipement', null, 40);

insert into public.recipes (code, nom, workshop, inputs, output, quantity, artisan_level) values
  ('barricade', 'Barricade', 'etabli', '{"planche": 2, "fer": 1}', 'defense', 6, 40),
  ('conserves', 'Conserves', 'cuisine', '{"vivres": 2, "eau": 1}', 'ration', 4, 40),
  ('lame_ouvragee', 'Lame ouvragée', 'etabli', '{"fer": 2, "planche": 1}', 'lame_ouvragee', 1, 50),
  ('cape_de_veilleur', 'Cape de veilleur', 'etabli', '{"tissu": 2, "corde": 1}', 'cape_de_veilleur', 1, 50);

-- Fabriquer. Artisan 10 : +1 objet une fois par jour. 20 : sans l'atelier. 30 : une recette par jour
-- coûte un matériau de moins. Intendant : rations en plus (+2 de plus au niveau 10).
create or replace function public.action_fabriquer(p_expedition_id uuid, p_recipe text)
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
  v_inputs jsonb;
begin
  m := public._acting_member(p_expedition_id);
  perform public._require_camp(m);

  select * into r from public.recipes where code = p_recipe;
  if not found then
    raise exception 'Recette inconnue : %', p_recipe;
  end if;
  if r.artisan_level > 0 and not public._perk(m, 'artisan', r.artisan_level) then
    raise exception 'Recette réservée aux artisans de niveau %', r.artisan_level;
  end if;
  if not public._is_built(p_expedition_id, r.workshop) and not public._perk(m, 'artisan', 20) then
    raise exception 'Il faut d''abord construire : %', r.workshop;
  end if;

  v_cost := case when m.role = 'artisan'
              then public.balance_value('artisan_craft_cost')
              else public.balance_value('craft_cost') end;
  v_inputs := r.inputs;
  if public._perk(m, 'artisan', 30) and public._perk_free(m, 'recette_econome') then
    v_inputs := public._cost_minus_one(v_inputs);
    perform public._use_perk(m, 'recette_econome', true);
    select * into m from public.expedition_members where expedition_id = m.expedition_id and player_id = m.player_id;
  end if;
  perform public._stock_consume(p_expedition_id, v_inputs);
  v_ap := public._spend_ap(m, v_cost);

  v_qty := r.quantity;
  if r.output = 'ration' and m.role = 'intendant' then
    v_qty := v_qty + public.balance_value('steward_ration_bonus')::int
             + case when public._perk(m, 'intendant', 10) then 2 else 0 end;
  end if;
  if public._perk(m, 'artisan', 10) and public._perk_free(m, 'objet_en_plus')
     and r.output not in (select code from public.item_types) then
    v_qty := v_qty + 1;
    perform public._use_perk(m, 'objet_en_plus', true);
  end if;

  if r.output = 'defense' then
    update public.expeditions set defense = defense + v_qty where id = p_expedition_id;
  elsif exists (select 1 from public.item_types where code = r.output) then
    perform public._item_add(m.player_id, r.output, v_qty);
  else
    perform public._stock_add(p_expedition_id, r.output, v_qty);
  end if;

  perform public._log(m, 'fabrication', jsonb_build_object('recette', p_recipe, 'quantite', v_qty));
  return jsonb_build_object('produit', r.output, 'quantite', v_qty, 'pa', v_ap);
end;
$$;

-- Monter la garde. Garde 20 : sans PA.
create or replace function public.action_garde(p_expedition_id uuid)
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
  if not public._perk(m, 'garde', 20) then
    perform public._spend_ap(m, public.balance_value('guard_cost')::int);
  end if;
  update public.expedition_members set on_guard = true
  where expedition_id = p_expedition_id and player_id = m.player_id;
  perform public._log(m, 'garde', '{}'::jsonb);
end;
$$;

-- Compétences de métier au niveau 40 et 50 (à usage limité).
create function public.action_competence(p_expedition_id uuid, p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype := public._acting_member(p_expedition_id);
begin
  case p_code
    when 'retour_camp' then
      if not public._perk(m, 'eclaireur', 50) then raise exception 'Réservé aux éclaireurs de niveau 50'; end if;
      perform public._use_perk(m, p_code, true);
      perform public._spend_ap(m, 1);
      update public.expedition_members set pos_x = 0, pos_y = 0
      where expedition_id = p_expedition_id and player_id = m.player_id;
    when 'fortifier' then
      if not public._perk(m, 'batisseur', 50) then raise exception 'Réservé aux bâtisseurs de niveau 50'; end if;
      perform public._require_camp(m);
      perform public._use_perk(m, p_code, true);
      perform public._spend_ap(m, public.balance_value('fortify_cost')::int);
      update public.expeditions set night_defense = night_defense + public.balance_value('fortify_defense')::int
      where id = p_expedition_id;
    when 'dernier_rempart' then
      if not public._perk(m, 'garde', 50) then raise exception 'Réservé aux gardes de niveau 50'; end if;
      perform public._require_camp(m);
      perform public._use_perk(m, p_code, false);
      update public.expeditions set night_defense = night_defense + public.balance_value('rampart_defense')::int
      where id = p_expedition_id;
    when 'reserves' then
      if not public._perk(m, 'intendant', 40) then raise exception 'Réservé aux intendants de niveau 40'; end if;
      perform public._use_perk(m, p_code, false);
      update public.expeditions set no_hunger_tonight = true where id = p_expedition_id;
    when 'festin' then
      if not public._perk(m, 'intendant', 50) then raise exception 'Réservé aux intendants de niveau 50'; end if;
      perform public._require_camp(m);
      perform public._use_perk(m, p_code, false);
      update public.expedition_members set action_points = action_points + 1
      where expedition_id = p_expedition_id and alive;
    else
      raise exception 'Compétence inconnue : %', p_code;
  end case;
  perform public._log(m, 'competence', jsonb_build_object('code', p_code));
  return jsonb_build_object('code', p_code);
end;
$$;

-- Actions d'éclat (améliorations du compte).
create function public.action_eclat(p_expedition_id uuid, p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype := public._acting_member(p_expedition_id);
  v_res jsonb := '{}'::jsonb;
begin
  if m.eclats_left <= 0 then
    raise exception 'Plus d''action d''éclat pour cette expédition';
  end if;
  case p_code
    when 'second_souffle' then
      update public.expedition_members set action_points = action_points + public.balance_value('second_wind_ap')::int
      where expedition_id = p_expedition_id and player_id = m.player_id;
    when 'retour_eclair' then
      update public.expedition_members set pos_x = 0, pos_y = 0
      where expedition_id = p_expedition_id and player_id = m.player_id;
    when 'veille' then
      perform public._require_camp(m);
      if m.on_guard then raise exception 'Vous montez déjà la garde'; end if;
      update public.expedition_members set on_guard = true
      where expedition_id = p_expedition_id and player_id = m.player_id;
      perform public._log(m, 'garde', '{}'::jsonb);
    when 'fouille_sure' then
      v_res := public._fouiller(m, 0, 1);
    else
      raise exception 'Action d''éclat inconnue : %', p_code;
  end case;
  update public.expedition_members set eclats_left = eclats_left - 1
  where expedition_id = p_expedition_id and player_id = m.player_id;
  perform public._log(m, 'eclat', jsonb_build_object('code', p_code));
  return v_res || jsonb_build_object('code', p_code, 'restantes', m.eclats_left - 1);
end;
$$;

-- ---------------------------------------------------------------------------
-- Nuit : bonus de défense, XP, succès

create or replace function public.resolve_night(p_expedition_id uuid, p_day int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  exp public.expeditions%rowtype;
  v_yes int;
  v_alive int;
  v_res jsonb;
  v_extra int;
  v_guards uuid[];
  v_before uuid[];
  v_survivors uuid[];
  v_fury boolean;
  r record;
begin
  select * into exp from public.expeditions where id = p_expedition_id for update;
  if not found or exp.status <> 'en_cours' or exp.day <> p_day then
    return null;
  end if;

  select count(*) filter (where retreat_vote), count(*) into v_yes, v_alive
  from public.expedition_members where expedition_id = p_expedition_id and alive;

  -- Plus de la moitié des vivants veut rentrer : départ avant l'attaque.
  if v_alive > 0 and v_yes * 2 > v_alive then
    insert into public.journal (expedition_id, day, kind, details)
    values (p_expedition_id, p_day, 'fin',
            jsonb_build_object('raison', 'retraite', 'survivants', v_alive, 'pour', v_yes));
    update public.expeditions set status = 'terminee' where id = p_expedition_id;
    return jsonb_build_object('statut', 'terminee', 'retraite', true, 'survivants', v_alive);
  end if;

  -- Défense en plus pour cette nuit : compétences, et gardes de métier
  -- (garde 10 : +2, garde 30 : +5, garde 40 : +5 de plus, soit une victime de moins).
  select coalesce(array_agg(player_id), '{}') into v_before
  from public.expedition_members where expedition_id = p_expedition_id and alive;
  select coalesce(array_agg(player_id), '{}') into v_guards
  from public.expedition_members where expedition_id = p_expedition_id and alive and on_guard;
  select exp.night_defense + coalesce(sum(
           case when public._perk(m, 'garde', 30) then 5 when public._perk(m, 'garde', 10) then 2 else 0 end
           + case when public._perk(m, 'garde', 40) then public.balance_value('overflow_per_victim') else 0 end), 0)::int
  into v_extra
  from public.expedition_members m
  where m.expedition_id = p_expedition_id and m.alive and m.on_guard;

  update public.expeditions set defense = defense + v_extra where id = p_expedition_id;
  if exp.no_hunger_tonight then
    update public.expedition_members set ate_today = true where expedition_id = p_expedition_id and alive;
  end if;

  v_res := public._resolve_night_core(p_expedition_id, p_day);

  update public.expeditions
  set defense = defense - v_extra, night_defense = 0, no_hunger_tonight = false
  where id = p_expedition_id;

  -- Renvoyés pour inactivité : ils perdent l'XP gagnée dans l'expédition.
  for r in
    select m.player_id, m.role, m.xp_earned from public.expedition_members m
    join public.journal j on j.expedition_id = m.expedition_id and j.player_id = m.player_id
    where m.expedition_id = p_expedition_id and j.kind = 'renvoi' and j.day = p_day
  loop
    perform public._add_xp(r.player_id, r.role, -r.xp_earned);
    update public.expedition_members set xp_earned = 0
    where expedition_id = p_expedition_id and player_id = r.player_id;
  end loop;

  -- Survivants de la nuit : XP et succès.
  select coalesce(array_agg(player_id), '{}') into v_survivors
  from public.expedition_members where expedition_id = p_expedition_id and alive;
  v_fury := public.deaths_so_far(p_expedition_id) >= public.balance_value('fury_deaths');
  for r in
    select player_id, role from public.expedition_members
    where expedition_id = p_expedition_id and alive
  loop
    perform public._add_xp(r.player_id, r.role, public.balance_value('xp_per_night')::int);
    update public.expedition_members set xp_earned = xp_earned + public.balance_value('xp_per_night')::int
    where expedition_id = p_expedition_id and player_id = r.player_id;
    perform public._progress(r.player_id, 'nuits');
    if r.player_id = any (v_guards) then
      perform public._progress(r.player_id, 'gardes');
    end if;
    if v_fury then
      perform public._progress(r.player_id, 'fureur');
    end if;
  end loop;

  -- Seul survivant d'une nuit : succès rare et une action d'éclat de plus à la prochaine expédition.
  if cardinality(v_survivors) = 1 and cardinality(v_before) > 1 then
    perform public._progress(v_survivors[1], 'dernier_debout');
    update public.profiles set bonus_eclat = bonus_eclat + 1 where id = v_survivors[1];
  end if;

  -- Intendant 30 : le puits donne 2 eaux de plus.
  if (v_res->>'statut') = 'en_cours' and public._is_built(p_expedition_id, 'puits')
     and exists (select 1 from public.expedition_members m
                 where m.expedition_id = p_expedition_id and m.alive and public._perk(m, 'intendant', 30)) then
    perform public._stock_add(p_expedition_id, 'eau', 2);
  end if;

  update public.expedition_members set retreat_vote = false, perks_day = '{}'
  where expedition_id = p_expedition_id;
  return v_res;
end;
$$;

-- Fin d'expédition : XP en plus pour qui tient jusqu'au bout ou rentre par retraite, succès.
-- Complète les récompenses de la phase 2 des guildes (trophées, réputation).
create or replace function public._expedition_rewards()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_alive int;
  v_deaths int;
  v_rare int;
  v_reason text;
  v_points int;
  v_trophies int;
  r record;
  v_item text;
  i int;
begin
  select count(*) into v_alive from public.expedition_members where expedition_id = new.id and alive;
  if v_alive = 0 then
    return new;
  end if;
  select details->>'raison' into v_reason from public.journal
  where expedition_id = new.id and kind = 'fin' order by id desc limit 1;
  select count(*) into v_deaths from public.journal where expedition_id = new.id and kind = 'mort';

  v_trophies := greatest(ceil(new.day / public.balance_value('trophy_days'))::int, 1);
  for r in select player_id, role, xp_earned from public.expedition_members where expedition_id = new.id and alive loop
    for i in 1..v_trophies loop
      select code into v_item from public.item_types
      where kind = 'trophee' and zone = new.zone
      order by md5(new.id::text || r.player_id::text || i) limit 1;
      perform public._item_add(r.player_id, v_item, 1);
    end loop;
    if v_reason = 'rapatriement' then
      select code into v_item from public.item_types where kind = 'trouvaille' and zone = new.zone limit 1;
      perform public._item_add(r.player_id, v_item, 1);
      perform public._progress(r.player_id, 'jusqu_au_bout');
    end if;
    if v_reason = 'retraite' then
      perform public._progress(r.player_id, 'retraites');
    end if;
    if v_reason in ('rapatriement', 'retraite') then
      perform public._add_xp(r.player_id, r.role, round(r.xp_earned * public.balance_value('xp_end_bonus'))::int);
    end if;
    if v_deaths = 0 then
      perform public._progress(r.player_id, 'sans_perte');
    end if;
  end loop;

  if new.guild_id is not null then
    select coalesce(sum(q), 0) into v_rare from (
      select s.quantity as q from public.camp_stock s join public.zones z on z.rare_resource = s.resource
      where s.expedition_id = new.id
      union all
      select i2.quantity from public.inventory i2
      join public.expedition_members m on m.expedition_id = i2.expedition_id and m.player_id = i2.player_id
      join public.zones z on z.rare_resource = i2.resource
      where i2.expedition_id = new.id and m.alive) t;
    v_points := (public.balance_value('rep_per_day') * new.day
                 + public.balance_value('rep_per_rare') * v_rare
                 + case when v_deaths = 0 then public.balance_value('rep_no_death_bonus') else 0 end)::int;
    insert into public.guild_reputation (guild_id, expedition_id, points) values (new.guild_id, new.id, v_points);
    update public.guilds set reputation = reputation + v_points where id = new.guild_id;
    perform public._guild_log(new.guild_id, null, 'reputation',
      jsonb_build_object('expedition', new.id, 'points', v_points));
  end if;
  return new;
end;
$$;

-- Collectionneur : posséder tous les trophées d'une zone.
create or replace function public._item_add(p_player_id uuid, p_item text, p_qty int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_zone text;
  v_done int;
begin
  if p_qty < 0 and coalesce((select quantity from public.player_items
                             where player_id = p_player_id and item = p_item), 0) < -p_qty then
    raise exception 'Pas assez de cet objet';
  end if;
  if p_qty < 0 then
    update public.player_items set quantity = quantity + p_qty where player_id = p_player_id and item = p_item;
    return;
  end if;
  insert into public.player_items (player_id, item, quantity) values (p_player_id, p_item, p_qty)
  on conflict (player_id, item) do update set quantity = public.player_items.quantity + excluded.quantity;

  -- Zones dont le joueur possède tous les trophées, comparées au compteur.
  select count(*) into v_done from public.zones z
  where not exists (select 1 from public.item_types t
                    where t.kind = 'trophee' and t.zone = z.zone
                      and not exists (select 1 from public.player_items i
                                      where i.player_id = p_player_id and i.item = t.code and i.quantity > 0));
  v_done := v_done - coalesce((select value from public.player_counters
                               where player_id = p_player_id and counter = 'collection'), 0);
  if v_done > 0 then
    perform public._progress(p_player_id, 'collection', v_done);
  end if;
end;
$$;

-- Fondateur : le chef d'une guilde qui atteint 10 membres.
create or replace function public._guild_add(p_guild_id uuid, p_player_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_left timestamptz;
  v_chef uuid;
begin
  if exists (select 1 from public.guild_members where player_id = p_player_id) then
    raise exception 'Ce joueur est déjà dans une guilde';
  end if;
  select left_guild_at into v_left from public.profiles where id = p_player_id;
  if v_left is not null
     and now() < v_left + make_interval(hours => public.balance_value('guild_leave_cooldown_hours')::int) then
    raise exception 'Ce joueur a quitté une guilde il y a moins de 24 h';
  end if;
  if (select count(*) from public.guild_members where guild_id = p_guild_id) >= public._guild_max_size(p_guild_id) then
    raise exception 'La guilde est complète';
  end if;
  delete from public.guild_requests where player_id = p_player_id;
  insert into public.guild_members (guild_id, player_id, rank) values (p_guild_id, p_player_id, 'membre');
  perform public._guild_log(p_guild_id, p_player_id, 'arrivee');

  if (select count(*) from public.guild_members where guild_id = p_guild_id) = 10 then
    select player_id into v_chef from public.guild_members where guild_id = p_guild_id and rank = 'chef';
    if not exists (select 1 from public.player_counters where player_id = v_chef and counter = 'fondateur') then
      perform public._progress(v_chef, 'fondateur');
    end if;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Lecture pour le client

-- Profil du joueur connecté : niveaux, métiers, succès, améliorations.
create function public.mon_profil()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  p public.profiles%rowtype;
  v_level int;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  select * into p from public.profiles where id = auth.uid();
  v_level := public.account_level_of(p.renom);
  return jsonb_build_object(
    'pseudo', p.pseudo, 'titre', p.title, 'ecus', p.ecus, 'renom', p.renom,
    'niveau', v_level,
    'renom_niveau', public.account_xp_for(v_level),
    'renom_suivant', case when v_level < 100 then public.account_xp_for(v_level + 1) end,
    'eclats', public._account_eclats(p.id), 'bonus_eclat', p.bonus_eclat,
    'depart', to_jsonb(p.depart),
    'depart_places', case when v_level >= 30 then 2 when v_level >= 15 then 1 else 0 end,
    'objets_depart', to_jsonb(public._starting_items(p.id)),
    'metiers', (select jsonb_agg(jsonb_build_object('role', r.role, 'xp', coalesce(pr.xp, 0),
                  'niveau', public.role_level_of(coalesce(pr.xp, 0)),
                  'xp_niveau', public.role_xp_for(public.role_level_of(coalesce(pr.xp, 0))),
                  'xp_suivant', case when public.role_level_of(coalesce(pr.xp, 0)) < 50
                                     then public.role_xp_for(public.role_level_of(coalesce(pr.xp, 0)) + 1) end)
                  order by r.ord)
                from (values ('eclaireur', 1), ('batisseur', 2), ('artisan', 3), ('garde', 4), ('intendant', 5)) r(role, ord)
                left join public.player_roles pr on pr.player_id = p.id and pr.role = r.role),
    'succes', (select jsonb_agg(jsonb_build_object('code', a.code, 'nom', a.nom, 'description', a.description,
                  'valeur', coalesce(c.value, 0),
                  'palier', coalesce((select max(tier) from public.player_achievements pa
                                      where pa.player_id = p.id and pa.code = a.code), 0),
                  'titre', (select t.title from public.player_achievements pa
                            join public.achievement_tiers t on t.code = pa.code and t.tier = pa.tier
                            where pa.player_id = p.id and pa.code = a.code order by pa.tier desc limit 1),
                  'prochain', (select jsonb_build_object('seuil', t.threshold, 'titre', t.title)
                               from public.achievement_tiers t
                               where t.code = a.code and t.threshold > coalesce(c.value, 0)
                               order by t.tier limit 1))
                  order by a.sort)
               from public.achievements a
               left join public.player_counters c on c.player_id = p.id and c.counter = a.code),
    'titres', coalesce((select jsonb_agg(t.title order by t.code, t.tier)
                        from public.player_achievements pa
                        join public.achievement_tiers t on t.code = pa.code and t.tier = pa.tier
                        where pa.player_id = p.id), '[]'::jsonb));
end;
$$;

-- Niveaux de métier de joueurs (pour la liste des membres et le choix du rôle).
create function public.niveaux_joueurs(p_players uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(p.id, jsonb_build_object(
    'niveau', public.account_level_of(p.renom), 'titre', p.title,
    'metiers', coalesce((select jsonb_object_agg(pr.role, public.role_level_of(pr.xp))
                         from public.player_roles pr where pr.player_id = p.id), '{}'::jsonb))), '{}'::jsonb)
  from public.profiles p where p.id = any (p_players);
$$;

-- ---------------------------------------------------------------------------
-- Droits

alter table public.player_roles enable row level security;
alter table public.achievements enable row level security;
alter table public.achievement_tiers enable row level security;
alter table public.player_counters enable row level security;
alter table public.player_achievements enable row level security;

create policy "métiers lisibles" on public.player_roles for select to authenticated using (true);
create policy "succès lisibles" on public.achievements for select to authenticated using (true);
create policy "paliers lisibles" on public.achievement_tiers for select to authenticated using (true);
create policy "compteurs visibles par leur joueur" on public.player_counters for select to authenticated
  using (player_id = auth.uid());
create policy "succès obtenus lisibles" on public.player_achievements for select to authenticated using (true);

do $$
declare
  f text;
begin
  foreach f in array array[
    'public._perk(public.expedition_members, text, int)',
    'public._use_perk(public.expedition_members, text, boolean)',
    'public._perk_free(public.expedition_members, text)',
    'public._progress(uuid, text, int)', 'public._add_xp(uuid, text, int)', 'public._journal_progress()',
    'public._bag_capacity(public.expedition_members)', 'public._account_eclats(uuid)',
    'public._starting_items(uuid)', 'public._expedition_departure()',
    'public._fouiller(public.expedition_members, int, numeric)', 'public._cost_minus_one(jsonb)',
    'public._bag_add(public.expedition_members, text, int)', 'public._item_add(uuid, text, int)',
    'public._guild_add(uuid, uuid)', 'public._expedition_rewards()', 'public.resolve_night(uuid, int)'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke execute on function %s from anon, authenticated', f);
    end if;
  end loop;
  foreach f in array array[
    'public.profil_choisir_titre(text)', 'public.profil_choisir_depart(text[])',
    'public.action_competence(uuid, text)', 'public.action_eclat(uuid, text)',
    'public.mon_profil()', 'public.niveaux_joueurs(uuid[])',
    'public.action_deplacer(uuid, int, int)', 'public.action_fouiller(uuid)', 'public.action_recolter(uuid)',
    'public.action_prendre(uuid, text, int)', 'public.action_chantier(uuid, text, int)',
    'public.action_fabriquer(uuid, text)', 'public.action_garde(uuid)'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke execute on function %s from anon', f);
      execute format('grant execute on function %s to authenticated', f);
    end if;
  end loop;
end;
$$;

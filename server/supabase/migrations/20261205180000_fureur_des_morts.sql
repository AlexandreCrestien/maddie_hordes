-- Maddie : la fureur des morts.
-- Chaque joueur mort (soif, dehors, attaque) rend toutes les attaques suivantes beaucoup plus fortes :
-- +25 % de la force de base par mort, cumulatif. Les joueurs renvoyés pour inactivité ne comptent pas.
-- Les morts de la nuit (soif, dehors) comptent déjà pour l'attaque de cette même nuit.

insert into public.balance (key, value, description) values
  ('death_attack_bonus', 0.25, 'Force d''attaque en plus par joueur mort depuis le début (0,25 = +25 %)');

create function public.deaths_so_far(p_expedition_id uuid)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::int from public.journal
  where expedition_id = p_expedition_id and kind = 'mort';
$$;

-- Force réelle de l'attaque d'une nuit pour une expédition : force de base × (1 + bonus × morts).
create function public.attack_for(p_expedition_id uuid, p_day int)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select round(public.attack_strength(p_day)
    * (1 + public.balance_value('death_attack_bonus') * public.deaths_so_far(p_expedition_id)))::int;
$$;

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

  v_attack := public.attack_for(p_expedition_id, p_day);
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
    'morts_cumules', public.deaths_so_far(p_expedition_id),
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

create or replace function public.prevision_attaque(p_expedition_id uuid)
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
  return public.attack_for(p_expedition_id, v_day);
end;
$$;

revoke execute on function public.deaths_so_far(uuid) from public;
revoke execute on function public.attack_for(uuid, int) from public;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke execute on function public.deaths_so_far(uuid) from anon, authenticated;
    revoke execute on function public.attack_for(uuid, int) from anon, authenticated;
  end if;
end;
$$;

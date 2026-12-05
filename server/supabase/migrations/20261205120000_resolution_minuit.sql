-- Maddie : résolution de minuit.
-- Chaque nuit, pour une expédition en cours : faim et soif, joueurs restés dehors,
-- attaque contre la défense du camp, PA du lendemain, passage au jour suivant ou fin.
-- Le camp est la case (0, 0) de la carte.

-- Valeurs d'équilibrage : à modifier ici (ou par une nouvelle migration), jamais en dur dans le code.
create table public.balance (
  key text primary key,
  value numeric not null,
  description text not null
);

alter table public.balance enable row level security;

create policy "équilibrage lisible par les joueurs connectés"
  on public.balance for select to authenticated using (true);

insert into public.balance (key, value, description) values
  ('ap_per_day', 6, 'Points d''action rendus chaque matin'),
  ('hunger_ap_malus', 1, 'PA en moins le lendemain d''une journée sans manger'),
  ('thirst_ap_malus', 2, 'PA en moins le lendemain d''une journée sans boire'),
  ('thirst_death_days', 2, 'Jours consécutifs sans eau avant la mort'),
  ('wave_base', 10, 'Force de l''attaque de la première nuit'),
  ('wave_per_day', 4, 'Force ajoutée à chaque nuit (croissance linéaire)'),
  ('wave_per_day_squared', 0.5, 'Force ajoutée selon le carré du nombre de nuits passées (accélération)'),
  ('gate_open_defense_factor', 0.25, 'Part de la défense qui compte si la porte est ouverte à minuit'),
  ('overflow_per_victim', 5, 'Points d''attaque non arrêtés qui font une victime de plus');

create function public.balance_value(p_key text)
returns numeric
language plpgsql
stable
set search_path = ''
as $$
declare
  v numeric;
begin
  select value into v from public.balance where key = p_key;
  if v is null then
    raise exception 'Valeur d''équilibrage inconnue : %', p_key;
  end if;
  return v;
end;
$$;

-- Force de l'attaque de la nuit p_day (jour 1 = première nuit).
create function public.attack_strength(p_day int)
returns int
language sql
stable
set search_path = ''
as $$
  select round(
    public.balance_value('wave_base')
    + public.balance_value('wave_per_day') * (p_day - 1)
    + public.balance_value('wave_per_day_squared') * (p_day - 1) * (p_day - 1)
  )::int;
$$;

-- Résout la nuit p_day d'une expédition. Idempotente : ne fait rien (renvoie null)
-- si l'expédition n'est pas en cours ou si la nuit p_day est déjà résolue.
create function public.resolve_night(p_expedition_id uuid, p_day int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  exp public.expeditions%rowtype;
  v_attack int;
  v_defense int;
  v_overflow int;
  v_victims int := 0;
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

  -- 3. L'attaque contre la défense du camp.
  v_attack := public.attack_strength(p_day);
  v_defense := case
    when exp.gate_open then floor(exp.defense * public.balance_value('gate_open_defense_factor'))::int
    else exp.defense
  end;
  v_overflow := greatest(v_attack - v_defense, 0);

  if v_overflow > 0 then
    v_victims := ceil(v_overflow / public.balance_value('overflow_per_victim'))::int;

    -- Tirage déterministe (même expédition, même nuit = mêmes victimes) pour rester rejouable et testable.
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

  -- 4. Matin : PA rendus aux survivants, moins les malus de faim et de soif.
  update public.expedition_members
  set action_points = greatest(
        public.balance_value('ap_per_day')
        - case when days_without_food > 0 then public.balance_value('hunger_ap_malus') else 0 end
        - case when days_without_water > 0 then public.balance_value('thirst_ap_malus') else 0 end,
        0)::int,
      ate_today = false,
      drank_today = false
  where expedition_id = p_expedition_id and alive;

  select count(*) into v_alive
  from public.expedition_members
  where expedition_id = p_expedition_id and alive;

  v_summary := jsonb_build_object(
    'attaque', v_attack,
    'defense', v_defense,
    'porte_ouverte', exp.gate_open,
    'morts_soif', v_dead_thirst,
    'morts_dehors', v_dead_outside,
    'morts_attaque', v_dead_attack,
    'survivants', v_alive
  );

  insert into public.journal (expedition_id, day, kind, details)
  values (p_expedition_id, p_day, 'attaque', v_summary);

  -- 5. Jour suivant, ou fin de l'expédition.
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

-- Démarre une expédition en inscription. En journées réelles (24 h), le jour 1 commence au
-- dernier minuit de Paris, pour que chaque nuit tombe à minuit. En mode test accéléré
-- (journée plus courte), le jour 1 commence maintenant.
create function public.start_expedition(p_expedition_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  exp public.expeditions%rowtype;
begin
  select * into exp from public.expeditions where id = p_expedition_id for update;
  if not found or exp.status <> 'inscription' then
    raise exception 'Expédition introuvable ou déjà lancée';
  end if;
  if not exists (select 1 from public.expedition_members where expedition_id = p_expedition_id) then
    raise exception 'Expédition sans joueur';
  end if;

  update public.expeditions
  set status = 'en_cours',
      day = 1,
      started_at = case
        when exp.day_length >= interval '24 hours' then date_trunc('day', now(), 'Europe/Paris')
        else now()
      end
  where id = p_expedition_id;

  insert into public.journal (expedition_id, day, kind, details)
  values (p_expedition_id, 1, 'depart', jsonb_build_object('zone', exp.zone));
end;
$$;

-- Résout toutes les nuits arrivées à échéance. Appelée chaque minute par Supabase Cron.
-- La nuit du jour N tombe à started_at + N × day_length.
create function public.resolve_due_nights()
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
    if public.resolve_night(r.id, r.day) is not null then
      n := n + 1;
    end if;
  end loop;
  return n;
end;
$$;

-- Ces fonctions ne sont appelées que par le serveur, jamais par un joueur.
revoke execute on function public.resolve_night(uuid, int) from public;
revoke execute on function public.start_expedition(uuid) from public;
revoke execute on function public.resolve_due_nights() from public;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke execute on function public.resolve_night(uuid, int) from anon, authenticated;
    revoke execute on function public.start_expedition(uuid) from anon, authenticated;
    revoke execute on function public.resolve_due_nights() from anon, authenticated;
  end if;
end;
$$;

-- Planification : chaque minute, résoudre les nuits arrivées à échéance.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron with schema pg_catalog;
    perform cron.schedule('resolution-minuit', '* * * * *', 'select public.resolve_due_nights()');
  else
    raise notice 'pg_cron indisponible : planification de la résolution de minuit ignorée';
  end if;
end;
$$;

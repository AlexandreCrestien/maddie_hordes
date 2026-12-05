-- Maddie : guildes, phase 1.
-- Créer et rejoindre une guilde, rangs (chef, officier, membre), expéditions de guilde avec
-- inscriptions de 24 h, renforts sans guilde, 3 expéditions au plus par joueur dont une de guilde,
-- retraite votée, banque de guilde qui reçoit toutes les ressources en fin d'expédition,
-- et un suivi des expéditions pour les membres. Voir docs/game-design.md, section Guildes.

insert into public.balance (key, value, description) values
  ('guild_base_size', 30, 'Membres maximum d''une guilde (quartier général niveau 1)'),
  ('guild_leave_cooldown_hours', 24, 'Heures d''attente après avoir quitté une guilde avant d''en rejoindre une autre'),
  ('guild_signup_hours', 24, 'Durée minimale des inscriptions d''une expédition de guilde'),
  ('guild_min_players', 5, 'Inscrits minimum pour qu''une expédition de guilde démarre'),
  ('guild_active_expeditions', 1, 'Expéditions de guilde actives en même temps (quartier général niveau 1)'),
  ('player_max_expeditions', 3, 'Expéditions actives au plus par joueur'),
  ('player_max_guild_expeditions', 1, 'Expéditions de guilde actives au plus par joueur');

alter table public.profiles add column left_guild_at timestamptz;

create table public.guilds (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (char_length(name) between 3 and 30),
  tag text not null unique check (tag ~ '^[A-Z]{3,4}$'),
  motd text not null default '' check (char_length(motd) <= 300),
  hq_level int not null default 1 check (hq_level between 1 and 5),
  created_at timestamptz not null default now()
);

create table public.guild_members (
  guild_id uuid not null references public.guilds (id) on delete cascade,
  -- Un joueur n'est que dans une guilde à la fois.
  player_id uuid primary key references public.profiles (id) on delete cascade,
  rank text not null default 'membre' check (rank in ('chef', 'officier', 'membre')),
  joined_at timestamptz not null default now()
);

create index guild_members_guild_idx on public.guild_members (guild_id);

-- Demandes (le joueur demande à entrer) et invitations (un officier invite).
create table public.guild_requests (
  guild_id uuid not null references public.guilds (id) on delete cascade,
  player_id uuid not null references public.profiles (id) on delete cascade,
  kind text not null check (kind in ('demande', 'invitation')),
  created_at timestamptz not null default now(),
  primary key (guild_id, player_id)
);

-- Banque : ressources de guilde, jamais retirables par un joueur.
create table public.guild_bank (
  guild_id uuid not null references public.guilds (id) on delete cascade,
  resource text not null,
  quantity int not null default 0 check (quantity >= 0),
  primary key (guild_id, resource)
);

create table public.guild_journal (
  id bigint generated always as identity primary key,
  guild_id uuid not null references public.guilds (id) on delete cascade,
  player_id uuid references public.profiles (id) on delete set null,
  kind text not null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index guild_journal_guild_idx on public.guild_journal (guild_id, created_at desc);

-- Expéditions de guilde, annulation faute d'inscrits, retraite.
alter table public.expeditions
  add column guild_id uuid references public.guilds (id) on delete set null,
  add column signup_ends_at timestamptz,
  drop constraint expeditions_status_check,
  add constraint expeditions_status_check
    check (status in ('inscription', 'en_cours', 'terminee', 'annulee')),
  drop constraint expeditions_max_players_check,
  add constraint expeditions_max_players_check check (max_players between 1 and 20);

alter table public.expedition_members
  add column renfort boolean not null default false,
  add column retreat_vote boolean not null default false;

-- ---------------------------------------------------------------------------
-- Aides

-- Rang du joueur connecté dans sa guilde (ou rien).
create function public._my_guild()
returns public.guild_members
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  select * into g from public.guild_members where player_id = auth.uid();
  return g;
end;
$$;

-- Vérifie que le joueur connecté a au moins le rang demandé et renvoie sa ligne de membre.
create function public._require_rank(p_min text)
returns public.guild_members
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._my_guild();
begin
  if g.player_id is null then
    raise exception 'Vous n''êtes dans aucune guilde';
  end if;
  if p_min = 'chef' and g.rank <> 'chef' then
    raise exception 'Réservé au chef de guilde';
  end if;
  if p_min = 'officier' and g.rank not in ('chef', 'officier') then
    raise exception 'Réservé aux officiers';
  end if;
  return g;
end;
$$;

create function public._guild_log(p_guild_id uuid, p_player_id uuid, p_kind text, p_details jsonb default '{}'::jsonb)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.guild_journal (guild_id, player_id, kind, details)
  values (p_guild_id, p_player_id, p_kind, p_details);
$$;

create function public.is_guild_member(p_guild_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.guild_members where guild_id = p_guild_id and player_id = auth.uid());
$$;

-- Fait entrer un joueur dans une guilde (taille, guilde unique, délai après un départ).
create function public._guild_add(p_guild_id uuid, p_player_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_left timestamptz;
begin
  if exists (select 1 from public.guild_members where player_id = p_player_id) then
    raise exception 'Ce joueur est déjà dans une guilde';
  end if;
  select left_guild_at into v_left from public.profiles where id = p_player_id;
  if v_left is not null
     and now() < v_left + make_interval(hours => public.balance_value('guild_leave_cooldown_hours')::int) then
    raise exception 'Ce joueur a quitté une guilde il y a moins de 24 h';
  end if;
  if (select count(*) from public.guild_members where guild_id = p_guild_id)
     >= public.balance_value('guild_base_size') then
    raise exception 'La guilde est complète';
  end if;
  delete from public.guild_requests where player_id = p_player_id;
  insert into public.guild_members (guild_id, player_id, rank) values (p_guild_id, p_player_id, 'membre');
  perform public._guild_log(p_guild_id, p_player_id, 'arrivee');
end;
$$;

-- ---------------------------------------------------------------------------
-- Créer, rejoindre, quitter

create function public.guilde_creer(p_name text, p_tag text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_left timestamptz;
begin
  if (public._my_guild()).player_id is not null then
    raise exception 'Vous êtes déjà dans une guilde';
  end if;
  select left_guild_at into v_left from public.profiles where id = auth.uid();
  if v_left is not null
     and now() < v_left + make_interval(hours => public.balance_value('guild_leave_cooldown_hours')::int) then
    raise exception 'Vous avez quitté une guilde il y a moins de 24 h';
  end if;
  if exists (select 1 from public.guilds where lower(name) = lower(trim(p_name))) then
    raise exception 'Ce nom de guilde est déjà pris';
  end if;
  if exists (select 1 from public.guilds where tag = upper(trim(p_tag))) then
    raise exception 'Ce tag est déjà pris';
  end if;

  insert into public.guilds (name, tag) values (trim(p_name), upper(trim(p_tag))) returning id into v_id;
  insert into public.guild_members (guild_id, player_id, rank) values (v_id, auth.uid(), 'chef');
  delete from public.guild_requests where player_id = auth.uid();
  perform public._guild_log(v_id, auth.uid(), 'creation', jsonb_build_object('nom', trim(p_name)));
  return v_id;
end;
$$;

-- Le joueur demande à entrer. S'il était invité, il entre directement.
create function public.guilde_demander(p_guild_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (public._my_guild()).player_id is not null then
    raise exception 'Vous êtes déjà dans une guilde';
  end if;
  if not exists (select 1 from public.guilds where id = p_guild_id) then
    raise exception 'Guilde introuvable';
  end if;
  if exists (select 1 from public.guild_requests
             where guild_id = p_guild_id and player_id = auth.uid() and kind = 'invitation') then
    perform public._guild_add(p_guild_id, auth.uid());
    return 'membre';
  end if;
  insert into public.guild_requests (guild_id, player_id, kind)
  values (p_guild_id, auth.uid(), 'demande')
  on conflict (guild_id, player_id) do nothing;
  return 'demande';
end;
$$;

-- Un officier invite un joueur par son pseudo. S'il avait demandé, il entre directement.
create function public.guilde_inviter(p_pseudo text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('officier');
  v_player uuid;
begin
  select id into v_player from public.profiles where pseudo = p_pseudo;
  if v_player is null then
    raise exception 'Joueur introuvable';
  end if;
  if exists (select 1 from public.guild_members where player_id = v_player) then
    raise exception 'Ce joueur est déjà dans une guilde';
  end if;
  if exists (select 1 from public.guild_requests
             where guild_id = g.guild_id and player_id = v_player and kind = 'demande') then
    perform public._guild_add(g.guild_id, v_player);
    return 'membre';
  end if;
  insert into public.guild_requests (guild_id, player_id, kind)
  values (g.guild_id, v_player, 'invitation')
  on conflict (guild_id, player_id) do nothing;
  return 'invitation';
end;
$$;

-- Un officier accepte la demande d'un joueur.
create function public.guilde_accepter(p_player_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('officier');
begin
  if not exists (select 1 from public.guild_requests
                 where guild_id = g.guild_id and player_id = p_player_id and kind = 'demande') then
    raise exception 'Aucune demande de ce joueur';
  end if;
  perform public._guild_add(g.guild_id, p_player_id);
end;
$$;

-- Refuser ou annuler une demande ou une invitation : le joueur concerné, ou un officier de la guilde.
create function public.guilde_refuser(p_guild_id uuid, p_player_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._my_guild();
begin
  if auth.uid() is distinct from p_player_id
     and not coalesce(g.guild_id = p_guild_id and g.rank in ('chef', 'officier'), false) then
    raise exception 'Vous ne pouvez pas refuser cette demande';
  end if;
  delete from public.guild_requests where guild_id = p_guild_id and player_id = p_player_id;
end;
$$;

create function public.guilde_quitter()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('membre');
  v_count int;
begin
  select count(*) into v_count from public.guild_members where guild_id = g.guild_id;
  if g.rank = 'chef' and v_count > 1 then
    raise exception 'Nommez d''abord un autre chef';
  end if;
  delete from public.guild_members where player_id = g.player_id;
  update public.profiles set left_guild_at = now() where id = g.player_id;
  if v_count = 1 then
    delete from public.guilds where id = g.guild_id;
  else
    perform public._guild_log(g.guild_id, g.player_id, 'depart');
  end if;
end;
$$;

-- Le chef exclut n'importe qui ; un officier n'exclut que des membres.
create function public.guilde_exclure(p_player_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('officier');
  t public.guild_members%rowtype;
begin
  select * into t from public.guild_members where player_id = p_player_id and guild_id = g.guild_id;
  if not found then
    raise exception 'Ce joueur n''est pas dans votre guilde';
  end if;
  if t.player_id = g.player_id then
    raise exception 'Utilisez « quitter la guilde »';
  end if;
  if t.rank = 'chef' or (g.rank = 'officier' and t.rank <> 'membre') then
    raise exception 'Vous ne pouvez pas exclure ce joueur';
  end if;
  delete from public.guild_members where player_id = p_player_id;
  update public.profiles set left_guild_at = now() where id = p_player_id;
  perform public._guild_log(g.guild_id, p_player_id, 'exclusion', jsonb_build_object('par', g.player_id));
end;
$$;

-- Le chef change le rang d'un membre. Nommer un autre chef fait du chef actuel un officier.
create function public.guilde_promouvoir(p_player_id uuid, p_rank text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('chef');
begin
  if p_rank not in ('chef', 'officier', 'membre') then
    raise exception 'Rang inconnu : %', p_rank;
  end if;
  if p_player_id = g.player_id then
    raise exception 'Vous êtes déjà chef';
  end if;
  if not exists (select 1 from public.guild_members where player_id = p_player_id and guild_id = g.guild_id) then
    raise exception 'Ce joueur n''est pas dans votre guilde';
  end if;
  if p_rank = 'chef' then
    update public.guild_members set rank = 'officier' where player_id = g.player_id;
  end if;
  update public.guild_members set rank = p_rank where player_id = p_player_id;
  perform public._guild_log(g.guild_id, p_player_id, 'rang', jsonb_build_object('rang', p_rank));
end;
$$;

create function public.guilde_message_du_jour(p_text text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('chef');
begin
  update public.guilds set motd = left(coalesce(p_text, ''), 300) where id = g.guild_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Expéditions de guilde

-- Fin des inscriptions : le premier minuit (heure de Paris) au moins 24 h après le lancement.
create function public._guild_signup_end(p_from timestamptz)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select date_trunc('day',
    p_from + make_interval(hours => public.balance_value('guild_signup_hours')::int) - interval '1 microsecond',
    'Europe/Paris') + interval '1 day';
$$;

create function public.guilde_lancer_expedition(p_zone text, p_max_days int, p_max_players int)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('officier');
  v_id uuid;
begin
  if p_zone not in ('foret', 'mine') then
    raise exception 'Zone inconnue : %', p_zone;
  end if;
  if p_max_days not in (7, 15, 30) then
    raise exception 'Durée possible : 7, 15 ou 30 jours';
  end if;
  if p_max_players not between 10 and 15 then
    raise exception 'Taille possible : de 10 à 15 joueurs';
  end if;
  if (select count(*) from public.expeditions
      where guild_id = g.guild_id and status in ('inscription', 'en_cours'))
     >= public.balance_value('guild_active_expeditions') then
    raise exception 'Votre guilde a déjà une expédition en cours';
  end if;

  insert into public.expeditions (zone, max_days, max_players, guild_id, signup_ends_at)
  values (p_zone, p_max_days, p_max_players, g.guild_id, public._guild_signup_end(now()))
  returning id into v_id;

  perform public._guild_log(g.guild_id, g.player_id, 'expedition_lancee',
    jsonb_build_object('expedition', v_id, 'zone', p_zone, 'jours', p_max_days));
  return v_id;
end;
$$;

-- S'inscrire : 3 expéditions actives au plus, dont une seule de guilde.
-- Dans une expédition de guilde, un joueur d'une autre guilde ou sans guilde vient en renfort.
create or replace function public.action_rejoindre(p_expedition_id uuid, p_role text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  exp public.expeditions%rowtype;
  v_guild uuid;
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
  if (select count(*) from public.expedition_members m
      join public.expeditions e on e.id = m.expedition_id
      where m.player_id = auth.uid() and m.alive and e.status in ('inscription', 'en_cours'))
     >= public.balance_value('player_max_expeditions') then
    raise exception 'Vous êtes déjà dans 3 expéditions';
  end if;
  if exp.guild_id is not null and (select count(*) from public.expedition_members m
      join public.expeditions e on e.id = m.expedition_id
      where m.player_id = auth.uid() and m.alive and e.guild_id is not null
        and e.status in ('inscription', 'en_cours'))
     >= public.balance_value('player_max_guild_expeditions') then
    raise exception 'Vous êtes déjà dans une expédition de guilde';
  end if;

  select guild_id into v_guild from public.guild_members where player_id = auth.uid();

  insert into public.expedition_members (expedition_id, player_id, role, renfort)
  values (p_expedition_id, auth.uid(), p_role,
          exp.guild_id is not null and v_guild is distinct from exp.guild_id);
end;
$$;

-- Proposer ou voter la retraite (un vote par vivant, remis à zéro chaque matin).
create function public.action_retraite(p_expedition_id uuid, p_vote boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype := public._acting_member(p_expedition_id);
  v_yes int;
  v_alive int;
begin
  update public.expedition_members set retreat_vote = p_vote
  where expedition_id = p_expedition_id and player_id = m.player_id;
  perform public._log(m, case when p_vote then 'retraite_pour' else 'retraite_contre' end, '{}'::jsonb);
  select count(*) filter (where retreat_vote), count(*) into v_yes, v_alive
  from public.expedition_members where expedition_id = p_expedition_id and alive;
  return jsonb_build_object('pour', v_yes, 'vivants', v_alive);
end;
$$;

-- La résolution de nuit d'avant devient le cœur ; la nouvelle vérifie d'abord la retraite.
alter function public.resolve_night(uuid, int) rename to _resolve_night_core;

create function public.resolve_night(p_expedition_id uuid, p_day int)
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

  v_res := public._resolve_night_core(p_expedition_id, p_day);
  update public.expedition_members set retreat_vote = false where expedition_id = p_expedition_id;
  return v_res;
end;
$$;

-- Fin d'une expédition de guilde : toutes les ressources du camp et des sacs des survivants
-- vont à la banque. Si tout le monde est mort, elles sont perdues.
create function public._expedition_to_bank()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_alive int;
  v_loot jsonb;
begin
  select count(*) into v_alive from public.expedition_members where expedition_id = new.id and alive;

  if v_alive = 0 then
    perform public._guild_log(new.guild_id, null, 'expedition_perdue',
      jsonb_build_object('expedition', new.id, 'zone', new.zone, 'jour', new.day));
    return new;
  end if;

  with loot as (
    select resource, sum(quantity)::int as quantity from (
      select resource, quantity from public.camp_stock where expedition_id = new.id
      union all
      select i.resource, i.quantity from public.inventory i
      join public.expedition_members m on m.expedition_id = i.expedition_id and m.player_id = i.player_id
      where i.expedition_id = new.id and m.alive
    ) s
    where quantity > 0
    group by resource
  ), banked as (
    insert into public.guild_bank (guild_id, resource, quantity)
    select new.guild_id, resource, quantity from loot
    on conflict (guild_id, resource)
    do update set quantity = public.guild_bank.quantity + excluded.quantity
    returning 1
  )
  select coalesce(jsonb_object_agg(resource, quantity), '{}'::jsonb) into v_loot
  from loot;

  delete from public.camp_stock where expedition_id = new.id;
  delete from public.inventory where expedition_id = new.id;

  perform public._guild_log(new.guild_id, null, 'expedition_rentree',
    jsonb_build_object('expedition', new.id, 'zone', new.zone, 'jour', new.day,
                       'survivants', v_alive, 'butin', v_loot));
  return new;
end;
$$;

create trigger expedition_guilde_terminee
  after update of status on public.expeditions
  for each row
  when (new.status = 'terminee' and old.status <> 'terminee' and new.guild_id is not null)
  execute function public._expedition_to_bank();

-- Démarre ou annule les expéditions de guilde dont les inscriptions sont closes.
create function public.start_due_guild_expeditions()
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
    select e.id, e.guild_id, (select count(*) from public.expedition_members m where m.expedition_id = e.id) as inscrits
    from public.expeditions e
    where e.status = 'inscription' and e.signup_ends_at is not null and now() >= e.signup_ends_at
  loop
    if r.inscrits >= public.balance_value('guild_min_players') then
      perform public.start_expedition(r.id);
      perform public._guild_log(r.guild_id, null, 'expedition_partie',
        jsonb_build_object('expedition', r.id, 'inscrits', r.inscrits));
    else
      update public.expeditions set status = 'annulee' where id = r.id;
      perform public._guild_log(r.guild_id, null, 'expedition_annulee',
        jsonb_build_object('expedition', r.id, 'inscrits', r.inscrits));
    end if;
    n := n + 1;
  end loop;
  return n;
end;
$$;

-- Le cron de minuit démarre aussi les expéditions de guilde.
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
    if public.resolve_night(r.id, r.day) is not null then
      n := n + 1;
    end if;
  end loop;
  perform public.start_due_guild_expeditions();
  return n;
end;
$$;

-- ---------------------------------------------------------------------------
-- Lecture pour le client

-- Tout ce qu'il faut pour l'écran de guilde du joueur connecté.
create function public.guilde_infos()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._my_guild();
  v_officer boolean;
begin
  if g.player_id is null then
    return jsonb_build_object(
      'guilde', null,
      'invitations', coalesce((
        select jsonb_agg(jsonb_build_object('guild_id', gu.id, 'nom', gu.name, 'tag', gu.tag))
        from public.guild_requests r join public.guilds gu on gu.id = r.guild_id
        where r.player_id = auth.uid() and r.kind = 'invitation'), '[]'::jsonb),
      'demandes', coalesce((
        select jsonb_agg(r.guild_id) from public.guild_requests r
        where r.player_id = auth.uid() and r.kind = 'demande'), '[]'::jsonb),
      'guildes', coalesce((
        select jsonb_agg(jsonb_build_object('id', gu.id, 'nom', gu.name, 'tag', gu.tag,
          'membres', (select count(*) from public.guild_members x where x.guild_id = gu.id)) order by gu.name)
        from public.guilds gu), '[]'::jsonb));
  end if;

  v_officer := g.rank in ('chef', 'officier');
  return (
    select jsonb_build_object(
      'guilde', jsonb_build_object('id', gu.id, 'nom', gu.name, 'tag', gu.tag, 'motd', gu.motd,
                                   'niveau_qg', gu.hq_level, 'taille_max', public.balance_value('guild_base_size')),
      'mon_rang', g.rank,
      'membres', (select jsonb_agg(jsonb_build_object('id', p.id, 'pseudo', p.pseudo, 'rang', x.rank)
                    order by case x.rank when 'chef' then 0 when 'officier' then 1 else 2 end, p.pseudo)
                  from public.guild_members x join public.profiles p on p.id = x.player_id
                  where x.guild_id = gu.id),
      'demandes', case when v_officer then coalesce((
                    select jsonb_agg(jsonb_build_object('id', p.id, 'pseudo', p.pseudo, 'type', r.kind))
                    from public.guild_requests r join public.profiles p on p.id = r.player_id
                    where r.guild_id = gu.id), '[]'::jsonb) else '[]'::jsonb end,
      'banque', coalesce((select jsonb_object_agg(resource, quantity) from public.guild_bank
                          where guild_id = gu.id and quantity > 0), '{}'::jsonb),
      'journal', coalesce((select jsonb_agg(jsonb_build_object('quand', j.created_at, 'type', j.kind,
                             'joueur', p.pseudo, 'details', j.details) order by j.created_at desc, j.id desc)
                           from (select * from public.guild_journal where guild_id = gu.id
                                 order by created_at desc, id desc limit 30) j
                           left join public.profiles p on p.id = j.player_id), '[]'::jsonb))
    from public.guilds gu where gu.id = g.guild_id);
end;
$$;

-- Suivi des expéditions de la guilde : où en est chacune, et chacun.
create function public.guilde_suivi()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('membre');
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', e.id, 'zone', e.zone, 'statut', e.status, 'jour', e.day, 'jours_max', e.max_days,
      'places', e.max_players, 'fin_inscriptions', e.signup_ends_at,
      'prochaine_nuit', case when e.status = 'en_cours' then e.started_at + e.day_length * e.day end,
      'ressource_rare', z.rare_resource,
      'rare_au_camp', coalesce((select s.quantity from public.camp_stock s
                                where s.expedition_id = e.id and s.resource = z.rare_resource), 0),
      'vivants', (select count(*) from public.expedition_members m where m.expedition_id = e.id and m.alive),
      'morts', (select count(*) from public.journal j where j.expedition_id = e.id and j.kind = 'mort'),
      'votes_retraite', (select count(*) from public.expedition_members m
                         where m.expedition_id = e.id and m.alive and m.retreat_vote),
      'fin', (select j.details->>'raison' from public.journal j
              where j.expedition_id = e.id and j.kind = 'fin' order by j.id desc limit 1),
      'membres', coalesce((select jsonb_agg(jsonb_build_object(
                    'pseudo', p.pseudo, 'role', m.role, 'vivant', m.alive, 'renfort', m.renfort,
                    'a_agi', m.last_action_day >= e.day, 'au_camp', (m.pos_x, m.pos_y) = (0, 0))
                    order by m.alive desc, p.pseudo)
                  from public.expedition_members m join public.profiles p on p.id = m.player_id
                  where m.expedition_id = e.id), '[]'::jsonb))
      order by case e.status when 'en_cours' then 0 when 'inscription' then 1 else 2 end, e.created_at desc)
    from public.expeditions e join public.zones z on z.zone = e.zone
    where e.guild_id = g.guild_id
      and (e.status in ('inscription', 'en_cours') or e.created_at > now() - interval '30 days')
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Droits

alter table public.guilds enable row level security;
alter table public.guild_members enable row level security;
alter table public.guild_requests enable row level security;
alter table public.guild_bank enable row level security;
alter table public.guild_journal enable row level security;

create policy "guildes lisibles par les joueurs connectés"
  on public.guilds for select to authenticated using (true);
create policy "membres de guilde lisibles par les joueurs connectés"
  on public.guild_members for select to authenticated using (true);
create policy "demandes visibles par le joueur et sa guilde"
  on public.guild_requests for select to authenticated
  using (player_id = auth.uid() or public.is_guild_member(guild_id));
create policy "banque visible par la guilde"
  on public.guild_bank for select to authenticated using (public.is_guild_member(guild_id));
create policy "journal de guilde visible par la guilde"
  on public.guild_journal for select to authenticated using (public.is_guild_member(guild_id));

-- Fonctions internes : jamais appelées directement par un joueur.
revoke execute on function public._my_guild() from public;
revoke execute on function public._require_rank(text) from public;
revoke execute on function public._guild_log(uuid, uuid, text, jsonb) from public;
revoke execute on function public._guild_add(uuid, uuid) from public;
revoke execute on function public._resolve_night_core(uuid, int) from public;
revoke execute on function public.resolve_night(uuid, int) from public;
revoke execute on function public.resolve_due_nights() from public;
revoke execute on function public.start_due_guild_expeditions() from public;
revoke execute on function public._expedition_to_bank() from public;

-- Actions des joueurs : seulement connectés.
revoke execute on function public.guilde_creer(text, text) from public;
revoke execute on function public.guilde_demander(uuid) from public;
revoke execute on function public.guilde_inviter(text) from public;
revoke execute on function public.guilde_accepter(uuid) from public;
revoke execute on function public.guilde_refuser(uuid, uuid) from public;
revoke execute on function public.guilde_quitter() from public;
revoke execute on function public.guilde_exclure(uuid) from public;
revoke execute on function public.guilde_promouvoir(uuid, text) from public;
revoke execute on function public.guilde_message_du_jour(text) from public;
revoke execute on function public.guilde_lancer_expedition(text, int, int) from public;
revoke execute on function public.action_retraite(uuid, boolean) from public;
revoke execute on function public.guilde_infos() from public;
revoke execute on function public.guilde_suivi() from public;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke execute on function public._my_guild() from anon, authenticated;
    revoke execute on function public._require_rank(text) from anon, authenticated;
    revoke execute on function public._guild_log(uuid, uuid, text, jsonb) from anon, authenticated;
    revoke execute on function public._guild_add(uuid, uuid) from anon, authenticated;
    revoke execute on function public._resolve_night_core(uuid, int) from anon, authenticated;
    revoke execute on function public.resolve_night(uuid, int) from anon, authenticated;
    revoke execute on function public.resolve_due_nights() from anon, authenticated;
    revoke execute on function public.start_due_guild_expeditions() from anon, authenticated;
    revoke execute on function public._expedition_to_bank() from anon, authenticated;
    revoke execute on function public.is_guild_member(uuid) from anon;

    grant execute on function public.guilde_creer(text, text) to authenticated;
    grant execute on function public.guilde_demander(uuid) to authenticated;
    grant execute on function public.guilde_inviter(text) to authenticated;
    grant execute on function public.guilde_accepter(uuid) to authenticated;
    grant execute on function public.guilde_refuser(uuid, uuid) to authenticated;
    grant execute on function public.guilde_quitter() to authenticated;
    grant execute on function public.guilde_exclure(uuid) to authenticated;
    grant execute on function public.guilde_promouvoir(uuid, text) to authenticated;
    grant execute on function public.guilde_message_du_jour(text) to authenticated;
    grant execute on function public.guilde_lancer_expedition(text, int, int) to authenticated;
    grant execute on function public.action_retraite(uuid, boolean) to authenticated;
    grant execute on function public.guilde_infos() to authenticated;
    grant execute on function public.guilde_suivi() to authenticated;
    revoke execute on function public.guilde_creer(text, text) from anon;
    revoke execute on function public.guilde_demander(uuid) from anon;
    revoke execute on function public.guilde_inviter(text) from anon;
    revoke execute on function public.guilde_accepter(uuid) from anon;
    revoke execute on function public.guilde_refuser(uuid, uuid) from anon;
    revoke execute on function public.guilde_quitter() from anon;
    revoke execute on function public.guilde_exclure(uuid) from anon;
    revoke execute on function public.guilde_promouvoir(uuid, text) from anon;
    revoke execute on function public.guilde_message_du_jour(text) from anon;
    revoke execute on function public.guilde_lancer_expedition(text, int, int) from anon;
    revoke execute on function public.action_retraite(uuid, boolean) from anon;
    revoke execute on function public.guilde_infos() from anon;
    revoke execute on function public.guilde_suivi() from anon;
  end if;
end;
$$;

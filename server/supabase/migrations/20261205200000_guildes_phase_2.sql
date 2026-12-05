-- Maddie : guildes, phase 2.
-- Quartier général (niveaux payés en ressource rare depuis la banque), bonus de départ des
-- expéditions de guilde, succession du chef absent, chat de guilde, réputation et classement
-- hebdomadaire, objets de joueur (trophées, trouvailles), revente et échanges entre joueurs.
-- Voir docs/game-design.md, section Guildes, phase 2.

insert into public.balance (key, value, description) values
  ('guild_size_per_level', 10, 'Membres en plus par niveau de quartier général au-dessus de 1'),
  ('chef_absence_days', 7, 'Jours sans connexion avant que le chef soit remplacé'),
  ('start_provisions', 10, 'Vivres et eau pris dans la banque au départ (quartier général niveau 2+)'),
  ('banner_defense', 5, 'Défense de la bannière de guilde (quartier général niveau 5)'),
  ('rep_per_day', 10, 'Réputation par jour tenu'),
  ('rep_per_rare', 1, 'Réputation par ressource rare rapportée'),
  ('rep_no_death_bonus', 50, 'Réputation en plus si personne n''est mort'),
  ('trophy_days', 5, 'Un trophée par survivant pour chaque tranche commencée de ce nombre de jours'),
  ('chat_message_max', 300, 'Longueur maximale d''un message de guilde');

-- ---------------------------------------------------------------------------
-- Quartier général

create table public.hq_levels (
  level int primary key check (level between 1 and 5),
  cost_rare int not null,                -- ressource rare de la banque (bois de cœur et minerai rare confondus)
  active_expeditions int not null,
  max_players int not null,
  description text not null
);

insert into public.hq_levels (level, cost_rare, active_expeditions, max_players, description) values
  (1, 0, 1, 15, 'Guilde créée, forêt et mine'),
  (2, 50, 1, 15, 'Provisions de départ : vivres et eau pris dans la banque'),
  (3, 150, 2, 20, 'Deux expéditions en même temps, jusqu''à 20 joueurs'),
  (4, 300, 2, 20, 'Plans de départ : palissade déjà montée'),
  (5, 600, 2, 20, 'Bannière de guilde : défense en plus au camp');

create function public._guild_max_size(p_guild_id uuid)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select (public.balance_value('guild_base_size')
          + public.balance_value('guild_size_per_level') * (hq_level - 1))::int
  from public.guilds where id = p_guild_id;
$$;

create function public._guild_rare_stock(p_guild_id uuid)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(b.quantity), 0)::int
  from public.guild_bank b
  where b.guild_id = p_guild_id and b.resource in (select rare_resource from public.zones);
$$;

-- Le chef améliore le quartier général en payant avec la ressource rare de la banque.
-- On puise d'abord dans la ressource rare la plus abondante.
create function public.guilde_ameliorer_qg()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('chef');
  v_level int;
  v_cost int;
  v_left int;
  r record;
begin
  select hq_level into v_level from public.guilds where id = g.guild_id for update;
  if v_level >= 5 then
    raise exception 'Le quartier général est déjà au niveau maximum';
  end if;
  select cost_rare into v_cost from public.hq_levels where level = v_level + 1;
  if public._guild_rare_stock(g.guild_id) < v_cost then
    raise exception 'Il faut % ressources rares dans la banque', v_cost;
  end if;

  v_left := v_cost;
  for r in
    select resource, quantity from public.guild_bank
    where guild_id = g.guild_id and resource in (select rare_resource from public.zones) and quantity > 0
    order by quantity desc, resource
  loop
    exit when v_left = 0;
    update public.guild_bank set quantity = quantity - least(r.quantity, v_left)
    where guild_id = g.guild_id and resource = r.resource;
    v_left := v_left - least(r.quantity, v_left);
  end loop;

  update public.guilds set hq_level = v_level + 1 where id = g.guild_id;
  perform public._guild_log(g.guild_id, g.player_id, 'qg', jsonb_build_object('niveau', v_level + 1, 'cout', v_cost));
  return v_level + 1;
end;
$$;

-- Taille de guilde selon le quartier général.
create or replace function public._guild_add(p_guild_id uuid, p_player_id uuid)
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
  if (select count(*) from public.guild_members where guild_id = p_guild_id) >= public._guild_max_size(p_guild_id) then
    raise exception 'La guilde est complète';
  end if;
  delete from public.guild_requests where player_id = p_player_id;
  insert into public.guild_members (guild_id, player_id, rank) values (p_guild_id, p_player_id, 'membre');
  perform public._guild_log(p_guild_id, p_player_id, 'arrivee');
end;
$$;

-- Lancement selon le quartier général (expéditions simultanées, taille).
create or replace function public.guilde_lancer_expedition(p_zone text, p_max_days int, p_max_players int)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('officier');
  hq public.hq_levels%rowtype;
  v_id uuid;
begin
  select l.* into hq from public.hq_levels l join public.guilds gu on gu.hq_level = l.level where gu.id = g.guild_id;
  if p_zone not in ('foret', 'mine') then
    raise exception 'Zone inconnue : %', p_zone;
  end if;
  if p_max_days not in (7, 15, 30) then
    raise exception 'Durée possible : 7, 15 ou 30 jours';
  end if;
  if p_max_players < 10 or p_max_players > hq.max_players then
    raise exception 'Taille possible : de 10 à % joueurs', hq.max_players;
  end if;
  if (select count(*) from public.expeditions
      where guild_id = g.guild_id and status in ('inscription', 'en_cours')) >= hq.active_expeditions then
    raise exception 'Votre guilde a déjà le maximum d''expéditions en cours';
  end if;

  insert into public.expeditions (zone, max_days, max_players, guild_id, signup_ends_at)
  values (p_zone, p_max_days, p_max_players, g.guild_id, public._guild_signup_end(now()))
  returning id into v_id;

  perform public._guild_log(g.guild_id, g.player_id, 'expedition_lancee',
    jsonb_build_object('expedition', v_id, 'zone', p_zone, 'jours', p_max_days));
  return v_id;
end;
$$;

-- Bonus de départ d'une expédition de guilde selon le quartier général.
create function public._guild_start_bonus(p_expedition_id uuid, p_guild_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_level int;
  v_res text;
  v_qty int;
  v_bonus jsonb := '{}'::jsonb;
  v_palissade int;
begin
  select hq_level into v_level from public.guilds where id = p_guild_id;

  if v_level >= 2 then
    foreach v_res in array array['vivres', 'eau'] loop
      select least(coalesce(sum(quantity), 0), public.balance_value('start_provisions'))::int into v_qty
      from public.guild_bank where guild_id = p_guild_id and resource = v_res;
      if v_qty > 0 then
        update public.guild_bank set quantity = quantity - v_qty where guild_id = p_guild_id and resource = v_res;
        perform public._stock_add(p_expedition_id, v_res, v_qty);
        v_bonus := v_bonus || jsonb_build_object(v_res, v_qty);
      end if;
    end loop;
  end if;

  if v_level >= 4 then
    select defense into v_palissade from public.building_types where code = 'palissade';
    insert into public.buildings (expedition_id, code, progress, built)
    select p_expedition_id, 'palissade', ap_required, true from public.building_types where code = 'palissade'
    on conflict (expedition_id, code) do update set built = true, progress = excluded.progress;
    update public.expeditions set defense = defense + v_palissade where id = p_expedition_id;
    v_bonus := v_bonus || jsonb_build_object('palissade', true);
  end if;

  if v_level >= 5 then
    update public.expeditions set defense = defense + public.balance_value('banner_defense')::int
    where id = p_expedition_id;
    v_bonus := v_bonus || jsonb_build_object('banniere', public.balance_value('banner_defense')::int);
  end if;

  return v_bonus;
end;
$$;

create or replace function public.start_due_guild_expeditions()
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
        jsonb_build_object('expedition', r.id, 'inscrits', r.inscrits,
                           'bonus', public._guild_start_bonus(r.id, r.guild_id)));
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

-- ---------------------------------------------------------------------------
-- Présence et succession du chef

alter table public.profiles add column last_seen_at timestamptz not null default now();

-- Appelée par le client à la connexion et à l'ouverture des écrans.
create function public.je_suis_la()
returns void
language sql
security definer
set search_path = ''
as $$
  update public.profiles set last_seen_at = now() where id = auth.uid();
$$;

-- Un chef absent depuis 7 jours est remplacé par l'officier le plus ancien,
-- ou à défaut par le membre le plus ancien.
create function public._guild_successions()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_next uuid;
  n int := 0;
begin
  for r in
    select gm.guild_id, gm.player_id
    from public.guild_members gm join public.profiles p on p.id = gm.player_id
    where gm.rank = 'chef'
      and p.last_seen_at < now() - make_interval(days => public.balance_value('chef_absence_days')::int)
  loop
    select gm.player_id into v_next
    from public.guild_members gm
    where gm.guild_id = r.guild_id and gm.player_id <> r.player_id
    order by case gm.rank when 'officier' then 0 else 1 end, gm.joined_at, gm.player_id
    limit 1;
    continue when v_next is null;
    update public.guild_members set rank = 'officier' where player_id = r.player_id;
    update public.guild_members set rank = 'chef' where player_id = v_next;
    perform public._guild_log(r.guild_id, v_next, 'succession', jsonb_build_object('ancien_chef', r.player_id));
    n := n + 1;
  end loop;
  return n;
end;
$$;

-- ---------------------------------------------------------------------------
-- Chat de guilde

create table public.guild_messages (
  id bigint generated always as identity primary key,
  guild_id uuid not null references public.guilds (id) on delete cascade,
  player_id uuid references public.profiles (id) on delete set null,
  body text not null check (char_length(body) between 1 and 300),
  created_at timestamptz not null default now()
);

create index guild_messages_guild_idx on public.guild_messages (guild_id, id desc);

create function public.guilde_ecrire(p_text text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('membre');
  v_text text := trim(coalesce(p_text, ''));
begin
  if v_text = '' then
    raise exception 'Message vide';
  end if;
  insert into public.guild_messages (guild_id, player_id, body)
  values (g.guild_id, g.player_id, left(v_text, public.balance_value('chat_message_max')::int));
end;
$$;

create function public.guilde_chat()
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
    select jsonb_agg(jsonb_build_object('id', m.id, 'quand', m.created_at, 'joueur', p.pseudo, 'texte', m.body)
                     order by m.id)
    from (select * from public.guild_messages where guild_id = g.guild_id order by id desc limit 50) m
    left join public.profiles p on p.id = m.player_id), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Réputation et classement

alter table public.guilds add column reputation int not null default 0;

create table public.guild_reputation (
  id bigint generated always as identity primary key,
  guild_id uuid not null references public.guilds (id) on delete cascade,
  expedition_id uuid references public.expeditions (id) on delete set null,
  points int not null,
  created_at timestamptz not null default now()
);

create index guild_reputation_week_idx on public.guild_reputation (created_at, guild_id);

-- ---------------------------------------------------------------------------
-- Objets de joueur

alter table public.profiles add column ecus int not null default 0 check (ecus >= 0);

create table public.item_types (
  code text primary key,
  nom text not null,
  kind text not null check (kind in ('trophee', 'trouvaille')),
  zone text references public.zones (zone),
  value int not null check (value > 0)  -- prix de revente en écus
);

insert into public.item_types (code, nom, kind, zone, value) values
  ('croc_de_loup', 'Croc de loup sinistre', 'trophee', 'foret', 5),
  ('soie_d_araignee', 'Soie d''araignée géante', 'trophee', 'foret', 8),
  ('ecorce_corrompue', 'Écorce de sylvain corrompu', 'trophee', 'foret', 12),
  ('oreille_de_gobelin', 'Oreille de gobelin', 'trophee', 'mine', 5),
  ('ecaille_de_kobold', 'Écaille de kobold', 'trophee', 'mine', 8),
  ('dent_de_troll', 'Dent de troll des cavernes', 'trophee', 'mine', 12),
  ('graine_d_ambre', 'Graine d''ambre', 'trouvaille', 'foret', 30),
  ('geode_chantante', 'Géode chantante', 'trouvaille', 'mine', 30);

-- Coffre personnel : il suit le joueur d'une expédition à l'autre.
create table public.player_items (
  player_id uuid not null references public.profiles (id) on delete cascade,
  item text not null references public.item_types (code),
  quantity int not null default 0 check (quantity >= 0),
  primary key (player_id, item)
);

create function public._item_add(p_player_id uuid, p_item text, p_qty int)
returns void
language plpgsql
security definer
set search_path = ''
as $$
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
end;
$$;

-- Récompenses de fin d'expédition (toutes, de guilde ou non) : trophées pour les survivants,
-- une trouvaille rare de plus pour ceux qui ont tenu jusqu'au bout, réputation pour la guilde.
-- Ce déclencheur passe avant celui de la banque (ordre alphabétique des noms) pour lire le camp.
create function public._expedition_rewards()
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

  v_trophies := greatest(ceil(new.day / public.balance_value('trophy_days'))::int, 1);
  for r in select player_id from public.expedition_members where expedition_id = new.id and alive loop
    for i in 1..v_trophies loop
      select code into v_item from public.item_types
      where kind = 'trophee' and zone = new.zone
      order by md5(new.id::text || r.player_id::text || i) limit 1;
      perform public._item_add(r.player_id, v_item, 1);
    end loop;
    if v_reason = 'rapatriement' then
      select code into v_item from public.item_types where kind = 'trouvaille' and zone = new.zone limit 1;
      perform public._item_add(r.player_id, v_item, 1);
    end if;
  end loop;

  if new.guild_id is not null then
    select count(*) into v_deaths from public.journal where expedition_id = new.id and kind = 'mort';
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

create trigger expedition_a_recompenses
  after update of status on public.expeditions
  for each row
  when (new.status = 'terminee' and old.status <> 'terminee')
  execute function public._expedition_rewards();

-- Classement : réputation gagnée sur les 7 derniers jours, puis réputation totale.
create function public.classement_guildes()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(row_to_json(t) order by t.semaine desc, t.total desc, t.nom), '[]'::jsonb)
  from (
    select gu.id, gu.name as nom, gu.tag, gu.hq_level as niveau_qg, gu.reputation as total,
           coalesce((select sum(points) from public.guild_reputation r
                     where r.guild_id = gu.id and r.created_at > now() - interval '7 days'), 0)::int as semaine,
           (select count(*) from public.guild_members m where m.guild_id = gu.id)::int as membres
    from public.guilds gu
    order by semaine desc, total desc, gu.name
    limit 50
  ) t;
$$;

-- Revendre des objets au marchand.
create function public.objet_vendre(p_item text, p_qty int)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_value int;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  if p_qty < 1 then
    raise exception 'Quantité invalide';
  end if;
  select value into v_value from public.item_types where code = p_item;
  if v_value is null then
    raise exception 'Objet inconnu';
  end if;
  perform public._item_add(auth.uid(), p_item, -p_qty);
  update public.profiles set ecus = ecus + v_value * p_qty where id = auth.uid();
  return (select ecus from public.profiles where id = auth.uid());
end;
$$;

-- Échanges entre joueurs : une offre (objets) contre des objets ou des écus.
-- Rien n'est réservé à la proposition : tout est vérifié et échangé d'un coup à l'acceptation.
create table public.trades (
  id bigint generated always as identity primary key,
  from_player uuid not null references public.profiles (id) on delete cascade,
  to_player uuid not null references public.profiles (id) on delete cascade,
  give_item text not null references public.item_types (code),
  give_qty int not null check (give_qty > 0),
  want_item text references public.item_types (code),
  want_qty int not null default 0 check (want_qty >= 0),
  want_ecus int not null default 0 check (want_ecus >= 0),
  status text not null default 'ouvert' check (status in ('ouvert', 'accepte', 'refuse', 'annule')),
  created_at timestamptz not null default now(),
  check (from_player <> to_player),
  check ((want_item is null) = (want_qty = 0))
);

create function public.echange_proposer(p_pseudo text, p_give_item text, p_give_qty int,
                                        p_want_item text, p_want_qty int, p_want_ecus int)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_to uuid;
  v_id bigint;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  select id into v_to from public.profiles where pseudo = p_pseudo;
  if v_to is null then
    raise exception 'Joueur introuvable';
  end if;
  if v_to = auth.uid() then
    raise exception 'Pas d''échange avec soi-même';
  end if;
  if coalesce((select quantity from public.player_items where player_id = auth.uid() and item = p_give_item), 0) < p_give_qty
     or p_give_qty < 1 then
    raise exception 'Pas assez de cet objet';
  end if;
  insert into public.trades (from_player, to_player, give_item, give_qty, want_item, want_qty, want_ecus)
  values (auth.uid(), v_to, p_give_item, p_give_qty, nullif(p_want_item, ''),
          case when nullif(p_want_item, '') is null then 0 else greatest(coalesce(p_want_qty, 1), 1) end,
          greatest(coalesce(p_want_ecus, 0), 0))
  returning id into v_id;
  return v_id;
end;
$$;

create function public.echange_repondre(p_trade_id bigint, p_accept boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  t public.trades%rowtype;
begin
  select * into t from public.trades where id = p_trade_id for update;
  if not found or t.to_player is distinct from auth.uid() then
    raise exception 'Échange introuvable';
  end if;
  if t.status <> 'ouvert' then
    raise exception 'Cet échange est déjà clos';
  end if;
  if not p_accept then
    update public.trades set status = 'refuse' where id = t.id;
    return;
  end if;

  if coalesce((select quantity from public.player_items where player_id = t.from_player and item = t.give_item), 0) < t.give_qty then
    raise exception 'Le joueur n''a plus les objets proposés';
  end if;
  perform public._item_add(t.from_player, t.give_item, -t.give_qty);
  perform public._item_add(t.to_player, t.give_item, t.give_qty);
  if t.want_item is not null then
    perform public._item_add(t.to_player, t.want_item, -t.want_qty);
    perform public._item_add(t.from_player, t.want_item, t.want_qty);
  end if;
  if t.want_ecus > 0 then
    if (select ecus from public.profiles where id = t.to_player) < t.want_ecus then
      raise exception 'Pas assez d''écus';
    end if;
    update public.profiles set ecus = ecus - t.want_ecus where id = t.to_player;
    update public.profiles set ecus = ecus + t.want_ecus where id = t.from_player;
  end if;
  update public.trades set status = 'accepte' where id = t.id;
end;
$$;

create function public.echange_annuler(p_trade_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.trades set status = 'annule'
  where id = p_trade_id and from_player = auth.uid() and status = 'ouvert';
  if not found then
    raise exception 'Échange introuvable';
  end if;
end;
$$;

-- Coffre, écus et échanges ouverts du joueur connecté.
create function public.mon_coffre()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  return jsonb_build_object(
    'ecus', (select ecus from public.profiles where id = auth.uid()),
    'objets', coalesce((select jsonb_agg(jsonb_build_object('code', t.code, 'nom', t.nom, 'type', t.kind,
                          'valeur', t.value, 'quantite', i.quantity) order by t.kind desc, t.nom)
                        from public.player_items i join public.item_types t on t.code = i.item
                        where i.player_id = auth.uid() and i.quantity > 0), '[]'::jsonb),
    'echanges', coalesce((select jsonb_agg(jsonb_build_object('id', tr.id,
                            'sens', case when tr.from_player = auth.uid() then 'envoye' else 'recu' end,
                            'avec', case when tr.from_player = auth.uid() then pt.pseudo else pf.pseudo end,
                            'donne', gi.nom, 'donne_qte', tr.give_qty,
                            'demande', wi.nom, 'demande_qte', tr.want_qty, 'demande_ecus', tr.want_ecus)
                          order by tr.id desc)
                          from public.trades tr
                          join public.profiles pf on pf.id = tr.from_player
                          join public.profiles pt on pt.id = tr.to_player
                          join public.item_types gi on gi.code = tr.give_item
                          left join public.item_types wi on wi.code = tr.want_item
                          where tr.status = 'ouvert' and auth.uid() in (tr.from_player, tr.to_player)), '[]'::jsonb));
end;
$$;

-- ---------------------------------------------------------------------------
-- Cron : successions en plus.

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
  perform public._guild_successions();
  return n;
end;
$$;

-- Infos de guilde : quartier général, taille selon le niveau, réputation.
create or replace function public.guilde_infos()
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
        select jsonb_agg(jsonb_build_object('id', gu.id, 'nom', gu.name, 'tag', gu.tag, 'reputation', gu.reputation,
          'membres', (select count(*) from public.guild_members x where x.guild_id = gu.id)) order by gu.reputation desc, gu.name)
        from public.guilds gu), '[]'::jsonb));
  end if;

  v_officer := g.rank in ('chef', 'officier');
  return (
    select jsonb_build_object(
      'guilde', jsonb_build_object('id', gu.id, 'nom', gu.name, 'tag', gu.tag, 'motd', gu.motd,
                                   'niveau_qg', gu.hq_level, 'taille_max', public._guild_max_size(gu.id),
                                   'reputation', gu.reputation),
      'qg', jsonb_build_object(
        'actuel', (select description from public.hq_levels where level = gu.hq_level),
        'suivant', (select jsonb_build_object('niveau', level, 'cout', cost_rare, 'description', description)
                    from public.hq_levels where level = gu.hq_level + 1),
        'rare_en_banque', public._guild_rare_stock(gu.id),
        'max_joueurs', (select max_players from public.hq_levels where level = gu.hq_level)),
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

-- ---------------------------------------------------------------------------
-- Droits

alter table public.hq_levels enable row level security;
alter table public.guild_messages enable row level security;
alter table public.guild_reputation enable row level security;
alter table public.item_types enable row level security;
alter table public.player_items enable row level security;
alter table public.trades enable row level security;

create policy "niveaux de QG lisibles" on public.hq_levels for select to authenticated using (true);
create policy "chat visible par la guilde" on public.guild_messages for select to authenticated
  using (public.is_guild_member(guild_id));
create policy "réputation lisible" on public.guild_reputation for select to authenticated using (true);
create policy "objets lisibles" on public.item_types for select to authenticated using (true);
create policy "coffre visible par son joueur" on public.player_items for select to authenticated
  using (player_id = auth.uid());
create policy "échanges visibles par les deux joueurs" on public.trades for select to authenticated
  using (auth.uid() in (from_player, to_player));

-- Le chat en temps réel (Supabase Realtime), si la publication existe.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.guild_messages;
  end if;
end;
$$;

revoke execute on function public._guild_max_size(uuid) from public;
revoke execute on function public._guild_rare_stock(uuid) from public;
revoke execute on function public._guild_start_bonus(uuid, uuid) from public;
revoke execute on function public._guild_successions() from public;
revoke execute on function public._item_add(uuid, text, int) from public;
revoke execute on function public._expedition_rewards() from public;
revoke execute on function public.start_due_guild_expeditions() from public;
revoke execute on function public.resolve_due_nights() from public;
revoke execute on function public._guild_add(uuid, uuid) from public;

revoke execute on function public.guilde_ameliorer_qg() from public;
revoke execute on function public.je_suis_la() from public;
revoke execute on function public.guilde_ecrire(text) from public;
revoke execute on function public.guilde_chat() from public;
revoke execute on function public.classement_guildes() from public;
revoke execute on function public.objet_vendre(text, int) from public;
revoke execute on function public.echange_proposer(text, text, int, text, int, int) from public;
revoke execute on function public.echange_repondre(bigint, boolean) from public;
revoke execute on function public.echange_annuler(bigint) from public;
revoke execute on function public.mon_coffre() from public;
revoke execute on function public.guilde_lancer_expedition(text, int, int) from public;
revoke execute on function public.guilde_infos() from public;

do $$
declare
  f text;
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    foreach f in array array[
      'public._guild_max_size(uuid)', 'public._guild_rare_stock(uuid)', 'public._guild_start_bonus(uuid, uuid)',
      'public._guild_successions()', 'public._item_add(uuid, text, int)', 'public._expedition_rewards()',
      'public.start_due_guild_expeditions()', 'public.resolve_due_nights()', 'public._guild_add(uuid, uuid)'] loop
      execute format('revoke execute on function %s from anon, authenticated', f);
    end loop;
    foreach f in array array[
      'public.guilde_ameliorer_qg()', 'public.je_suis_la()', 'public.guilde_ecrire(text)', 'public.guilde_chat()',
      'public.classement_guildes()', 'public.objet_vendre(text, int)',
      'public.echange_proposer(text, text, int, text, int, int)', 'public.echange_repondre(bigint, boolean)',
      'public.echange_annuler(bigint)', 'public.mon_coffre()', 'public.guilde_lancer_expedition(text, int, int)',
      'public.guilde_infos()'] loop
      execute format('revoke execute on function %s from anon', f);
      execute format('grant execute on function %s to authenticated', f);
    end loop;
  end if;
end;
$$;

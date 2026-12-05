-- Maddie : crafts du camp, repas, équipement, atelier personnel et atelier de guilde.
-- Voir docs/game-design.md, section Crafts du camp, repas et ateliers hors expédition.

insert into public.balance (key, value, description) values
  ('rain_barrel_water', 2, 'Tonneau de pluie : eau ajoutée chaque matin'),
  ('dormitory_ap', 1, 'Dortoir : PA en plus chaque matin pour chaque vivant'),
  ('smokehouse_rations', 2, 'Fumoir : rations produites chaque matin à partir d''1 vivres'),
  ('equip_blade_defense', 3, 'Lame ouvragée : défense ajoutée au camp au départ'),
  ('guild_provisions', 5, 'Améliorations de guilde : vivres ou eau offerts au départ');

-- ---------------------------------------------------------------------------
-- Améliorations du camp : des chantiers sans défense, avec un effet chaque matin.

insert into public.building_types (code, nom, defense, cost, ap_required, requires) values
  ('tonneau_de_pluie', 'Tonneau de pluie', 0, '{"planche": 2, "corde": 1}', 3, null),
  ('fumoir', 'Fumoir', 0, '{"bois": 3, "pierre": 2}', 4, 'cuisine'),
  ('dortoir', 'Dortoir', 0, '{"planche": 4, "tissu": 3}', 10, 'palissade');

-- Effets du matin, à chaque nouveau jour.
create function public._camp_morning()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status <> 'en_cours' then
    return new;
  end if;
  if public._is_built(new.id, 'tonneau_de_pluie') then
    perform public._stock_add(new.id, 'eau', public.balance_value('rain_barrel_water')::int);
  end if;
  if public._is_built(new.id, 'dortoir') then
    update public.expedition_members set action_points = action_points + public.balance_value('dormitory_ap')::int
    where expedition_id = new.id and alive;
  end if;
  if public._is_built(new.id, 'fumoir')
     and coalesce((select quantity from public.camp_stock where expedition_id = new.id and resource = 'vivres'), 0) > 0 then
    update public.camp_stock set quantity = quantity - 1 where expedition_id = new.id and resource = 'vivres';
    perform public._stock_add(new.id, 'ration', public.balance_value('smokehouse_rations')::int);
  end if;
  return new;
end;
$$;

create trigger expedition_matin
  after update of day on public.expeditions
  for each row
  when (new.day > old.day)
  execute function public._camp_morning();

-- ---------------------------------------------------------------------------
-- Repas : se mangent depuis le sac, avec un bonus.

insert into public.recipes (code, nom, workshop, inputs, output, quantity, artisan_level) values
  ('pain', 'Pain', 'four', '{"vivres": 1, "eau": 1}', 'pain', 2, 0),
  ('bouillon', 'Bouillon d''herbes', 'cuisine', '{"herbes": 1, "vivres": 1, "eau": 1}', 'bouillon', 2, 0),
  ('plat_mijote', 'Plat mijoté', 'cuisine', '{"champignons": 2, "vivres": 1}', 'plat_mijote', 2, 0),
  ('tourte', 'Tourte forestière', 'four', '{"vivres": 2, "champignons": 1, "herbes": 1}', 'tourte', 2, 0);

-- [effet affiché, compte comme boire, PA en plus]
insert into public.usable_items (resource, effet) values
  ('pain', 'Manger'),
  ('bouillon', 'Manger et boire'),
  ('plat_mijote', 'Manger et +1 PA'),
  ('tourte', 'Manger et +2 PA');

create function public._eat_meal(m public.expedition_members, p_meal text, p_drink boolean, p_ap int)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ap int;
begin
  if m.ate_today then
    raise exception 'Vous avez déjà mangé aujourd''hui';
  end if;
  if p_drink and m.drank_today then
    raise exception 'Vous avez déjà bu aujourd''hui';
  end if;
  perform public._bag_add(m, p_meal, -1);
  update public.expedition_members
  set ate_today = true,
      drank_today = drank_today or p_drink,
      action_points = action_points + p_ap
  where expedition_id = m.expedition_id and player_id = m.player_id
  returning action_points into v_ap;
  return v_ap;
end;
$$;

create or replace function public.action_utiliser(p_expedition_id uuid, p_resource text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype := public._acting_member(p_expedition_id);
  v_ap int;
begin
  case p_resource
    when 'tisane' then
      if m.drank_today then
        raise exception 'Vous avez déjà bu aujourd''hui';
      end if;
      perform public._bag_add(m, 'tisane', -1);
      update public.expedition_members
      set drank_today = true, action_points = action_points + public.balance_value('tisane_ap')::int
      where expedition_id = p_expedition_id and player_id = m.player_id
      returning action_points into v_ap;
    when 'remede' then
      perform public._use_perk(m, 'remede', true);
      perform public._bag_add(m, 'remede', -1);
      update public.expedition_members
      set action_points = action_points + public.balance_value('remede_ap')::int
      where expedition_id = p_expedition_id and player_id = m.player_id
      returning action_points into v_ap;
    when 'torche' then
      if m.torch_lit then
        raise exception 'Votre torche est déjà allumée';
      end if;
      perform public._bag_add(m, 'torche', -1);
      update public.expedition_members set torch_lit = true
      where expedition_id = p_expedition_id and player_id = m.player_id
      returning action_points into v_ap;
    when 'pain' then v_ap := public._eat_meal(m, 'pain', false, 0);
    when 'bouillon' then v_ap := public._eat_meal(m, 'bouillon', true, 0);
    when 'plat_mijote' then v_ap := public._eat_meal(m, 'plat_mijote', false, 1);
    when 'tourte' then v_ap := public._eat_meal(m, 'tourte', false, 2);
    when 'ration', 'vivres' then
      perform public.action_manger(p_expedition_id);
      select action_points into v_ap from public.expedition_members
      where expedition_id = p_expedition_id and player_id = m.player_id;
    when 'eau' then
      perform public.action_boire(p_expedition_id);
      select action_points into v_ap from public.expedition_members
      where expedition_id = p_expedition_id and player_id = m.player_id;
    else
      raise exception 'Cet objet ne s''utilise pas';
  end case;
  perform public._log(m, 'utilisation', jsonb_build_object('objet', p_resource));
  return jsonb_build_object('objet', p_resource, 'pa', v_ap);
end;
$$;

-- ---------------------------------------------------------------------------
-- Équipement : un objet du coffre emporté en expédition. Perdu si l'on meurt.

insert into public.item_types (code, nom, kind, zone, value) values
  ('sac_de_cuir', 'Sac de cuir', 'equipement', null, 35),
  ('bottes_de_marche', 'Bottes de marche', 'equipement', null, 35);

create table public.equipment_effects (
  item text primary key references public.item_types (code),
  effet text not null
);

insert into public.equipment_effects (item, effet) values
  ('sac_de_cuir', '+1 place dans le sac'),
  ('bottes_de_marche', '1 déplacement gratuit par jour'),
  ('cape_de_veilleur', 'Monter la garde coûte 1 PA de moins'),
  ('lame_ouvragee', '+3 de défense au camp');

alter table public.profiles add column equipment text references public.item_types (code);
alter table public.expedition_members add column equipment text references public.item_types (code);

create function public.profil_equiper(p_item text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  if p_item is not null and not exists (select 1 from public.equipment_effects where item = p_item) then
    raise exception 'Cet objet ne s''équipe pas';
  end if;
  if p_item is not null and coalesce((select quantity from public.player_items
                                      where player_id = auth.uid() and item = p_item), 0) < 1 then
    raise exception 'Vous n''avez pas cet objet';
  end if;
  update public.profiles set equipment = p_item where id = auth.uid();
end;
$$;

-- Départ : en plus des objets de départ et des actions d'éclat, l'équipement quitte le coffre.
create or replace function public._expedition_departure()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_item text;
  v_equip text;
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

    select equipment into v_equip from public.profiles where id = r.player_id;
    if v_equip is not null and coalesce((select quantity from public.player_items
                                         where player_id = r.player_id and item = v_equip), 0) > 0 then
      perform public._item_add(r.player_id, v_equip, -1);
      update public.expedition_members set equipment = v_equip
      where expedition_id = new.id and player_id = r.player_id;
      if v_equip = 'lame_ouvragee' then
        update public.expeditions set defense = defense + public.balance_value('equip_blade_defense')::int
        where id = new.id;
      end if;
      -- Plus d'exemplaire : l'équipement choisi se vide.
      if coalesce((select quantity from public.player_items where player_id = r.player_id and item = v_equip), 0) = 0 then
        update public.profiles set equipment = null where id = r.player_id;
      end if;
    end if;
  end loop;
  return new;
end;
$$;

-- Fin : les survivants rapportent leur équipement.
create function public._expedition_equipment_back()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
begin
  for r in select player_id, equipment from public.expedition_members
           where expedition_id = new.id and alive and equipment is not null loop
    perform public._item_add(r.player_id, r.equipment, 1);
  end loop;
  return new;
end;
$$;

create trigger expedition_b_equipement
  after update of status on public.expeditions
  for each row
  when (new.status = 'terminee' and old.status <> 'terminee')
  execute function public._expedition_equipment_back();

create or replace function public._bag_capacity(p_member public.expedition_members)
returns int
language sql
stable
security definer
set search_path = ''
as $$
  select (public.balance_value('bag_capacity')
          + case when public.account_level(p_member.player_id) >= 10 then 1 else 0 end
          + case when public.account_level(p_member.player_id) >= 50 then 1 else 0 end
          + case when public._perk(p_member, 'eclaireur', 40) then 1 else 0 end
          + case when p_member.equipment = 'sac_de_cuir' then 1 else 0 end)::int;
$$;

-- Déplacements gratuits : éclaireur (2, 3 au niveau 10) et bottes de marche (+1).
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
  v_free_moves int;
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

  v_free_moves := (case when m.role = 'eclaireur' then public.balance_value('scout_free_moves') else 0 end
                   + case when public._perk(m, 'eclaireur', 10) then 1 else 0 end
                   + case when m.equipment = 'bottes_de_marche' then 1 else 0 end)::int;
  v_free := m.free_moves_used < v_free_moves;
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

-- Garde : garde niveau 20 sans PA, cape de veilleur 1 PA de moins.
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
    perform public._spend_ap(m, greatest(public.balance_value('guard_cost')::int
                                         - case when m.equipment = 'cape_de_veilleur' then 1 else 0 end, 0));
  end if;
  update public.expedition_members set on_guard = true
  where expedition_id = p_expedition_id and player_id = m.player_id;
  perform public._log(m, 'garde', '{}'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Atelier personnel : hors expédition, avec ses trophées et ses écus.

create table public.player_recipes (
  code text primary key,
  nom text not null,
  inputs jsonb not null,       -- objets du coffre
  ecus int not null default 0,
  output text not null references public.item_types (code)
);

insert into public.player_recipes (code, nom, inputs, ecus, output) values
  ('sac_de_cuir', 'Sac de cuir', '{"croc_de_loup": 2, "soie_d_araignee": 1}', 20, 'sac_de_cuir'),
  ('bottes_de_marche', 'Bottes de marche', '{"ecaille_de_kobold": 2, "oreille_de_gobelin": 1}', 20, 'bottes_de_marche'),
  ('cape_de_veilleur', 'Cape de veilleur', '{"soie_d_araignee": 2, "ecorce_corrompue": 1}', 30, 'cape_de_veilleur'),
  ('lame_ouvragee', 'Lame ouvragée', '{"dent_de_troll": 1, "ecaille_de_kobold": 1}', 40, 'lame_ouvragee');

create function public.objet_fabriquer(p_code text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.player_recipes%rowtype;
  i record;
begin
  if auth.uid() is null then
    raise exception 'Joueur non connecté';
  end if;
  select * into r from public.player_recipes where code = p_code;
  if not found then
    raise exception 'Recette inconnue';
  end if;
  if (select ecus from public.profiles where id = auth.uid()) < r.ecus then
    raise exception 'Il faut % écus', r.ecus;
  end if;
  for i in select key, value::int as qty from jsonb_each_text(r.inputs) loop
    perform public._item_add(auth.uid(), i.key, -i.qty);
  end loop;
  update public.profiles set ecus = ecus - r.ecus where id = auth.uid();
  perform public._item_add(auth.uid(), r.output, 1);
end;
$$;

-- ---------------------------------------------------------------------------
-- Atelier de guilde : les officiers transforment les ressources de la banque
-- en objets pour un membre ou en améliorations permanentes de la guilde.

create table public.guild_recipes (
  code text primary key,
  nom text not null,
  inputs jsonb not null,       -- ressources de la banque
  kind text not null check (kind in ('objet', 'amelioration')),
  output text not null,        -- objet (item_types) ou code d'amélioration
  hq_level int not null default 1,
  effet text not null
);

insert into public.guild_recipes (code, nom, inputs, kind, output, hq_level, effet) values
  ('g_sac_de_cuir', 'Sac de cuir', '{"tissu": 3, "corde": 1}', 'objet', 'sac_de_cuir', 1, '+1 place dans le sac'),
  ('g_bottes_de_marche', 'Bottes de marche', '{"tissu": 2, "fer": 2}', 'objet', 'bottes_de_marche', 1, '1 déplacement gratuit par jour'),
  ('g_cape_de_veilleur', 'Cape de veilleur', '{"tissu": 3, "bois_de_coeur": 5}', 'objet', 'cape_de_veilleur', 2, 'La garde coûte 1 PA de moins'),
  ('g_lame_ouvragee', 'Lame ouvragée', '{"fer": 4, "minerai_rare": 5}', 'objet', 'lame_ouvragee', 2, '+3 de défense au camp'),
  ('caisse_de_vivres', 'Caisse de vivres', '{"bois": 10, "vivres": 20}', 'amelioration', 'caisse_de_vivres', 1, '+5 vivres au départ de chaque expédition de guilde'),
  ('tonneaux_de_guilde', 'Tonneaux de guilde', '{"bois": 10, "fer": 4}', 'amelioration', 'tonneaux_de_guilde', 1, '+5 eau au départ de chaque expédition de guilde'),
  ('plans_d_atelier', 'Plans d''atelier', '{"planche": 6, "minerai_rare": 20}', 'amelioration', 'plans_d_atelier', 2, 'Établi déjà monté au départ'),
  ('cuisine_de_campagne', 'Cuisine de campagne', '{"pierre": 10, "bois_de_coeur": 20}', 'amelioration', 'cuisine_de_campagne', 3, 'Cuisine déjà montée au départ');

create table public.guild_upgrades (
  guild_id uuid not null references public.guilds (id) on delete cascade,
  code text not null,
  created_at timestamptz not null default now(),
  primary key (guild_id, code)
);

create function public.guilde_fabriquer(p_code text, p_pseudo text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('officier');
  r public.guild_recipes%rowtype;
  i record;
  v_have int;
  v_to uuid;
begin
  select * into r from public.guild_recipes where code = p_code;
  if not found then
    raise exception 'Recette inconnue';
  end if;
  if (select hq_level from public.guilds where id = g.guild_id) < r.hq_level then
    raise exception 'Il faut le quartier général niveau %', r.hq_level;
  end if;
  if r.kind = 'amelioration' and exists (select 1 from public.guild_upgrades where guild_id = g.guild_id and code = r.output) then
    raise exception 'Amélioration déjà construite';
  end if;
  if r.kind = 'objet' then
    select gm.player_id into v_to from public.guild_members gm join public.profiles p on p.id = gm.player_id
    where gm.guild_id = g.guild_id and p.pseudo = p_pseudo;
    if v_to is null then
      raise exception 'Choisissez un membre de la guilde';
    end if;
  end if;

  for i in select key, value::int as qty from jsonb_each_text(r.inputs) loop
    select quantity into v_have from public.guild_bank where guild_id = g.guild_id and resource = i.key for update;
    if coalesce(v_have, 0) < i.qty then
      raise exception 'La banque n''a pas assez de %', i.key;
    end if;
  end loop;
  update public.guild_bank b set quantity = b.quantity - c.value::int
  from jsonb_each_text(r.inputs) c
  where b.guild_id = g.guild_id and b.resource = c.key;

  if r.kind = 'objet' then
    perform public._item_add(v_to, r.output, 1);
    perform public._guild_log(g.guild_id, v_to, 'atelier_objet', jsonb_build_object('objet', r.nom, 'par', g.player_id));
  else
    insert into public.guild_upgrades (guild_id, code) values (g.guild_id, r.output);
    perform public._guild_log(g.guild_id, g.player_id, 'atelier_amelioration', jsonb_build_object('amelioration', r.nom));
  end if;
end;
$$;

-- Bonus de départ : ceux du quartier général, puis ceux des améliorations de guilde.
alter function public._guild_start_bonus(uuid, uuid) rename to _guild_hq_bonus;

create function public._guild_start_bonus(p_expedition_id uuid, p_guild_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_bonus jsonb := public._guild_hq_bonus(p_expedition_id, p_guild_id);
  v_code text;
begin
  for v_code in select code from public.guild_upgrades where guild_id = p_guild_id order by code loop
    case v_code
      when 'caisse_de_vivres' then
        perform public._stock_add(p_expedition_id, 'vivres', public.balance_value('guild_provisions')::int);
      when 'tonneaux_de_guilde' then
        perform public._stock_add(p_expedition_id, 'eau', public.balance_value('guild_provisions')::int);
      when 'plans_d_atelier', 'cuisine_de_campagne' then
        insert into public.buildings (expedition_id, code, progress, built)
        select p_expedition_id, t.code, t.ap_required, true from public.building_types t
        where t.code = case v_code when 'plans_d_atelier' then 'etabli' else 'cuisine' end
        on conflict (expedition_id, code) do update set built = true, progress = excluded.progress;
      else
        null;
    end case;
    v_bonus := v_bonus || jsonb_build_object(v_code, true);
  end loop;
  return v_bonus;
end;
$$;

-- Atelier de guilde pour le client.
create function public.guilde_atelier()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  g public.guild_members%rowtype := public._require_rank('membre');
  v_level int;
begin
  select hq_level into v_level from public.guilds where id = g.guild_id;
  return coalesce((
    select jsonb_agg(jsonb_build_object('code', r.code, 'nom', r.nom, 'type', r.kind, 'ingredients', r.inputs,
      'effet', r.effet, 'niveau_qg', r.hq_level, 'debloquee', v_level >= r.hq_level,
      'construite', exists (select 1 from public.guild_upgrades u where u.guild_id = g.guild_id and u.code = r.output),
      'possible', not exists (select 1 from jsonb_each_text(r.inputs) c
                              where coalesce((select quantity from public.guild_bank b
                                              where b.guild_id = g.guild_id and b.resource = c.key), 0) < c.value::int))
      order by r.kind desc, r.hq_level, r.code)
    from public.guild_recipes r), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Droits

alter table public.equipment_effects enable row level security;
alter table public.player_recipes enable row level security;
alter table public.guild_recipes enable row level security;
alter table public.guild_upgrades enable row level security;

create policy "effets d'équipement lisibles" on public.equipment_effects for select to authenticated using (true);
create policy "recettes personnelles lisibles" on public.player_recipes for select to authenticated using (true);
create policy "recettes de guilde lisibles" on public.guild_recipes for select to authenticated using (true);
create policy "améliorations visibles par la guilde" on public.guild_upgrades for select to authenticated
  using (public.is_guild_member(guild_id));

do $$
declare
  f text;
begin
  foreach f in array array[
    'public._camp_morning()', 'public._eat_meal(public.expedition_members, text, boolean, int)',
    'public._expedition_departure()', 'public._expedition_equipment_back()',
    'public._bag_capacity(public.expedition_members)', 'public._guild_hq_bonus(uuid, uuid)',
    'public._guild_start_bonus(uuid, uuid)'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke execute on function %s from anon, authenticated', f);
    end if;
  end loop;
  foreach f in array array[
    'public.action_utiliser(uuid, text)', 'public.profil_equiper(text)', 'public.action_deplacer(uuid, int, int)',
    'public.action_garde(uuid)', 'public.objet_fabriquer(text)', 'public.guilde_fabriquer(text, text)',
    'public.guilde_atelier()'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke execute on function %s from anon', f);
      execute format('grant execute on function %s to authenticated', f);
    end if;
  end loop;
end;
$$;

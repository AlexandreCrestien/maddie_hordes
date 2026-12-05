-- Maddie : nouvelles ressources, ateliers, recettes et objets à utiliser.
-- Forêt : herbes, champignons, résine. Mine : charbon, argile.
-- Ateliers : forge (lingots), four (briques), apothicairerie (remèdes).
-- Objets à utiliser depuis le sac : tisane (compte comme boire, +1 PA), remède (+3 PA, une fois par jour).
-- Voir docs/game-design.md, section Ressources et crafts.

insert into public.balance (key, value, description) values
  ('tisane_ap', 1, 'PA rendus par une tisane (qui compte aussi comme boire)'),
  ('remede_ap', 3, 'PA rendus par un remède, une fois par jour');

-- Fouille : nouvelles ressources (les poids existants restent).
insert into public.zone_loot (zone, resource, weight) values
  ('foret', 'herbes', 3),
  ('foret', 'champignons', 2),
  ('foret', 'resine', 2),
  ('mine', 'charbon', 3),
  ('mine', 'argile', 2);

-- Nouveaux ateliers et chantier de défense.
insert into public.building_types (code, nom, defense, cost, ap_required, requires) values
  ('forge', 'Forge', 0, '{"pierre": 3, "fer": 1}', 4, null),
  ('four', 'Four', 0, '{"pierre": 2, "argile": 2}', 3, null),
  ('apothicairerie', 'Apothicairerie', 0, '{"planche": 2, "herbes": 2}', 3, null),
  ('mur_de_briques', 'Mur de briques', 30, '{"brique": 6, "lingot": 1}', 8, 'palissade');

-- Nouvelles recettes. Dans chaque atelier, du plus simple au plus avancé.
insert into public.recipes (code, nom, workshop, inputs, output, quantity, artisan_level) values
  ('torche', 'Torche', 'etabli', '{"bois": 1, "resine": 1}', 'torche', 2, 0),
  ('lingot', 'Lingot', 'forge', '{"fer": 2, "charbon": 1}', 'lingot', 1, 0),
  ('chausse_trapes', 'Chausse-trapes', 'forge', '{"lingot": 1, "bois": 1}', 'defense', 5, 0),
  ('lames_de_rempart', 'Lames de rempart', 'forge', '{"lingot": 2, "planche": 1}', 'defense', 12, 0),
  ('brique', 'Briques', 'four', '{"argile": 2, "charbon": 1}', 'brique', 2, 0),
  ('pot_de_poix', 'Pots de poix', 'four', '{"resine": 2, "charbon": 1}', 'defense', 7, 0),
  ('tisane', 'Tisane', 'cuisine', '{"herbes": 1, "eau": 1}', 'tisane', 2, 0),
  ('soupe_champignons', 'Soupe aux champignons', 'cuisine', '{"champignons": 2, "eau": 1}', 'ration', 3, 0),
  ('remede', 'Remède', 'apothicairerie', '{"herbes": 2, "resine": 1}', 'remede', 1, 0),
  ('baume', 'Baume', 'apothicairerie', '{"herbes": 1, "champignons": 1, "eau": 1}', 'remede', 2, 0);

-- Une torche rend une fouille sûre : utilisée depuis le sac, la prochaine fouille trouve à coup sûr.
alter table public.expedition_members add column torch_lit boolean not null default false;

create or replace function public.action_fouiller(p_expedition_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.expedition_members%rowtype := public._acting_member(p_expedition_id);
  v_chance numeric;
begin
  v_chance := least(public.balance_value('search_find_chance')
                    + case when public._perk(m, 'eclaireur', 20) then 0.1 else 0 end, 1);
  if m.torch_lit then
    v_chance := 1;
    update public.expedition_members set torch_lit = false
    where expedition_id = p_expedition_id and player_id = m.player_id;
  end if;
  return public._fouiller(m, public.balance_value('search_cost')::int, v_chance);
end;
$$;

-- Utiliser un objet du sac.
create function public.action_utiliser(p_expedition_id uuid, p_resource text)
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

-- Les objets utilisables, pour le client.
create table public.usable_items (
  resource text primary key,
  effet text not null
);

insert into public.usable_items (resource, effet) values
  ('ration', 'Manger'),
  ('vivres', 'Manger'),
  ('eau', 'Boire'),
  ('tisane', 'Boire et +1 PA'),
  ('remede', '+3 PA, une fois par jour'),
  ('torche', 'La prochaine fouille trouve à coup sûr');

alter table public.usable_items enable row level security;
create policy "objets utilisables lisibles" on public.usable_items for select to authenticated using (true);

-- La torche s'éteint la nuit.
create or replace function public._reset_torches()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.expedition_members set torch_lit = false where expedition_id = new.id and torch_lit;
  return new;
end;
$$;

create trigger expedition_nuit_torches
  after update of day on public.expeditions
  for each row
  when (new.day <> old.day)
  execute function public._reset_torches();

revoke execute on function public._reset_torches() from public;
revoke execute on function public.action_utiliser(uuid, text) from public;
revoke execute on function public.action_fouiller(uuid) from public;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke execute on function public._reset_torches() from anon, authenticated;
    revoke execute on function public.action_utiliser(uuid, text) from anon;
    grant execute on function public.action_utiliser(uuid, text) to authenticated;
    revoke execute on function public.action_fouiller(uuid) from anon;
    grant execute on function public.action_fouiller(uuid) to authenticated;
  end if;
end;
$$;

-- Tests des actions de la journée. Lancer : cd server && npx supabase test db
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

-- Valeurs d'avant la migration cohésion : ce fichier teste ses règles seules
-- (la cohésion, les provisions par joueur et le reste ont leurs tests dans cohesion.test.sql).
update balance set value = 1 where key in ('cohesion_attack_min', 'cohesion_attack_max');
update balance set value = 0 where key in ('start_water_per_player', 'start_food_per_player', 'launch_requires_builder');
update balance set value = 0.5 where key = 'wave_per_day_squared';
update balance set value = 3 where key = 'tile_searches';

select * from no_plan();

-- Joue en tant que le joueur donné (comme le ferait le jeton du client).
create function pg_temp.en_tant_que(p_id text) returns void language sql as $$
  select set_config('request.jwt.claims', case when p_id is null then '' else json_build_object('sub', p_id)::text end, true);
$$;

insert into auth.users (id)
select ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid
from generate_series(1, 4) i;
insert into profiles (id, pseudo)
select id, 'joueur_' || right(id::text, 2) from auth.users
where id::text like '00000000-0000-0000-0000-0000000000%';

-- Expédition A, dans la mine, en cours. Gisement en (3, -2).
insert into expeditions (id, zone, status, day, started_at)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'mine', 'en_cours', 1, now());
insert into expedition_members (expedition_id, player_id, role, alive)
values
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000001', 'garde', true),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000002', 'garde', false);

-- Pour des tests prévisibles, la fouille trouve toujours quelque chose.
update balance set value = 1 where key = 'search_find_chance';

-- Connexion et appartenance
select pg_temp.en_tant_que(null);
select throws_ok($$ select action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', 1, 0) $$,
  'P0001', 'Joueur non connecté', 'il faut être connecté');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000004');
select throws_ok($$ select action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', 1, 0) $$,
  'P0001', 'Vous ne faites pas partie de cette expédition', 'il faut être membre de l''expédition');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000002');
select throws_ok($$ select action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', 1, 0) $$,
  'P0001', 'Vous êtes mort', 'un mort ne peut plus agir');

-- Déplacement
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000001');
select throws_ok($$ select action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', 1, 1) $$,
  'P0001', 'Déplacement d''une seule case à la fois', 'pas de déplacement en diagonale');
select is(action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', 1, 0),
  '{"x": 1, "y": 0, "pa": 5}'::jsonb, 'se déplacer coûte 1 PA');

update expedition_members set pos_x = 4 where player_id = '00000000-0000-0000-0000-000000000001';
select throws_ok($$ select action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', 1, 0) $$,
  'P0001', 'Hors de la carte', 'on ne sort pas de la grille 9 × 9');
update expedition_members set pos_x = 1 where player_id = '00000000-0000-0000-0000-000000000001';

update expedition_members set action_points = 0 where player_id = '00000000-0000-0000-0000-000000000001';
select throws_ok($$ select action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', -1, 0) $$,
  'P0001', 'Pas assez de points d''action', 'sans PA, pas d''action');
update expedition_members set action_points = 5 where player_id = '00000000-0000-0000-0000-000000000001';

-- Fouille
create temp table r as select action_fouiller('aaaaaaaa-0000-0000-0000-000000000000') as res;
select ok((select res->>'trouve' from r) in (select resource from zone_loot where zone = 'mine'), 'la fouille trouve un butin de la mine');
select is((select (res->>'fouilles_restantes')::int from r), 2, 'la case a encore 2 fouilles');
select is((select (res->>'pa')::int from r), 4, 'fouiller coûte 1 PA');
select is((select sum(quantity)::int from inventory where player_id = '00000000-0000-0000-0000-000000000001'), 1,
  'l''objet trouvé est dans le sac');

update tiles set searches_left = 0 where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000';
select throws_ok($$ select action_fouiller('aaaaaaaa-0000-0000-0000-000000000000') $$,
  'P0001', 'Cette case est épuisée', 'une case épuisée ne donne plus rien');

-- Récolte du gisement
select throws_ok($$ select action_recolter('aaaaaaaa-0000-0000-0000-000000000000') $$,
  'P0001', 'Il faut être sur la case du gisement', 'on ne récolte que sur le gisement');
update expedition_members m set pos_x = e.deposit_x, pos_y = e.deposit_y from expeditions e
where e.id = m.expedition_id and m.player_id = '00000000-0000-0000-0000-000000000001'
  and m.expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000';
select is(action_recolter('aaaaaaaa-0000-0000-0000-000000000000'),
  '{"recolte": "minerai_rare", "pa": 2}'::jsonb, 'récolter donne la ressource rare pour 2 PA');

-- Sac plein
delete from inventory where player_id = '00000000-0000-0000-0000-000000000001' and resource <> 'minerai_rare';
insert into inventory (expedition_id, player_id, resource, quantity)
values ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000001', 'pierre', 4);
select throws_ok($$ select action_fouiller('aaaaaaaa-0000-0000-0000-000000000000') $$,
  'P0001', 'Votre sac est plein', 'sac plein : pas de fouille');
delete from inventory where player_id = '00000000-0000-0000-0000-000000000001' and resource = 'pierre';

-- Dépôt à la réserve
select throws_ok($$ select action_deposer('aaaaaaaa-0000-0000-0000-000000000000', 'minerai_rare', 1) $$,
  'P0001', 'Il faut être au camp', 'on ne dépose qu''au camp');
update expedition_members set pos_x = 0, pos_y = 0 where player_id = '00000000-0000-0000-0000-000000000001';
select lives_ok($$ select action_deposer('aaaaaaaa-0000-0000-0000-000000000000', 'minerai_rare', 1) $$,
  'dépôt au camp');
select is((select quantity from camp_stock where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and resource = 'minerai_rare'), 1, 'la réserve reçoit le minerai');
select is((select quantity from inventory where player_id = '00000000-0000-0000-0000-000000000001' and resource = 'minerai_rare'), 0,
  'le sac est vidé');
select is((select count(*)::int from journal where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and kind = 'depot'), 1, 'le dépôt est inscrit au journal');
select throws_ok($$ select action_deposer('aaaaaaaa-0000-0000-0000-000000000000', 'minerai_rare', 1) $$,
  'P0001', 'Vous n''avez pas assez de minerai_rare', 'on ne dépose que ce qu''on a');

-- Retrait de la réserve et limite quotidienne
insert into camp_stock (expedition_id, resource, quantity)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'eau', 5);
select throws_ok($$ select action_prendre('aaaaaaaa-0000-0000-0000-000000000000', 'fer', 1) $$,
  'P0001', 'La réserve n''a pas assez de fer', 'on ne prend que ce que la réserve contient');
select lives_ok($$ select action_prendre('aaaaaaaa-0000-0000-0000-000000000000', 'eau', 2) $$, 'prendre 2 eaux');
select is((select quantity from camp_stock where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and resource = 'eau'), 3, 'la réserve diminue');
select throws_ok($$ select action_prendre('aaaaaaaa-0000-0000-0000-000000000000', 'eau', 1) $$,
  'P0001', 'Limite de retrait du jour atteinte', 'pas plus de 2 objets pris par jour');

-- Boire et manger
select lives_ok($$ select action_boire('aaaaaaaa-0000-0000-0000-000000000000') $$, 'boire');
select is((select drank_today from expedition_members where player_id = '00000000-0000-0000-0000-000000000001'), true,
  'le joueur a bu aujourd''hui');
select is((select quantity from inventory where player_id = '00000000-0000-0000-0000-000000000001' and resource = 'eau'), 1,
  'boire consomme une eau');
select throws_ok($$ select action_boire('aaaaaaaa-0000-0000-0000-000000000000') $$,
  'P0001', 'Vous avez déjà bu aujourd''hui', 'une seule eau par jour');
select throws_ok($$ select action_manger('aaaaaaaa-0000-0000-0000-000000000000') $$,
  'P0001', 'Vous n''avez pas assez de vivres', 'manger demande des vivres');

-- Porte
select lives_ok($$ select action_porte('aaaaaaaa-0000-0000-0000-000000000000', false) $$, 'fermer la porte');
select is((select gate_open from expeditions where id = 'aaaaaaaa-0000-0000-0000-000000000000'), false, 'la porte est fermée');

-- Inscription
insert into expeditions (id, zone, status, max_players)
values ('bbbbbbbb-0000-0000-0000-000000000000', 'foret', 'inscription', 2);
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000003');
select lives_ok($$ select action_rejoindre('bbbbbbbb-0000-0000-0000-000000000000', 'artisan') $$, 'rejoindre une expédition');
select throws_ok($$ select action_rejoindre('bbbbbbbb-0000-0000-0000-000000000000', 'artisan') $$,
  'P0001', 'Vous êtes déjà inscrit', 'pas de double inscription');
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000004');
select lives_ok($$ select action_rejoindre('bbbbbbbb-0000-0000-0000-000000000000', 'garde') $$, 'deuxième joueur inscrit');
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000001');
select throws_ok($$ select action_rejoindre('bbbbbbbb-0000-0000-0000-000000000000', 'garde') $$,
  'P0001', 'Expédition complète', 'pas plus de joueurs que le maximum');

-- Droits
select is(has_function_privilege('authenticated', 'public.action_deplacer(uuid, int, int)', 'execute'), true,
  'un joueur connecté peut agir');
select is(has_function_privilege('anon', 'public.action_deplacer(uuid, int, int)', 'execute'), false,
  'un visiteur ne peut pas agir');
select is(has_function_privilege('authenticated', 'public._bag_add(public.expedition_members, text, int)', 'execute'), false,
  'les outils internes ne sont pas appelables par les joueurs');

select * from finish();
rollback;

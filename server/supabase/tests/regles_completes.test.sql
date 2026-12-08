-- Tests des règles complètes : chantiers, craft, rôles, garde, nuit complétée.
-- Lancer : cd server && npx supabase test db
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

create function pg_temp.en_tant_que(p_id text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_id)::text, true);
$$;

insert into auth.users (id)
select ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid
from generate_series(1, 8) i;
insert into profiles (id, pseudo)
select id, 'joueur_' || right(id::text, 2) from auth.users
where id::text like '00000000-0000-0000-0000-0000000000%';

-- Expédition A : un joueur par rôle, tous au camp.
insert into expeditions (id, zone, status, day, defense, gate_open, started_at)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'mine', 'en_cours', 1, 0, false, now());

insert into expedition_members (expedition_id, player_id, role, last_action_day)
values
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000001', 'batisseur', 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000002', 'eclaireur', 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000003', 'artisan', 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000004', 'intendant', 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000005', 'garde', 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000006', 'intendant', 1);

insert into camp_stock (expedition_id, resource, quantity)
select 'aaaaaaaa-0000-0000-0000-000000000000', r, q
from (values ('bois', 20), ('pierre', 20), ('fer', 5), ('tissu', 4), ('vivres', 5), ('eau', 5)) v(r, q);

-- Chantiers
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000001');
select throws_ok($$ select action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'herse', 1) $$,
  'P0001', 'Il faut d''abord construire : palissade', 'la herse demande une palissade');
select throws_ok($$ select action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'catapulte', 1) $$,
  'P0001', 'Chantier inconnu : catapulte', 'chantier inconnu refusé');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000005');
select is(action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'palissade', 1),
  '{"progression": 1, "requis": 4, "termine": false, "pa": 5}'::jsonb, 'un joueur ordinaire avance d''1 par PA');
select is((select quantity from camp_stock where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and resource = 'bois'), 17, 'lancer la palissade prend 3 bois à la réserve');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000001');
select is(action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'palissade', 6),
  '{"progression": 4, "requis": 4, "termine": true, "pa": 4}'::jsonb,
  'le bâtisseur avance de 2 par PA et ne dépense que les PA nécessaires');
select is((select defense from expeditions where id = 'aaaaaaaa-0000-0000-0000-000000000000'), 10,
  'la palissade terminée ajoute 10 de défense');
select throws_ok($$ select action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'palissade', 1) $$,
  'P0001', 'Ce chantier est déjà terminé', 'pas de double construction');
select is((select count(*)::int from journal where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and kind = 'construction'), 1, 'la construction est au journal');

update expedition_members set pos_x = 1 where player_id = '00000000-0000-0000-0000-000000000001';
select throws_ok($$ select action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'fosse', 1) $$,
  'P0001', 'Il faut être au camp', 'on ne construit qu''au camp');
update expedition_members set pos_x = 0 where player_id = '00000000-0000-0000-0000-000000000001';

-- Établi et craft
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000003');
select throws_ok($$ select action_fabriquer('aaaaaaaa-0000-0000-0000-000000000000', 'planche') $$,
  'P0001', 'Il faut d''abord construire : etabli', 'pas de craft sans établi');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000001');
select is((action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'etabli', 2)->>'termine')::boolean, true,
  'l''établi est construit');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000003');
select is(action_fabriquer('aaaaaaaa-0000-0000-0000-000000000000', 'planche'),
  '{"produit": "planche", "quantite": 1, "pa": 6}'::jsonb, 'l''artisan fabrique sans dépenser de PA');
select is((select quantity from camp_stock where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and resource = 'planche'), 1, 'la planche va dans la réserve');
select is((select quantity from camp_stock where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and resource = 'bois'), 12, 'la planche coûte 2 bois');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000005');
select is(action_fabriquer('aaaaaaaa-0000-0000-0000-000000000000', 'piege'),
  '{"produit": "defense", "quantite": 3, "pa": 4}'::jsonb, 'un autre joueur paie 1 PA');
select is((select defense from expeditions where id = 'aaaaaaaa-0000-0000-0000-000000000000'), 13,
  'le piège ajoute 3 de défense');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000003');
select lives_ok($$ select action_fabriquer('aaaaaaaa-0000-0000-0000-000000000000', 'corde') $$, 'première corde');
select lives_ok($$ select action_fabriquer('aaaaaaaa-0000-0000-0000-000000000000', 'corde') $$, 'deuxième corde');
select throws_ok($$ select action_fabriquer('aaaaaaaa-0000-0000-0000-000000000000', 'corde') $$,
  'P0001', 'La réserve n''a pas assez de tissu', 'pas de craft sans les ressources');

-- Cuisine et rations
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000001');
select is((action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'cuisine', 1)->>'termine')::boolean, true,
  'la cuisine est construite');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000004');
select is((action_fabriquer('aaaaaaaa-0000-0000-0000-000000000000', 'ration')->>'quantite')::int, 2,
  'l''intendant cuisine une ration de plus');
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000005');
select is((action_fabriquer('aaaaaaaa-0000-0000-0000-000000000000', 'ration')->>'quantite')::int, 1,
  'un autre joueur cuisine une seule ration');

select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000004');
select lives_ok($$ select action_prendre('aaaaaaaa-0000-0000-0000-000000000000', 'ration', 1) $$, 'prendre une ration');
select lives_ok($$ select action_manger('aaaaaaaa-0000-0000-0000-000000000000') $$, 'manger');
select is((select quantity from inventory where player_id = '00000000-0000-0000-0000-000000000004' and resource = 'ration'), 0,
  'manger consomme la ration en priorité');

-- Éclaireur : 2 déplacements gratuits par jour
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000002');
select is((action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', 1, 0)->>'pa')::int, 6, 'premier déplacement gratuit');
select is((action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', -1, 0)->>'pa')::int, 6, 'deuxième déplacement gratuit');
select is((action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', 1, 0)->>'pa')::int, 5, 'le troisième coûte 1 PA');
select is((action_deplacer('aaaaaaaa-0000-0000-0000-000000000000', -1, 0)->>'pa')::int, 4, 'retour au camp');

-- Garde
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000005');
select lives_ok($$ select action_garde('aaaaaaaa-0000-0000-0000-000000000000') $$, 'le Garde monte la garde');
select is((select action_points from expedition_members where player_id = '00000000-0000-0000-0000-000000000005'), 1,
  'monter la garde coûte 2 PA');
select throws_ok($$ select action_garde('aaaaaaaa-0000-0000-0000-000000000000') $$,
  'P0001', 'Vous montez déjà la garde', 'une seule garde par nuit');
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000006');
select lives_ok($$ select action_garde('aaaaaaaa-0000-0000-0000-000000000000') $$, 'un intendant monte aussi la garde');

-- Tour de guet
select throws_ok($$ select prevision_attaque('aaaaaaaa-0000-0000-0000-000000000000') $$,
  'P0001', 'Il faut d''abord construire : tour_de_guet', 'pas de prévision sans tour de guet');
insert into buildings (expedition_id, code, progress, built)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'tour_de_guet', 6, true),
       ('aaaaaaaa-0000-0000-0000-000000000000', 'puits', 4, true);
select is(prevision_attaque('aaaaaaaa-0000-0000-0000-000000000000'), 10, 'la tour annonce l''attaque de la nuit');

-- Nuit : gardes, puits, remises à zéro
select is((select quantity from camp_stock where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and resource = 'eau'
           and expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000'), 5, 'eau avant la nuit');
create temp table nuit as select resolve_night('aaaaaaaa-0000-0000-0000-000000000000', 1) as res;
select is((select (res->>'defense_gardes')::int from nuit), 15, 'gardes : 10 pour le Garde, 5 pour l''autre');
select is((select (res->>'defense')::int from nuit), 28, 'défense totale : camp 13 + gardes 15');
select is((select quantity from camp_stock where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and resource = 'eau'
           and expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000'), 8, 'le puits ajoute 3 eaux au matin');
select is((select count(*)::int from expedition_members
           where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and (on_guard or free_moves_used > 0)), 0,
  'gardes et déplacements gratuits remis à zéro');

-- Nuit : renvoi d'un inactif, son sac va à la réserve
insert into expeditions (id, zone, status, day, defense, gate_open, started_at)
values ('bbbbbbbb-0000-0000-0000-000000000000', 'mine', 'en_cours', 3, 1000, false, now());
insert into expedition_members (expedition_id, player_id, role, last_action_day, ate_today, drank_today)
values
  ('bbbbbbbb-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000007', 'garde', 3, true, true),
  ('bbbbbbbb-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000008', 'garde', 1, true, true);
insert into inventory (expedition_id, player_id, resource, quantity)
values ('bbbbbbbb-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000008', 'fer', 2);

select is((resolve_night('bbbbbbbb-0000-0000-0000-000000000000', 3)->>'renvoyes')::int, 1,
  'un joueur sans action depuis 2 jours est renvoyé');
select is((select alive from expedition_members where player_id = '00000000-0000-0000-0000-000000000007'), true,
  'le joueur actif reste');
select is((select quantity from camp_stock where expedition_id = 'bbbbbbbb-0000-0000-0000-000000000000' and resource = 'fer'), 2,
  'le sac du joueur sorti est versé à la réserve');
select is((select count(*)::int from inventory where player_id = '00000000-0000-0000-0000-000000000008'), 0,
  'son sac est vide');

-- Droits
select is(has_function_privilege('authenticated', 'public.action_chantier(uuid, text, int)', 'execute'), true,
  'un joueur connecté peut construire');
select is(has_function_privilege('anon', 'public.action_garde(uuid)', 'execute'), false,
  'un visiteur ne peut pas monter la garde');
select is(has_function_privilege('authenticated', 'public._stock_consume(uuid, jsonb)', 'execute'), false,
  'les outils internes ne sont pas appelables');

select * from finish();
rollback;

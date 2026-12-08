-- Tests de la résolution de minuit. Lancer : cd server && npx supabase test db
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

-- Valeurs d'avant la migration cohésion : ce fichier teste ses règles seules
-- (la cohésion, les provisions par joueur et le reste ont leurs tests dans cohesion.test.sql).
update balance set value = 1 where key in ('cohesion_attack_min', 'cohesion_attack_max');
update balance set value = 0 where key in ('start_water_per_player', 'start_food_per_player', 'launch_requires_builder');
update balance set value = 0.5 where key = 'wave_per_day_squared';
update balance set value = 3 where key = 'tile_searches';

select plan(26);

-- Force des vagues
select is(attack_strength(1), 10, 'nuit 1 : attaque de 10');
select is(attack_strength(2), 15, 'nuit 2 : attaque de 15 (14,5 arrondi)');
select is(attack_strength(30), 547, 'nuit 30 : attaque de 547');

-- Joueurs de test
insert into auth.users (id)
select ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid
from generate_series(1, 20) i;

insert into profiles (id, pseudo)
select id, 'joueur_' || right(id::text, 2) from auth.users
where id::text like '00000000-0000-0000-0000-0000000000%';

-- Expédition A : nuit 1, porte fermée, grosse défense. Teste faim, soif et sorties.
insert into expeditions (id, zone, status, day, defense, gate_open, started_at)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'foret', 'en_cours', 1, 100, false, now());

insert into expedition_members
  (expedition_id, player_id, role, pos_x, pos_y, ate_today, drank_today, days_without_water)
values
  -- 01 : au camp, a mangé et bu
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000001', 'garde', 0, 0, true, true, 0),
  -- 02 : resté dehors
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000002', 'eclaireur', 1, 0, true, true, 0),
  -- 03 : deuxième jour sans eau
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000003', 'artisan', 0, 0, true, false, 1),
  -- 04 : a mangé, pas bu (premier jour)
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000004', 'batisseur', 0, 0, true, false, 0),
  -- 05 : n'a ni mangé ni bu (premier jour)
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000005', 'intendant', 0, 0, false, false, 0);

select isnt(resolve_night('aaaaaaaa-0000-0000-0000-000000000000', 1), null, 'la nuit 1 est résolue');

select is((select alive from expedition_members where player_id = '00000000-0000-0000-0000-000000000001'), true,
  'un joueur nourri, abreuvé et au camp survit');
select is((select action_points from expedition_members where player_id = '00000000-0000-0000-0000-000000000001'), 6,
  'il récupère 6 PA');
select is((select alive from expedition_members where player_id = '00000000-0000-0000-0000-000000000002'), false,
  'un joueur resté dehors meurt');
select is((select details->>'cause' from journal where player_id = '00000000-0000-0000-0000-000000000002' and kind = 'mort'), 'dehors',
  'sa mort est inscrite au journal, cause dehors');
select is((select alive from expedition_members where player_id = '00000000-0000-0000-0000-000000000003'), false,
  'deux jours sans eau tuent');
select is((select details->>'cause' from journal where player_id = '00000000-0000-0000-0000-000000000003' and kind = 'mort'), 'soif',
  'cause soif au journal');
select is((select action_points from expedition_members where player_id = '00000000-0000-0000-0000-000000000004'), 4,
  'assoiffé : 2 PA de moins');
select is((select action_points from expedition_members where player_id = '00000000-0000-0000-0000-000000000005'), 3,
  'affamé et assoiffé : 3 PA de moins');
select is((select bool_or(ate_today or drank_today) from expedition_members
  where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and alive), false,
  'repas et eau remis à zéro pour la nouvelle journée');
select is((select day from expeditions where id = 'aaaaaaaa-0000-0000-0000-000000000000'), 2,
  'l''expédition passe au jour 2');
select is((select count(*)::int from journal where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and kind = 'attaque'), 1,
  'un rapport d''attaque est écrit');

-- Idempotence
select is(resolve_night('aaaaaaaa-0000-0000-0000-000000000000', 1), null, 'rejouer la nuit 1 ne fait rien');
select is((select day from expeditions where id = 'aaaaaaaa-0000-0000-0000-000000000000'), 2,
  'le jour reste 2 après la relance');

-- Expédition B : nuit 5 (attaque 34), défense 40 mais porte ouverte (10 effectifs).
-- Débordement de 24 : ceil(24 / 5) = 5 victimes parmi 8 joueurs.
insert into expeditions (id, zone, status, day, defense, gate_open, started_at)
values ('bbbbbbbb-0000-0000-0000-000000000000', 'mine', 'en_cours', 5, 40, true, now());

insert into expedition_members (expedition_id, player_id, role, ate_today, drank_today, last_action_day)
select 'bbbbbbbb-0000-0000-0000-000000000000', id, 'garde', true, true, 5
from auth.users
where id::text between '00000000-0000-0000-0000-000000000006' and '00000000-0000-0000-0000-000000000013';

select is((resolve_night('bbbbbbbb-0000-0000-0000-000000000000', 5)->>'defense')::int, 10,
  'porte ouverte : seule un quart de la défense compte');
select is((select count(*)::int from expedition_members
  where expedition_id = 'bbbbbbbb-0000-0000-0000-000000000000' and not alive), 5,
  'un débordement de 24 fait 5 victimes');
select is((select count(*)::int from journal
  where expedition_id = 'bbbbbbbb-0000-0000-0000-000000000000' and details->>'cause' = 'attaque'), 5,
  'les 5 morts sont au journal, cause attaque');

-- Expédition C : dernière nuit (max 3 jours) → rapatriement.
insert into expeditions (id, zone, status, day, max_days, defense, gate_open, started_at)
values ('cccccccc-0000-0000-0000-000000000000', 'foret', 'en_cours', 3, 3, 1000, false, now());
insert into expedition_members (expedition_id, player_id, role, ate_today, drank_today, last_action_day)
values ('cccccccc-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000014', 'garde', true, true, 3);

select is(resolve_night('cccccccc-0000-0000-0000-000000000000', 3)->>'statut', 'terminee',
  'après la dernière nuit, l''expédition est terminée');
select is((select details->>'raison' from journal where expedition_id = 'cccccccc-0000-0000-0000-000000000000' and kind = 'fin'),
  'rapatriement', 'les survivants sont rapatriés');

-- Planification : seule l'expédition dont la nuit est passée est résolue.
insert into expeditions (id, zone, status, day, defense, gate_open, started_at)
values
  ('dddddddd-0000-0000-0000-000000000000', 'mine', 'en_cours', 1, 1000, false, now() - interval '25 hours'),
  ('eeeeeeee-0000-0000-0000-000000000000', 'mine', 'en_cours', 1, 1000, false, now() - interval '1 hour');
insert into expedition_members (expedition_id, player_id, role, ate_today, drank_today)
values
  ('dddddddd-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000015', 'garde', true, true),
  ('eeeeeeee-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000016', 'garde', true, true);

select is(resolve_due_nights(), 1, 'une seule nuit était à échéance');
select is((select day from expeditions where id = 'eeeeeeee-0000-0000-0000-000000000000'), 1,
  'l''expédition dont la nuit n''est pas passée reste au jour 1');

-- Sécurité : un joueur ne peut pas déclencher la résolution.
select is(has_function_privilege('authenticated', 'public.resolve_night(uuid, int)', 'execute'), false,
  'un joueur connecté ne peut pas appeler resolve_night');
select is(has_function_privilege('anon', 'public.resolve_due_nights()', 'execute'), false,
  'un visiteur ne peut pas appeler resolve_due_nights');

select * from finish();
rollback;

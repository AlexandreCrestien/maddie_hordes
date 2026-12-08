-- Tests de la fureur des morts. Lancer : cd server && npx supabase test db
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

-- Valeurs d'avant la migration cohésion : ce fichier teste ses règles seules
-- (la cohésion, les provisions par joueur et le reste ont leurs tests dans cohesion.test.sql).
update balance set value = 1 where key in ('cohesion_attack_min', 'cohesion_attack_max');
update balance set value = 0 where key in ('start_water_per_player', 'start_food_per_player', 'launch_requires_builder');
update balance set value = 0.5 where key = 'wave_per_day_squared';
update balance set value = 3 where key = 'tile_searches';

select plan(6);

insert into auth.users (id)
select ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid from generate_series(1, 4) i;
insert into profiles (id, pseudo) select id, 'joueur_' || right(id::text, 2) from auth.users
where id::text like '00000000-0000-0000-0000-0000000000%';

-- Nuit 10 : force de base 87. Porte fermée, défense 200 : personne ne meurt de l'attaque.
insert into expeditions (id, zone, status, day, defense, gate_open, started_at)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'mine', 'en_cours', 10, 200, false, now());
insert into expedition_members (expedition_id, player_id, role, ate_today, drank_today, last_action_day, pos_x)
values
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000001', 'garde', true, true, 10, 0),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000002', 'garde', true, true, 10, 0),
  -- 03 reste dehors cette nuit : il meurt avant l'attaque
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000003', 'garde', true, true, 10, 2),
  -- 04 inactif depuis 2 jours : renvoyé, ne compte pas comme un mort
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000004', 'garde', true, true, 8, 0);

select is(attack_for('aaaaaaaa-0000-0000-0000-000000000000', 10), 87, 'sans mort : force de base');

-- Une mort lors d'une nuit précédente
insert into journal (expedition_id, player_id, day, kind, details)
values ('aaaaaaaa-0000-0000-0000-000000000000', null, 4, 'mort', '{"cause": "attaque"}');
select is(attack_for('aaaaaaaa-0000-0000-0000-000000000000', 10), 109, '1 mort : +25 % (87 × 1,25)');

create temp table nuit as select resolve_night('aaaaaaaa-0000-0000-0000-000000000000', 10) as res;
select is((select (res->>'attaque')::int from nuit), 109,
  'le mort de cette nuit ne compte que pour les nuits suivantes : 87 × 1,25');
select is((select (res->>'morts_cumules')::int from nuit), 2, 'le rapport indique 2 morts cumulés');
select is((select (res->>'renvoyes')::int from nuit), 1, 'le joueur inactif est renvoyé');
select is(attack_for('aaaaaaaa-0000-0000-0000-000000000000', 11), round(attack_strength(11) * 1.5)::int,
  'le renvoi ne renforce pas l''attaque suivante');

select * from finish();
rollback;

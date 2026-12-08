-- Tests de la cohésion du camp et du rééquilibrage. Lancer : cd server && npx supabase test db
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(24);

create function pg_temp.en_tant_que(p_id text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_id)::text, true);
$$;

insert into auth.users (id)
select ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid from generate_series(1, 8) i;
insert into profiles (id, pseudo) select id, 'joueur_' || right(id::text, 2) from auth.users
where id::text like '00000000-0000-0000-0000-0000000000%';

-- Expédition A : jour 1, un joueur par rôle.
insert into expeditions (id, zone, status, day, defense, gate_open, started_at)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'mine', 'en_cours', 1, 100, false, now());
insert into expedition_members (expedition_id, player_id, role, ate_today, drank_today, last_action_day)
values
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000001', 'eclaireur', true, true, 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000002', 'batisseur', true, true, 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000003', 'artisan', true, true, 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000004', 'garde', true, true, 1),
  ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000005', 'intendant', true, true, 1);
insert into camp_stock (expedition_id, resource, quantity)
values ('aaaaaaaa-0000-0000-0000-000000000000', 'bois', 10);
insert into inventory (expedition_id, player_id, resource, quantity)
values ('aaaaaaaa-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000003', 'pierre', 1);

-- Personne n'a rien fait : cohésion nulle, attaque × 1,5.
select is(cohesion('aaaaaaaa-0000-0000-0000-000000000000', 1) ->> 'score', '0.00', 'sans contribution : cohésion 0');
select is(attack_for('aaaaaaaa-0000-0000-0000-000000000000', 1), 15, 'cohésion 0 : attaque 10 × 1,5');

-- Corvées d'eau : 3 pour l'intendant, 2 pour les autres, 1 PA.
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000005');
select is(action_puiser('aaaaaaaa-0000-0000-0000-000000000000'), '{"eau": 3, "pa": 5}'::jsonb, 'l''intendant puise 3 eaux pour 1 PA');
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000001');
select is(action_puiser('aaaaaaaa-0000-0000-0000-000000000000'), '{"eau": 2, "pa": 5}'::jsonb, 'un autre rôle puise 2 eaux');
select is((select quantity from camp_stock where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and resource = 'eau'),
  5, 'l''eau puisée va à la réserve');

-- 2 joueurs sur 5, 2 rôles sur 5 : cohésion 0,4, attaque × 1,18.
select is(cohesion('aaaaaaaa-0000-0000-0000-000000000000', 1) ->> 'score', '0.40', '2 contributeurs de 2 rôles : cohésion 0,4');
select is(attack_for('aaaaaaaa-0000-0000-0000-000000000000', 1), 12, 'cohésion 0,4 : attaque 10 × 1,18');

-- Seul un bâtisseur lance un chantier ; les autres aident ensuite.
select throws_ok($$ select action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'palissade', 1) $$,
  'P0001', 'Seul un bâtisseur peut lancer un chantier', 'un éclaireur ne lance pas de chantier');
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000002');
select is(action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'palissade', 1) ->> 'progression', '2', 'le bâtisseur lance la palissade');
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000001');
select is(action_chantier('aaaaaaaa-0000-0000-0000-000000000000', 'palissade', 1) ->> 'progression', '3', 'l''éclaireur aide le chantier lancé');
select is((select count(*)::int from journal where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and kind = 'chantier'),
  2, 'chaque participation au chantier est au journal');

-- Tout le monde contribue, chaque rôle tenu : cohésion 1, attaque × 0,7.
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000003');
select lives_ok($$ select action_deposer('aaaaaaaa-0000-0000-0000-000000000000', 'pierre', 1) $$, 'l''artisan dépose');
select pg_temp.en_tant_que('00000000-0000-0000-0000-000000000004');
select lives_ok($$ select action_garde('aaaaaaaa-0000-0000-0000-000000000000') $$, 'le garde monte la garde');
select is(cohesion('aaaaaaaa-0000-0000-0000-000000000000', 1) ->> 'score', '1.00', 'tous contribuent : cohésion 1');
select is(attack_for('aaaaaaaa-0000-0000-0000-000000000000', 1), 7, 'cohésion 1 : attaque 10 × 0,7');
select is(cohesion_du_jour('aaaaaaaa-0000-0000-0000-000000000000') ->> 'multiplicateur_attaque', '0.70',
  'le joueur voit le multiplicateur du jour');

-- Limite de corvées par jour, doublée par le puits.
update balance set value = 3 where key = 'well_draw_limit';
select lives_ok($$ select action_puiser('aaaaaaaa-0000-0000-0000-000000000000') $$, 'troisième corvée du jour');
select throws_ok($$ select action_puiser('aaaaaaaa-0000-0000-0000-000000000000') $$,
  'P0001', 'La source est à sec pour aujourd''hui', 'la source a une limite par jour');
insert into buildings (expedition_id, code, progress, built) values ('aaaaaaaa-0000-0000-0000-000000000000', 'puits', 4, true);
select lives_ok($$ select action_puiser('aaaaaaaa-0000-0000-0000-000000000000') $$, 'le puits permet plus de corvées');

-- Nuit : la cohésion est au rapport, et les cases regagnent une fouille.
insert into tiles (expedition_id, x, y, searches_left) values ('aaaaaaaa-0000-0000-0000-000000000000', 1, 0, 0);
create temp table nuit as select resolve_night('aaaaaaaa-0000-0000-0000-000000000000', 1) as res;
select is((select details -> 'cohesion' ->> 'score' from journal
           where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000' and kind = 'attaque'),
  '1.00', 'le rapport de la nuit donne la cohésion');
select is((select searches_left from tiles where expedition_id = 'aaaaaaaa-0000-0000-0000-000000000000'),
  1, 'une case épuisée regagne une fouille chaque nuit');

-- Fureur : seuls les morts des nuits précédentes comptent, et elle est plafonnée (expédition sans joueur : × 1,5).
insert into expeditions (id, zone, status, day, started_at)
values ('cccccccc-0000-0000-0000-000000000000', 'mine', 'en_cours', 2, now());
insert into journal (expedition_id, day, kind, details)
values ('cccccccc-0000-0000-0000-000000000000', 2, 'mort', '{"cause": "soif"}');
select is(attack_for('cccccccc-0000-0000-0000-000000000000', 2), round(attack_strength(2) * 1.5)::int,
  'un mort de la nuit même ne compte pas encore');
insert into journal (expedition_id, day, kind, details)
select 'cccccccc-0000-0000-0000-000000000000', 1, 'mort', '{"cause": "attaque"}' from generate_series(1, 10);
select is(attack_for('cccccccc-0000-0000-0000-000000000000', 2), round(attack_strength(2) * 2 * 1.5)::int,
  '10 morts : la fureur est plafonnée à × 2');

-- Provisions de départ : 2 eaux et 2 vivres par joueur.
insert into expeditions (id, zone, status, day_length) values ('bbbbbbbb-0000-0000-0000-000000000000', 'foret', 'inscription', interval '1 hour');
insert into expedition_members (expedition_id, player_id, role)
select 'bbbbbbbb-0000-0000-0000-000000000000', ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid, 'garde'
from generate_series(6, 8) i;
select start_expedition('bbbbbbbb-0000-0000-0000-000000000000');
select is((select jsonb_object_agg(resource, quantity) from camp_stock where expedition_id = 'bbbbbbbb-0000-0000-0000-000000000000'),
  '{"eau": 6, "vivres": 6}'::jsonb, '3 joueurs : 6 eaux et 6 vivres au départ');

select * from finish();
rollback;

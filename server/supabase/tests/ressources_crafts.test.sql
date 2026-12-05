-- Tests des nouvelles ressources et recettes. Lancer : cd server && npx supabase test db
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select * from no_plan();

create function pg_temp.en_tant_que(p_id text) returns void language sql as $$
  select set_config('request.jwt.claims', case when p_id is null then '' else json_build_object('sub', p_id)::text end, true);
$$;
create function pg_temp.e() returns uuid language sql as $$ select 'b4e00000-0000-0000-0000-000000000000'::uuid $$;
create function pg_temp.j() returns uuid language sql as $$ select 'b4000000-0000-0000-0000-000000000001'::uuid $$;

insert into auth.users (id) values (pg_temp.j());
insert into profiles (id, pseudo) values (pg_temp.j(), 'rc_1');
insert into expeditions (id, zone, status, day, started_at) values (pg_temp.e(), 'foret', 'en_cours', 1, now());
insert into expedition_members (expedition_id, player_id, role, action_points) values (pg_temp.e(), pg_temp.j(), 'garde', 10);
insert into camp_stock (expedition_id, resource, quantity) values
  (pg_temp.e(), 'fer', 6), (pg_temp.e(), 'charbon', 4), (pg_temp.e(), 'argile', 4), (pg_temp.e(), 'pierre', 6),
  (pg_temp.e(), 'herbes', 6), (pg_temp.e(), 'resine', 4), (pg_temp.e(), 'eau', 4), (pg_temp.e(), 'bois', 4),
  (pg_temp.e(), 'planche', 4), (pg_temp.e(), 'champignons', 2);
insert into buildings (expedition_id, code, progress, built) values
  (pg_temp.e(), 'forge', 4, true), (pg_temp.e(), 'four', 3, true), (pg_temp.e(), 'cuisine', 2, true),
  (pg_temp.e(), 'etabli', 3, true);

select ok((select count(*) from zone_loot where zone = 'foret' and resource in ('herbes', 'champignons', 'resine')) = 3,
  'la forêt donne herbes, champignons et résine');
select ok((select count(*) from zone_loot where zone = 'mine' and resource in ('charbon', 'argile')) = 2,
  'la mine donne charbon et argile');

select pg_temp.en_tant_que(pg_temp.j()::text);
select is((action_fabriquer(pg_temp.e(), 'lingot')->>'quantite')::int, 1, 'forge : un lingot');
select is((select quantity from camp_stock where expedition_id = pg_temp.e() and resource = 'lingot'), 1, 'dans la réserve');
select is((action_fabriquer(pg_temp.e(), 'brique')->>'quantite')::int, 2, 'four : deux briques');
select lives_ok($$ select action_fabriquer(pg_temp.e(), 'chausse_trapes') $$, 'chausse-trapes');
select is((select defense from expeditions where id = pg_temp.e()), 5, 'les chausse-trapes ajoutent 5 de défense');
select throws_ok($$ select action_fabriquer(pg_temp.e(), 'remede') $$, 'P0001',
  'Il faut d''abord construire : apothicairerie', 'le remède demande l''apothicairerie');

-- Tisane : compte comme boire, +1 PA
select action_fabriquer(pg_temp.e(), 'tisane');
select action_prendre(pg_temp.e(), 'tisane', 1);
select is((action_utiliser(pg_temp.e(), 'tisane')->>'pa')::int, 7, 'tisane : +1 PA');
select ok((select drank_today from expedition_members where player_id = pg_temp.j()), 'et compte comme boire');
select throws_ok($$ select action_utiliser(pg_temp.e(), 'eau') $$, 'P0001', 'Vous avez déjà bu aujourd''hui',
  'on ne boit qu''une fois');

-- Remède : +3 PA une fois par jour
insert into buildings (expedition_id, code, progress, built) values (pg_temp.e(), 'apothicairerie', 3, true);
select action_fabriquer(pg_temp.e(), 'remede'), action_fabriquer(pg_temp.e(), 'remede');
update expedition_members set pos_x = 0 where player_id = pg_temp.j();
insert into inventory (expedition_id, player_id, resource, quantity) values (pg_temp.e(), pg_temp.j(), 'remede', 2);
select is((action_utiliser(pg_temp.e(), 'remede')->>'pa')::int, 8, 'remède : +3 PA (5 après deux fabrications)');
select throws_ok($$ select action_utiliser(pg_temp.e(), 'remede') $$, 'P0001', 'Déjà utilisé aujourd''hui',
  'un remède par jour');

-- Torche : la prochaine fouille trouve à coup sûr
update balance set value = 0 where key = 'search_find_chance';
insert into inventory (expedition_id, player_id, resource, quantity) values (pg_temp.e(), pg_temp.j(), 'torche', 1);
update expedition_members set pos_x = 2 where player_id = pg_temp.j();
select action_utiliser(pg_temp.e(), 'torche');
select isnt((action_fouiller(pg_temp.e())->>'trouve'), null, 'avec la torche, la fouille trouve');
select is((action_fouiller(pg_temp.e())->>'trouve'), null, 'la torche est consumée : chance normale (0 ici)');

select throws_ok($$ select action_utiliser(pg_temp.e(), 'fer') $$, 'P0001', 'Cet objet ne s''utilise pas',
  'tout ne s''utilise pas');

-- Mur de briques
select is((select requires from building_types where code = 'mur_de_briques'), 'palissade', 'le mur de briques suit la palissade');

select * from finish();
rollback;

-- Tests des crafts du camp, repas, équipement et ateliers hors expédition.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select * from no_plan();

create function pg_temp.en_tant_que(p_id text) returns void language sql as $$
  select set_config('request.jwt.claims', case when p_id is null then '' else json_build_object('sub', p_id)::text end, true);
$$;
create function pg_temp.j(n int) returns uuid language sql as $$
  select ('b5000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid;
$$;
create function pg_temp.e() returns uuid language sql as $$ select 'b5e00000-0000-0000-0000-000000000000'::uuid $$;

insert into auth.users (id) select pg_temp.j(i) from generate_series(1, 3) i;
insert into profiles (id, pseudo) select pg_temp.j(i), 'cb_' || i from generate_series(1, 3) i;

-- ---------------------------------------------------------------------------
-- Équipement et atelier personnel
select pg_temp.en_tant_que(pg_temp.j(1)::text);
insert into player_items (player_id, item, quantity) values (pg_temp.j(1), 'croc_de_loup', 2), (pg_temp.j(1), 'soie_d_araignee', 1);
select throws_ok($$ select objet_fabriquer('sac_de_cuir') $$, 'P0001', 'Il faut 20 écus', 'il faut les écus');
update profiles set ecus = 25 where id = pg_temp.j(1);
select lives_ok($$ select objet_fabriquer('sac_de_cuir') $$, 'atelier personnel : sac de cuir');
select is((select quantity from player_items where player_id = pg_temp.j(1) and item = 'sac_de_cuir'), 1, 'le sac est au coffre');
select is((select quantity from player_items where player_id = pg_temp.j(1) and item = 'croc_de_loup'), 0, 'les trophées sont utilisés');
select is((select ecus from profiles where id = pg_temp.j(1)), 5, 'et les écus');
select throws_ok($$ select profil_equiper('bottes_de_marche') $$, 'P0001', 'Vous n''avez pas cet objet', 'équiper ce qu''on a');
select lives_ok($$ select profil_equiper('sac_de_cuir') $$, 'équiper le sac');

-- Joueur 2 : bottes, joueur 3 : lame
insert into player_items (player_id, item, quantity) values (pg_temp.j(2), 'bottes_de_marche', 1), (pg_temp.j(3), 'lame_ouvragee', 1);
update profiles set equipment = 'bottes_de_marche' where id = pg_temp.j(2);
update profiles set equipment = 'lame_ouvragee' where id = pg_temp.j(3);

insert into expeditions (id, zone, status, day) values (pg_temp.e(), 'foret', 'inscription', 0);
insert into expedition_members (expedition_id, player_id, role)
select pg_temp.e(), pg_temp.j(i), 'garde' from generate_series(1, 3) i;
select start_expedition(pg_temp.e());
select is((select equipment from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(1)),
  'sac_de_cuir', 'l''équipement part en expédition');
select is((select quantity from player_items where player_id = pg_temp.j(1) and item = 'sac_de_cuir'), 0, 'il quitte le coffre');
select is(_bag_capacity((select m from expedition_members m where expedition_id = pg_temp.e() and player_id = pg_temp.j(1))), 6,
  'sac de cuir : 6 places');
select is((select defense from expeditions where id = pg_temp.e()), 3, 'lame ouvragée : +3 de défense');

select pg_temp.en_tant_que(pg_temp.j(2)::text);
select is((action_deplacer(pg_temp.e(), 1, 0)->>'pa')::int, 6, 'bottes : un déplacement gratuit');
select is((action_deplacer(pg_temp.e(), -1, 0)->>'pa')::int, 5, 'le suivant coûte');

-- Fin : les survivants récupèrent leur équipement, les morts le perdent
update expedition_members set alive = false, died_on_day = 1 where expedition_id = pg_temp.e() and player_id = pg_temp.j(3);
insert into journal (expedition_id, day, kind, details) values (pg_temp.e(), 1, 'fin', '{"raison": "retraite"}');
update expeditions set status = 'terminee' where id = pg_temp.e();
select is((select quantity from player_items where player_id = pg_temp.j(1) and item = 'sac_de_cuir'), 1, 'le survivant récupère son sac');
select is((select quantity from player_items where player_id = pg_temp.j(3) and item = 'lame_ouvragee'), 0, 'le mort perd sa lame');

-- ---------------------------------------------------------------------------
-- Camp : repas et améliorations du matin
insert into expeditions (id, zone, status, day, started_at) values
  ('b5e00000-0000-0000-0000-000000000001', 'foret', 'en_cours', 1, now());
insert into expedition_members (expedition_id, player_id, role, action_points) values
  ('b5e00000-0000-0000-0000-000000000001', pg_temp.j(1), 'garde', 2);
insert into buildings (expedition_id, code, progress, built) values
  ('b5e00000-0000-0000-0000-000000000001', 'tonneau_de_pluie', 3, true),
  ('b5e00000-0000-0000-0000-000000000001', 'dortoir', 10, true),
  ('b5e00000-0000-0000-0000-000000000001', 'fumoir', 4, true),
  ('b5e00000-0000-0000-0000-000000000001', 'four', 3, true);
insert into camp_stock (expedition_id, resource, quantity) values
  ('b5e00000-0000-0000-0000-000000000001', 'vivres', 4), ('b5e00000-0000-0000-0000-000000000001', 'eau', 2),
  ('b5e00000-0000-0000-0000-000000000001', 'champignons', 1), ('b5e00000-0000-0000-0000-000000000001', 'herbes', 1);

select pg_temp.en_tant_que(pg_temp.j(1)::text);
select is((action_fabriquer('b5e00000-0000-0000-0000-000000000001', 'tourte')->>'quantite')::int, 2, 'four : deux tourtes');
insert into inventory (expedition_id, player_id, resource, quantity) values ('b5e00000-0000-0000-0000-000000000001', pg_temp.j(1), 'tourte', 1);
select is((action_utiliser('b5e00000-0000-0000-0000-000000000001', 'tourte')->>'pa')::int, 3, 'tourte : manger et +2 PA');
select throws_ok($$ select action_utiliser('b5e00000-0000-0000-0000-000000000001', 'bouillon') $$, 'P0001',
  'Vous avez déjà mangé aujourd''hui', 'un repas par jour');

update expeditions set day = 2 where id = 'b5e00000-0000-0000-0000-000000000001';
select is((select quantity from camp_stock where expedition_id = 'b5e00000-0000-0000-0000-000000000001' and resource = 'eau'), 4,
  'tonneau de pluie : +2 eau le matin');
select is((select action_points from expedition_members where expedition_id = 'b5e00000-0000-0000-0000-000000000001'), 4,
  'dortoir : +1 PA le matin');
select is((select quantity from camp_stock where expedition_id = 'b5e00000-0000-0000-0000-000000000001' and resource = 'ration'), 2,
  'fumoir : 1 vivres devient 2 rations');

-- ---------------------------------------------------------------------------
-- Atelier de guilde
select pg_temp.en_tant_que(pg_temp.j(1)::text);
create temp table g as select guilde_creer('Forge Noire', 'FNO') as id;
grant select on g to public;
insert into guild_members (guild_id, player_id, rank) values ((select id from g), pg_temp.j(2), 'membre');
insert into guild_bank (guild_id, resource, quantity) values
  ((select id from g), 'tissu', 5), ((select id from g), 'corde', 1), ((select id from g), 'bois', 10), ((select id from g), 'vivres', 20);
select throws_ok($$ select guilde_fabriquer('g_sac_de_cuir', 'inconnu') $$, 'P0001', 'Choisissez un membre de la guilde',
  'un objet va à un membre');
select lives_ok($$ select guilde_fabriquer('g_sac_de_cuir', 'cb_2') $$, 'atelier de guilde : sac pour un membre');
select is((select quantity from player_items where player_id = pg_temp.j(2) and item = 'sac_de_cuir'), 1, 'le membre le reçoit');
select is((select quantity from guild_bank where guild_id = (select id from g) and resource = 'tissu'), 2, 'la banque paie');
select throws_ok($$ select guilde_fabriquer('g_lame_ouvragee', 'cb_2') $$, 'P0001', 'Il faut le quartier général niveau 2',
  'certaines recettes demandent le quartier général');
select lives_ok($$ select guilde_fabriquer('caisse_de_vivres') $$, 'amélioration : caisse de vivres');
select throws_ok($$ select guilde_fabriquer('caisse_de_vivres') $$, 'P0001', 'Amélioration déjà construite', 'une seule fois');
select ok((guilde_atelier()->0) ? 'possible', 'la liste de l''atelier pour le client');

insert into expeditions (id, zone, status, day, guild_id) values ('b5e00000-0000-0000-0000-000000000002', 'mine', 'en_cours', 1, (select id from g));
select ok(_guild_start_bonus('b5e00000-0000-0000-0000-000000000002', (select id from g)) ? 'caisse_de_vivres', 'bonus de départ');
select is((select quantity from camp_stock where expedition_id = 'b5e00000-0000-0000-0000-000000000002' and resource = 'vivres'), 5,
  '+5 vivres au départ');

select pg_temp.en_tant_que(pg_temp.j(2)::text);
select throws_ok($$ select guilde_fabriquer('tonneaux_de_guilde') $$, 'P0001', 'Réservé aux officiers', 'réservé aux officiers');

select * from finish();
rollback;

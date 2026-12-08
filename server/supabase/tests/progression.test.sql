-- Tests de la progression entre parties. Lancer : cd server && npx supabase test db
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
  select set_config('request.jwt.claims', case when p_id is null then '' else json_build_object('sub', p_id)::text end, true);
$$;
create function pg_temp.j(n int) returns uuid language sql as $$
  select ('b3000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid;
$$;
create function pg_temp.e() returns uuid language sql as $$ select 'b3e00000-0000-0000-0000-000000000000'::uuid $$;

insert into auth.users (id) select pg_temp.j(i) from generate_series(1, 6) i;
insert into profiles (id, pseudo) select pg_temp.j(i), 'pr_' || i from generate_series(1, 6) i;

-- ---------------------------------------------------------------------------
-- Courbes
select is(role_xp_for(10), 450, 'métier niveau 10 : 450 XP, une expédition de 30 jours tenue');
select is(role_xp_for(30), 2030, 'métier niveau 30 : environ 4 à 5 expéditions');
select is(role_level_of(0), 1, 'on commence niveau 1');
select is(role_level_of(449), 9, 'juste avant 10');
select is(role_level_of(999999), 50, 'plafond 50');
select is(account_level_of(999999), 100, 'compte : plafond 100');

-- ---------------------------------------------------------------------------
-- Départ : objets de départ et actions d'éclat
update profiles set renom = account_xp_for(30), depart = '{eau,planche}', bonus_eclat = 1 where id = pg_temp.j(1);
insert into expeditions (id, zone, status, day) values (pg_temp.e(), 'mine', 'inscription', 0);
insert into expedition_members (expedition_id, player_id, role)
select pg_temp.e(), pg_temp.j(i), (array['eclaireur','batisseur','artisan','garde','intendant'])[i] from generate_series(1, 5) i;
select start_expedition(pg_temp.e());
select is((select array_agg(resource order by resource) from inventory where expedition_id = pg_temp.e() and player_id = pg_temp.j(1)),
  array['eau','planche'], 'niveau 30 : deux objets de départ dans le sac');
select is((select eclats_left from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(1)), 2,
  'niveau 30 : 1 action d''éclat + 1 de bonus (dernier debout)');
select is((select bonus_eclat from profiles where id = pg_temp.j(1)), 0, 'le bonus est consommé');
select is((select count(*)::int from inventory where expedition_id = pg_temp.e() and player_id = pg_temp.j(2)), 0,
  'niveau 1 : pas d''objet de départ');

-- ---------------------------------------------------------------------------
-- Actions d'éclat
select pg_temp.en_tant_que(pg_temp.j(1)::text);
select is((action_eclat(pg_temp.e(), 'second_souffle')->>'restantes')::int, 1, 'second souffle');
select is((select action_points from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(1)), 9,
  '+3 PA');
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select throws_ok($$ select action_eclat(pg_temp.e(), 'second_souffle') $$, 'P0001',
  'Plus d''action d''éclat pour cette expédition', 'il faut en avoir');

-- Sac : niveau 10 du compte = +1 place
select is(_bag_capacity((select m from expedition_members m where expedition_id = pg_temp.e() and player_id = pg_temp.j(1))), 6,
  'compte niveau 10 et plus : 6 places');
select is(_bag_capacity((select m from expedition_members m where expedition_id = pg_temp.e() and player_id = pg_temp.j(2))), 5,
  'niveau 1 : 5 places');

-- ---------------------------------------------------------------------------
-- Bonus de métier
insert into player_roles (player_id, role, xp) values
  (pg_temp.j(1), 'eclaireur', role_xp_for(50)),
  (pg_temp.j(2), 'batisseur', role_xp_for(50)),
  (pg_temp.j(3), 'artisan', role_xp_for(50)),
  (pg_temp.j(4), 'garde', role_xp_for(50)),
  (pg_temp.j(5), 'intendant', role_xp_for(20));
update expedition_members set action_points = 20 where expedition_id = pg_temp.e();
insert into camp_stock (expedition_id, resource, quantity) values
  (pg_temp.e(), 'bois', 20), (pg_temp.e(), 'fer', 5), (pg_temp.e(), 'planche', 5), (pg_temp.e(), 'tissu', 4),
  (pg_temp.e(), 'corde', 2), (pg_temp.e(), 'vivres', 10), (pg_temp.e(), 'eau', 10);

-- Éclaireur : 3 déplacements gratuits
select pg_temp.en_tant_que(pg_temp.j(1)::text);
select action_deplacer(pg_temp.e(), 1, 0), action_deplacer(pg_temp.e(), 1, 0), action_deplacer(pg_temp.e(), 1, 0);
select is((select action_points from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(1)), 20,
  'éclaireur 10 : 3 déplacements gratuits');
select is((action_deplacer(pg_temp.e(), 0, 1)->>'pa')::int, 19, 'le 4e coûte 1 PA');
select lives_ok($$ select action_competence(pg_temp.e(), 'retour_camp') $$, 'éclaireur 50 : retour au camp');
select is((select (pos_x, pos_y) = (0, 0) from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(1)),
  true, 'il est au camp');
select throws_ok($$ select action_competence(pg_temp.e(), 'retour_camp') $$, 'P0001', 'Déjà utilisé aujourd''hui',
  'une fois par jour');

-- Bâtisseur : lancement moins cher, 1 PA offert, 3 points par PA, +10 % de défense
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select is((action_chantier(pg_temp.e(), 'palissade', 2)->>'termine')::boolean, true,
  'bâtisseur 40 : palissade (4) en 2 PA à 3 points');
select is((select action_points from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(2)), 19,
  'bâtisseur 10 : 1 PA offert');
select is((select quantity from camp_stock where expedition_id = pg_temp.e() and resource = 'bois'), 18,
  'bâtisseur 30 : le lancement coûte un bois de moins (2 au lieu de 3)');
select is((select defense from expeditions where id = pg_temp.e()), 11, 'bâtisseur 20 : palissade 10 → 11');
select lives_ok($$ select action_competence(pg_temp.e(), 'fortifier') $$, 'bâtisseur 50 : fortifier');
select is((select night_defense from expeditions where id = pg_temp.e()), 5, '+5 pour la nuit');

-- Artisan : sans atelier, matériau en moins, objet en plus, équipement
select pg_temp.en_tant_que(pg_temp.j(3)::text);
select is((action_fabriquer(pg_temp.e(), 'planche')->>'quantite')::int, 2,
  'artisan 20 sans établi, artisan 10 : un objet en plus');
select is((select quantity from camp_stock where expedition_id = pg_temp.e() and resource = 'bois'), 17,
  'artisan 30 : la planche coûte 1 bois au lieu de 2');
select lives_ok($$ select action_fabriquer(pg_temp.e(), 'lame_ouvragee') $$, 'artisan 50 : équipement');
select is((select quantity from player_items where player_id = pg_temp.j(3) and item = 'lame_ouvragee'), 1,
  'l''équipement va au coffre du joueur');
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select throws_ok($$ select action_fabriquer(pg_temp.e(), 'barricade') $$, 'P0001',
  'Recette réservée aux artisans de niveau 40', 'recettes avancées réservées');

-- Garde : garde sans PA
select pg_temp.en_tant_que(pg_temp.j(4)::text);
select action_garde(pg_temp.e());
select is((select action_points from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(4)), 20,
  'garde 20 : la garde ne coûte pas de PA');
select lives_ok($$ select action_competence(pg_temp.e(), 'dernier_rempart') $$, 'garde 50 : dernier rempart');
select throws_ok($$ select action_competence(pg_temp.e(), 'dernier_rempart') $$, 'P0001',
  'Déjà utilisé dans cette expédition', 'une fois par expédition');

-- Intendant : prises libres de nourriture
select pg_temp.en_tant_que(pg_temp.j(5)::text);
select lives_ok($$ select action_prendre(pg_temp.e(), 'eau', 2), action_prendre(pg_temp.e(), 'vivres', 2) $$,
  'intendant 20 : 4 prises de nourriture');
select lives_ok($$ select action_prendre(pg_temp.e(), 'fer', 1) $$, 'et la limite reste entière pour le reste');
select throws_ok($$ select action_competence(pg_temp.e(), 'festin') $$, 'P0001',
  'Réservé aux intendants de niveau 50', 'le festin demande le niveau 50');

-- ---------------------------------------------------------------------------
-- Nuit : défense en plus, XP, succès
update expedition_members set ate_today = true, drank_today = true, last_action_day = 1, pos_x = 0, pos_y = 0
where expedition_id = pg_temp.e();
update expeditions set gate_open = false where id = pg_temp.e();
-- défense 11 + fortifier 5 + rempart 30 + garde 30/40 (5 + 5) + garde de garde 10 = 66
create temp table nuit as select resolve_night(pg_temp.e(), 1) as res;
select is((select (res->>'defense')::int from nuit), 66, 'défense de la nuit avec tous les bonus');
select is((select defense from expeditions where id = pg_temp.e()), 11, 'la défense revient à celle des chantiers');
select is((select night_defense from expeditions where id = pg_temp.e()), 0, 'les bonus de la nuit sont remis à zéro');
select is((select xp_earned from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(2)), 10,
  '10 XP par nuit survécue');
select is((select renom from profiles where id = pg_temp.j(5)), 10 + 20, 'renom : la nuit + le succès « Rescapé »');
select ok(exists (select 1 from player_achievements where player_id = pg_temp.j(4) and code = 'gardes' and tier = 1),
  'succès de garde');
select is((select perks_day from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(1)), '{}'::text[],
  'les compétences du jour sont remises à zéro');
select is((select perks_exp from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(4)),
  '{dernier_rempart}'::text[], 'pas celles de l''expédition');

-- Fouilles : compteur et case épuisée (éclaireur 30)
select pg_temp.en_tant_que(pg_temp.j(1)::text);
update expedition_members set pos_x = 1, pos_y = 1, action_points = 10 where expedition_id = pg_temp.e() and player_id = pg_temp.j(1);
delete from inventory where expedition_id = pg_temp.e() and player_id = pg_temp.j(1);
insert into tiles (expedition_id, x, y, searches_left) values (pg_temp.e(), 1, 1, 0);
select lives_ok($$ select action_fouiller(pg_temp.e()) $$, 'éclaireur 30 : une fouille sur une case épuisée');
select throws_ok($$ select action_fouiller(pg_temp.e()) $$, 'P0001', 'Cette case est épuisée', 'une seule par jour');
select is((select value from player_counters where player_id = pg_temp.j(1) and counter = 'fouilles'), 1, 'fouille comptée');

-- Renvoi pour inactivité : l'XP de l'expédition est perdue
update expedition_members set ate_today = true, drank_today = true, last_action_day = 2, pos_x = 0, pos_y = 0
where expedition_id = pg_temp.e();
update expedition_members set last_action_day = 0 where expedition_id = pg_temp.e() and player_id = pg_temp.j(3);
update expeditions set defense = 500 where id = pg_temp.e();
select resolve_night(pg_temp.e(), 2);
select is((select xp from player_roles where player_id = pg_temp.j(3) and role = 'artisan'), role_xp_for(50),
  'le renvoyé perd l''XP gagnée dans l''expédition');
select is((select xp_earned from expedition_members where expedition_id = pg_temp.e() and player_id = pg_temp.j(2)), 20,
  'les autres en sont à 20');

-- Retraite : bonus de 50 % et succès
update expedition_members set retreat_vote = true where expedition_id = pg_temp.e() and alive;
select resolve_night(pg_temp.e(), 3);
select is((select xp from player_roles where player_id = pg_temp.j(2) and role = 'batisseur'), role_xp_for(50) + 30,
  'retraite : 20 XP + 50 %');
select ok(exists (select 1 from player_achievements where player_id = pg_temp.j(2) and code = 'retraites'),
  'succès de retraite');
select ok(exists (select 1 from player_achievements where player_id = pg_temp.j(2) and code = 'sans_perte'),
  'aucun mort (le renvoi n''en est pas un) : succès sans perte');

-- Dernier debout
insert into expeditions (id, zone, status, day, gate_open, defense) values
  ('b3e00000-0000-0000-0000-000000000001', 'foret', 'en_cours', 1, false, 500);
insert into expedition_members (expedition_id, player_id, role, ate_today, drank_today, last_action_day, pos_x)
values ('b3e00000-0000-0000-0000-000000000001', pg_temp.j(5), 'intendant', true, true, 1, 0),
       ('b3e00000-0000-0000-0000-000000000001', pg_temp.j(6), 'garde', true, true, 1, 3);
select resolve_night('b3e00000-0000-0000-0000-000000000001', 1);
select ok(exists (select 1 from player_achievements where player_id = pg_temp.j(5) and code = 'dernier_debout'),
  'seul survivant de la nuit : dernier debout');
select is((select bonus_eclat from profiles where id = pg_temp.j(5)), 1, 'et une action d''éclat pour la prochaine fois');

-- Métier niveau 10 : succès
select _add_xp(pg_temp.j(6), 'eclaireur', 450);
select ok(exists (select 1 from player_achievements where player_id = pg_temp.j(6) and code = 'metiers'),
  'un métier au niveau 10 : succès');

-- Collection
select _item_add(pg_temp.j(6), code, 1) from item_types where kind = 'trophee' and zone = 'foret';
select is((select value from player_counters where player_id = pg_temp.j(6) and counter = 'collection'), 1,
  'tous les trophées de la forêt : collectionneur');

-- Titres et objets de départ
select pg_temp.en_tant_que(pg_temp.j(6)::text);
update profiles set renom = 100 where id = pg_temp.j(6);
select throws_ok($$ select profil_choisir_titre('Spécialiste') $$, 'P0001',
  'Les titres se débloquent au niveau 5 du compte', 'titre au niveau 5');
update profiles set renom = account_xp_for(15) where id = pg_temp.j(6);
select lives_ok($$ select profil_choisir_titre('Spécialiste') $$, 'titre obtenu');
select throws_ok($$ select profil_choisir_titre('Les cinq voies') $$, 'P0001', 'Titre non obtenu', 'pas un titre non obtenu');
select throws_ok($$ select profil_choisir_depart('{eau,ration}') $$, 'P0001', 'Vous avez droit à 1 objet(s) de départ',
  'niveau 15 : un objet');
select lives_ok($$ select profil_choisir_depart('{ration}') $$, 'choix de la ration');
select is((mon_profil()->>'niveau')::int, 15, 'le profil donne le niveau');
select is((mon_profil()->'metiers'->0->>'niveau')::int, 10, 'et les niveaux de métier');
select is(jsonb_array_length(mon_profil()->'succes'), 13, 'et les 13 succès');

select * from finish();
rollback;

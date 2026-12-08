-- Tests des guildes, phase 2. Lancer : cd server && npx supabase test db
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
  select ('b2000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid;
$$;

insert into auth.users (id) select pg_temp.j(i) from generate_series(1, 8) i;
insert into profiles (id, pseudo) select pg_temp.j(i), 'p2_' || i from generate_series(1, 8) i;

-- Guilde de 1 (chef), 2 (officier), 3 et 4 (membres)
select pg_temp.en_tant_que(pg_temp.j(1)::text);
create temp table g as select guilde_creer('Ordre du Givre', 'GIV') as id;
grant select on g to public;
insert into guild_members (guild_id, player_id, rank, joined_at) values
  ((select id from g), pg_temp.j(2), 'officier', now() - interval '3 days'),
  ((select id from g), pg_temp.j(3), 'membre', now() - interval '5 days'),
  ((select id from g), pg_temp.j(4), 'membre', now() - interval '1 day');

-- ---------------------------------------------------------------------------
-- Quartier général
select is(_guild_max_size((select id from g)), 30, 'niveau 1 : 30 membres');
select throws_ok($$ select guilde_ameliorer_qg() $$, 'P0001', 'Il faut 50 ressources rares dans la banque',
  'le niveau 2 coûte 50 ressources rares');
insert into guild_bank (guild_id, resource, quantity) values
  ((select id from g), 'minerai_rare', 40), ((select id from g), 'bois_de_coeur', 30),
  ((select id from g), 'vivres', 25), ((select id from g), 'eau', 4);
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select throws_ok($$ select guilde_ameliorer_qg() $$, 'P0001', 'Réservé au chef de guilde', 'réservé au chef');
select pg_temp.en_tant_que(pg_temp.j(1)::text);
select is(guilde_ameliorer_qg(), 2, 'passage au niveau 2');
select is((select quantity from guild_bank where guild_id = (select id from g) and resource = 'minerai_rare'), 0,
  'on puise d''abord dans la ressource la plus abondante');
select is((select quantity from guild_bank where guild_id = (select id from g) and resource = 'bois_de_coeur'), 20,
  'puis dans l''autre');
select is(_guild_max_size((select id from g)), 40, 'niveau 2 : 40 membres');
select is((guilde_infos()->'qg'->'suivant'->>'cout')::int, 150, 'les infos donnent le coût du niveau suivant');

select throws_ok($$ select guilde_lancer_expedition('mine', 7, 18) $$, 'P0001', 'Taille possible : de 10 à 15 joueurs',
  'avant le niveau 3, 15 joueurs au plus');

-- Bonus de départ au niveau 2 : provisions prises dans la banque
create temp table e as select guilde_lancer_expedition('mine', 7, 12) as id;
grant select on e to public;
insert into expedition_members (expedition_id, player_id, role)
select (select id from e), pg_temp.j(i), 'garde' from generate_series(1, 5) i;
update expeditions set signup_ends_at = now() - interval '1 minute' where id = (select id from e);
select start_due_guild_expeditions();
select is((select quantity from camp_stock where expedition_id = (select id from e) and resource = 'vivres'), 10,
  'niveau 2 : 10 vivres pris dans la banque');
select is((select quantity from camp_stock where expedition_id = (select id from e) and resource = 'eau'), 4,
  'l''eau est limitée à ce que la banque contient');
select is((select quantity from guild_bank where guild_id = (select id from g) and resource = 'vivres'), 15,
  'la banque perd ce qu''elle donne');
select is((select defense from expeditions where id = (select id from e)), 0, 'pas de palissade avant le niveau 4');

-- Niveaux 4 et 5 : palissade montée et bannière
update guilds set hq_level = 5 where id = (select id from g);
insert into expeditions (id, zone, status, day, guild_id, started_at)
values ('b2e00000-0000-0000-0000-000000000000', 'foret', 'en_cours', 1, (select id from g), now());
select ok(_guild_start_bonus('b2e00000-0000-0000-0000-000000000000', (select id from g)) ? 'banniere', 'bonus du niveau 5');
select ok(_is_built('b2e00000-0000-0000-0000-000000000000', 'palissade'), 'niveau 4 : palissade déjà montée');
select is((select defense from expeditions where id = 'b2e00000-0000-0000-0000-000000000000'), 15,
  'palissade (10) + bannière (5)');
delete from expeditions where id = 'b2e00000-0000-0000-0000-000000000000';
select is(_guild_max_size((select id from g)), 70, 'niveau 5 : 70 membres');
select throws_ok($$ select guilde_ameliorer_qg() $$, 'P0001', 'Le quartier général est déjà au niveau maximum',
  'pas de niveau 6');

-- ---------------------------------------------------------------------------
-- Succession
update profiles set last_seen_at = now() - interval '8 days' where id = pg_temp.j(1);
select is(_guild_successions(), 1, 'un chef absent depuis 8 jours est remplacé');
select is((select rank from guild_members where player_id = pg_temp.j(2)), 'chef', 'par l''officier le plus ancien');
select is((select rank from guild_members where player_id = pg_temp.j(1)), 'officier', 'l''ancien chef devient officier');
select is(_guild_successions(), 0, 'le nouveau chef est présent : rien de plus');
select pg_temp.en_tant_que(pg_temp.j(1)::text);
select je_suis_la();
select ok((select last_seen_at > now() - interval '1 minute' from profiles where id = pg_temp.j(1)), 'je_suis_la met à jour la présence');

-- ---------------------------------------------------------------------------
-- Chat
select pg_temp.en_tant_que(pg_temp.j(3)::text);
select lives_ok($$ select guilde_ecrire('Qui prend la garde ce soir ?') $$, 'un membre écrit');
select throws_ok($$ select guilde_ecrire('   ') $$, 'P0001', 'Message vide', 'pas de message vide');
select pg_temp.en_tant_que(pg_temp.j(4)::text);
select is((guilde_chat()->0->>'texte'), 'Qui prend la garde ce soir ?', 'les autres membres lisent le chat');
select is((guilde_chat()->0->>'joueur'), 'p2_3', 'avec le pseudo');
select pg_temp.en_tant_que(pg_temp.j(8)::text);
select throws_ok($$ select guilde_chat() $$, 'P0001', 'Vous n''êtes dans aucune guilde', 'chat réservé à la guilde');

-- ---------------------------------------------------------------------------
-- Fin d'expédition : trophées et réputation
update expeditions set day = 7, max_days = 7, defense = 500, gate_open = false where id = (select id from e);
update expedition_members set ate_today = true, drank_today = true, last_action_day = 7
where expedition_id = (select id from e);
update expedition_members set alive = false, died_on_day = 3 where expedition_id = (select id from e) and player_id = pg_temp.j(5);
insert into journal (expedition_id, player_id, day, kind, details)
values ((select id from e), pg_temp.j(5), 3, 'mort', '{"cause": "attaque"}');
insert into camp_stock (expedition_id, resource, quantity) values ((select id from e), 'minerai_rare', 12);
select is((resolve_night((select id from e), 7)->>'statut'), 'terminee', 'fin des 7 jours : rapatriement');

select is((select sum(quantity)::int from player_items i join item_types t on t.code = i.item
           where player_id = pg_temp.j(1) and t.kind = 'trophee'), 2, '7 jours : 2 trophées par survivant');
select is((select sum(quantity)::int from player_items i join item_types t on t.code = i.item
           where player_id = pg_temp.j(1) and t.kind = 'trouvaille'), 1, 'tenu jusqu''au bout : une trouvaille');
select is((select count(*)::int from player_items where player_id = pg_temp.j(5)), 0, 'les morts n''ont rien');
select ok((select bool_and(t.zone = 'mine') from player_items i join item_types t on t.code = i.item
           where player_id = pg_temp.j(1)), 'les trophées viennent de la zone');
select is((select reputation from guilds where id = (select id from g)), 82,
  'réputation : 7 jours × 10 + 12 rares, sans bonus car un mort');
select is((select quantity from guild_bank where guild_id = (select id from g) and resource = 'minerai_rare'), 12,
  'la banque reçoit quand même le butin');

-- Classement
insert into guilds (id, name, tag, reputation) values ('b2a00000-0000-0000-0000-000000000000', 'Vieille Garde', 'VGA', 500);
insert into guild_reputation (guild_id, points, created_at) values
  ('b2a00000-0000-0000-0000-000000000000', 500, now() - interval '10 days');
select is((classement_guildes()->0->>'tag'), 'GIV', 'le classement de la semaine passe avant le total');
select is((classement_guildes()->1->>'total')::int, 500, 'le total reste affiché');

-- ---------------------------------------------------------------------------
-- Revente et échanges
select pg_temp.en_tant_que(pg_temp.j(1)::text);
create temp table trouv as select item from player_items i join item_types t on t.code = i.item
  where player_id = pg_temp.j(1) and t.kind = 'trouvaille';
grant select on trouv to public;
update profiles set ecus = 0 where id = pg_temp.j(1);  -- sans les écus des succès
select is(objet_vendre((select item from trouv), 1), 30, 'revendre une trouvaille rapporte 30 écus');
select throws_ok($$ select objet_vendre((select item from trouv), 1) $$, 'P0001', 'Pas assez de cet objet',
  'on ne revend pas ce qu''on n''a plus');

delete from player_items where player_id in (pg_temp.j(1), pg_temp.j(2));
insert into player_items (player_id, item, quantity) values
  (pg_temp.j(1), 'dent_de_troll', 3), (pg_temp.j(2), 'croc_de_loup', 2);
create temp table t1 as select echange_proposer('p2_2', 'dent_de_troll', 2, 'croc_de_loup', 1, 0) as id;
grant select on t1 to public;
select throws_ok($$ select echange_proposer('p2_2', 'dent_de_troll', 9, null, 0, 0) $$, 'P0001', 'Pas assez de cet objet',
  'on ne propose que ce qu''on a');
select throws_ok($$ select echange_repondre((select id from t1), true) $$, 'P0001', 'Échange introuvable',
  'seul le destinataire répond');

select pg_temp.en_tant_que(pg_temp.j(2)::text);
select is(jsonb_array_length(mon_coffre()->'echanges'), 1, 'le destinataire voit l''offre');
select lives_ok($$ select echange_repondre((select id from t1), true) $$, 'il accepte');
select is((select quantity from player_items where player_id = pg_temp.j(2) and item = 'dent_de_troll'), 2,
  'il reçoit les dents de troll');
select is((select quantity from player_items where player_id = pg_temp.j(1) and item = 'croc_de_loup'), 1,
  'et donne un croc');
select throws_ok($$ select echange_repondre((select id from t1), true) $$, 'P0001', 'Cet échange est déjà clos',
  'on n''accepte pas deux fois');

-- Contre des écus, sans les avoir
select pg_temp.en_tant_que(pg_temp.j(1)::text);
create temp table t2 as select echange_proposer('p2_2', 'dent_de_troll', 1, null, 0, 50) as id;
grant select on t2 to public;
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select throws_ok($$ select echange_repondre((select id from t2), true) $$, 'P0001', 'Pas assez d''écus',
  'il faut les écus demandés');
update profiles set ecus = 60 where id = pg_temp.j(2);
select lives_ok($$ select echange_repondre((select id from t2), true) $$, 'avec les écus, ça passe');
select is((select ecus from profiles where id = pg_temp.j(1)), 80, 'le vendeur reçoit les écus (30 + 50)');

-- Annulation
select pg_temp.en_tant_que(pg_temp.j(2)::text);
create temp table t3 as select echange_proposer('p2_1', 'croc_de_loup', 1, null, 0, 5) as id;
grant select on t3 to public;
select lives_ok($$ select echange_annuler((select id from t3)) $$, 'celui qui propose peut annuler');
select is((select status from trades where id = (select id from t3)), 'annule', 'l''offre est annulée');

select * from finish();
rollback;

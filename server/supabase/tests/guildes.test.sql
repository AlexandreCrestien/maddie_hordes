-- Tests des guildes, phase 1. Lancer : cd server && npx supabase test db
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select * from no_plan();

create function pg_temp.en_tant_que(p_id text) returns void language sql as $$
  select set_config('request.jwt.claims', case when p_id is null then '' else json_build_object('sub', p_id)::text end, true);
$$;
create function pg_temp.j(n int) returns uuid language sql as $$
  select ('b0000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid;
$$;

insert into auth.users (id) select pg_temp.j(i) from generate_series(1, 9) i;
insert into profiles (id, pseudo) select pg_temp.j(i), 'guilde_' || i from generate_series(1, 9) i;

-- ---------------------------------------------------------------------------
-- Créer
select pg_temp.en_tant_que(pg_temp.j(1)::text);
create temp table g as select guilde_creer('Les Veilleurs', 'vei') as id;
grant select on g to public;
select is((select tag from guilds where id = (select id from g)), 'VEI', 'le tag est mis en majuscules');
select is((select rank from guild_members where player_id = pg_temp.j(1)), 'chef', 'le créateur est chef');
select throws_ok($$ select guilde_creer('Autre', 'AUT') $$, 'P0001', 'Vous êtes déjà dans une guilde',
  'une seule guilde par joueur');

select pg_temp.en_tant_que(pg_temp.j(9)::text);
select throws_ok($$ select guilde_creer('les veilleurs', 'ABC') $$, 'P0001', 'Ce nom de guilde est déjà pris',
  'nom unique, sans tenir compte des majuscules');
select throws_ok($$ select guilde_creer('Autre', 'VEI') $$, 'P0001', 'Ce tag est déjà pris', 'tag unique');

-- ---------------------------------------------------------------------------
-- Demandes et invitations
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select is(guilde_demander((select id from g)), 'demande', 'un joueur demande à entrer');
select throws_ok($$ select guilde_accepter('b0000000-0000-0000-0000-000000000002') $$, 'P0001',
  'Vous n''êtes dans aucune guilde', 'il faut être officier pour accepter');

select pg_temp.en_tant_que(pg_temp.j(1)::text);
select lives_ok($$ select guilde_accepter('b0000000-0000-0000-0000-000000000002') $$, 'le chef accepte la demande');
select is((select rank from guild_members where player_id = pg_temp.j(2)), 'membre', 'le joueur entre comme membre');
select is(guilde_inviter('guilde_3'), 'invitation', 'le chef invite par pseudo');

select pg_temp.en_tant_que(pg_temp.j(3)::text);
select is((guilde_infos()->'invitations'->0->>'tag'), 'VEI', 'le joueur invité voit l''invitation');
select is(guilde_demander((select id from g)), 'membre', 'accepter une invitation fait entrer directement');

-- 4 à 6 entrent aussi
select pg_temp.en_tant_que(pg_temp.j(1)::text);
select guilde_inviter('guilde_' || i) from generate_series(4, 6) i;
select pg_temp.en_tant_que(pg_temp.j(i)::text), guilde_demander((select id from g)) from generate_series(4, 6) i;
select is((select count(*)::int from guild_members where guild_id = (select id from g)), 6, '6 membres');

-- Refus d'une invitation
select pg_temp.en_tant_que(pg_temp.j(1)::text);
select guilde_inviter('guilde_7');
select pg_temp.en_tant_que(pg_temp.j(7)::text);
select lives_ok($$ select guilde_refuser((select id from g), 'b0000000-0000-0000-0000-000000000007') $$,
  'le joueur refuse l''invitation');
select is((select count(*)::int from guild_requests where player_id = pg_temp.j(7)), 0, 'l''invitation disparaît');
select pg_temp.en_tant_que(pg_temp.j(8)::text);
select throws_ok($$ select guilde_refuser((select id from g), 'b0000000-0000-0000-0000-000000000007') $$,
  'P0001', 'Vous ne pouvez pas refuser cette demande', 'un inconnu ne peut pas refuser pour un autre');

-- Taille maximale
update balance set value = 6 where key = 'guild_base_size';
select pg_temp.en_tant_que(pg_temp.j(1)::text);
select guilde_inviter('guilde_7');
select pg_temp.en_tant_que(pg_temp.j(7)::text);
select throws_ok($$ select guilde_demander((select id from g)) $$, 'P0001', 'La guilde est complète',
  'une guilde pleine refuse les nouveaux');
update balance set value = 30 where key = 'guild_base_size';

-- ---------------------------------------------------------------------------
-- Rangs
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select throws_ok($$ select guilde_promouvoir('b0000000-0000-0000-0000-000000000003', 'officier') $$,
  'P0001', 'Réservé au chef de guilde', 'un membre ne promeut pas');
select throws_ok($$ select guilde_lancer_expedition('mine', 15, 12) $$,
  'P0001', 'Réservé aux officiers', 'un membre ne lance pas d''expédition');

select pg_temp.en_tant_que(pg_temp.j(1)::text);
select lives_ok($$ select guilde_promouvoir('b0000000-0000-0000-0000-000000000002', 'officier') $$,
  'le chef nomme un officier');

select pg_temp.en_tant_que(pg_temp.j(2)::text);
select throws_ok($$ select guilde_exclure('b0000000-0000-0000-0000-000000000001') $$,
  'P0001', 'Vous ne pouvez pas exclure ce joueur', 'un officier n''exclut pas le chef');
select lives_ok($$ select guilde_exclure('b0000000-0000-0000-0000-000000000006') $$,
  'un officier exclut un membre');
select ok((select left_guild_at is not null from profiles where id = pg_temp.j(6)), 'l''exclu a un délai');

-- Délai de 24 h après un départ
select pg_temp.en_tant_que(pg_temp.j(6)::text);
select throws_ok($$ select guilde_creer('Solitaires', 'SOL') $$, 'P0001',
  'Vous avez quitté une guilde il y a moins de 24 h', 'pas de nouvelle guilde avant 24 h');
update profiles set left_guild_at = now() - interval '25 hours' where id = pg_temp.j(6);
select lives_ok($$ select guilde_creer('Solitaires', 'SOL') $$, 'après 24 h, c''est possible');
select lives_ok($$ select guilde_quitter() $$, 'le chef seul quitte : la guilde est dissoute');
select is((select count(*)::int from guilds where tag = 'SOL'), 0, 'la guilde vide est supprimée');

select pg_temp.en_tant_que(pg_temp.j(1)::text);
select throws_ok($$ select guilde_quitter() $$, 'P0001', 'Nommez d''abord un autre chef',
  'le chef ne part pas en laissant la guilde sans chef');
select lives_ok($$ select guilde_message_du_jour('Départ vendredi, prenez de l''eau') $$, 'message du jour');

-- ---------------------------------------------------------------------------
-- Expéditions de guilde
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select throws_ok($$ select guilde_lancer_expedition('mine', 10, 12) $$, 'P0001',
  'Durée possible : 7, 15 ou 30 jours', 'durée limitée');
create temp table e as select guilde_lancer_expedition('mine', 15, 12) as id;
grant select on e to public;
select ok((select signup_ends_at >= now() + interval '24 hours' and signup_ends_at < now() + interval '48 hours'
           from expeditions where id = (select id from e)), 'inscriptions de 24 à 48 h, jusqu''à minuit');
select throws_ok($$ select guilde_lancer_expedition('foret', 7, 10) $$, 'P0001',
  'Votre guilde a déjà le maximum d''expéditions en cours', 'une seule expédition de guilde à la fois');

-- Inscriptions : 1 à 4 de la guilde, 8 en renfort
select pg_temp.en_tant_que(pg_temp.j(i)::text), action_rejoindre((select id from e), 'garde')
from generate_series(1, 4) i;
select pg_temp.en_tant_que(pg_temp.j(8)::text);
select action_rejoindre((select id from e), 'eclaireur');
select is((select renfort from expedition_members where expedition_id = (select id from e) and player_id = pg_temp.j(8)),
  true, 'un joueur sans guilde vient en renfort');
select is((select renfort from expedition_members where expedition_id = (select id from e) and player_id = pg_temp.j(1)),
  false, 'un membre de la guilde n''est pas un renfort');

-- Limite de 3 expéditions, dont une seule de guilde
insert into guilds (id, name, tag) values ('c0000000-0000-0000-0000-000000000000', 'Autres', 'AUT');
insert into expeditions (id, zone, guild_id, signup_ends_at)
values ('c0000000-0000-0000-0000-000000000001', 'foret', 'c0000000-0000-0000-0000-000000000000', now() + interval '1 day');
insert into expeditions (id, zone) values
  ('c0000000-0000-0000-0000-000000000002', 'foret'),
  ('c0000000-0000-0000-0000-000000000003', 'foret'),
  ('c0000000-0000-0000-0000-000000000004', 'mine');
select throws_ok($$ select action_rejoindre('c0000000-0000-0000-0000-000000000001', 'garde') $$, 'P0001',
  'Vous êtes déjà dans une expédition de guilde', 'une seule expédition de guilde par joueur');
select lives_ok($$ select action_rejoindre('c0000000-0000-0000-0000-000000000002', 'garde') $$, 'expédition ouverte 1');
select lives_ok($$ select action_rejoindre('c0000000-0000-0000-0000-000000000003', 'garde') $$, 'expédition ouverte 2');
select throws_ok($$ select action_rejoindre('c0000000-0000-0000-0000-000000000004', 'garde') $$, 'P0001',
  'Vous êtes déjà dans 3 expéditions', '3 expéditions au plus');
delete from expeditions where id::text like 'c0000000%';
delete from guilds where id = 'c0000000-0000-0000-0000-000000000000';

-- Démarrage : pas avant la fin des inscriptions, puis départ à 5 inscrits
select is(start_due_guild_expeditions(), 0, 'rien avant la fin des inscriptions');
update expeditions set signup_ends_at = now() - interval '1 minute' where id = (select id from e);
select is(start_due_guild_expeditions(), 1, 'fin des inscriptions traitée');
select is((select status from expeditions where id = (select id from e)), 'en_cours', '5 inscrits : départ');
select is((select count(*)::int from guild_journal where guild_id = (select id from g) and kind = 'expedition_partie'),
  1, 'le départ est noté dans le journal de guilde');

-- Annulation faute d'inscrits
insert into expeditions (id, zone, guild_id, signup_ends_at)
values ('d0000000-0000-0000-0000-000000000000', 'foret', (select id from g), now() - interval '1 minute');
insert into expedition_members (expedition_id, player_id, role)
values ('d0000000-0000-0000-0000-000000000000', pg_temp.j(5), 'garde');
select start_due_guild_expeditions();
select is((select status from expeditions where id = 'd0000000-0000-0000-0000-000000000000'), 'annulee',
  'moins de 5 inscrits : annulée');

-- ---------------------------------------------------------------------------
-- Suivi
select pg_temp.en_tant_que(pg_temp.j(3)::text);
select is((guilde_suivi()->0->>'statut'), 'en_cours', 'le suivi montre l''expédition en cours d''abord');
select is((guilde_suivi()->0->>'vivants')::int, 5, 'le suivi compte les vivants');
select is(jsonb_array_length(guilde_suivi()->0->'membres'), 5, 'le suivi liste les membres');
select pg_temp.en_tant_que(pg_temp.j(9)::text);
select throws_ok($$ select guilde_suivi() $$, 'P0001', 'Vous n''êtes dans aucune guilde',
  'le suivi est réservé à la guilde');

-- ---------------------------------------------------------------------------
-- Retraite : butin à la banque
update expeditions set defense = 500, gate_open = false where id = (select id from e);
update expedition_members set ate_today = true, drank_today = true, last_action_day = 1
where expedition_id = (select id from e);
insert into camp_stock (expedition_id, resource, quantity) values
  ((select id from e), 'minerai_rare', 7), ((select id from e), 'fer', 3);
insert into inventory (expedition_id, player_id, resource, quantity)
values ((select id from e), pg_temp.j(1), 'minerai_rare', 2);

select pg_temp.en_tant_que(pg_temp.j(1)::text);
select is((action_retraite((select id from e), true)->>'pour')::int, 1, 'un premier vote pour la retraite');
select pg_temp.en_tant_que(pg_temp.j(2)::text);
select action_retraite((select id from e), true);

-- 2 sur 5 : pas de majorité, la nuit se joue et les votes repartent à zéro
select ok(resolve_night((select id from e), 1) ? 'attaque', '2 votes sur 5 : la nuit se joue normalement');
select is((select count(*)::int from expedition_members where expedition_id = (select id from e) and retreat_vote),
  0, 'les votes sont remis à zéro le matin');

update expedition_members set ate_today = true, drank_today = true, last_action_day = 2
where expedition_id = (select id from e);
select pg_temp.en_tant_que(pg_temp.j(i)::text), action_retraite((select id from e), true) from generate_series(1, 3) i;
select is((resolve_night((select id from e), 2)->>'retraite')::boolean, true, '3 votes sur 5 : retraite');
select is((select status from expeditions where id = (select id from e)), 'terminee', 'l''expédition est terminée');
select is((select (details->>'raison') from journal where expedition_id = (select id from e) and kind = 'fin'),
  'retraite', 'le journal indique la retraite');
select is((select quantity from guild_bank where guild_id = (select id from g) and resource = 'minerai_rare'),
  9, 'la ressource rare du camp et des sacs va à la banque');
select is((select quantity from guild_bank where guild_id = (select id from g) and resource = 'fer'),
  3, 'les autres ressources aussi');
select is((select count(*)::int from camp_stock where expedition_id = (select id from e)), 0, 'le camp est vidé');
select is(resolve_night((select id from e), 2), null, 'rejouer la nuit ne fait rien');
select is((select quantity from guild_bank where guild_id = (select id from g) and resource = 'minerai_rare'),
  9, 'et ne double pas le butin');

-- Expédition anéantie : tout est perdu
insert into expeditions (id, zone, status, day, guild_id, started_at)
values ('e0000000-0000-0000-0000-000000000000', 'foret', 'en_cours', 3, (select id from g), now());
insert into expedition_members (expedition_id, player_id, role, alive)
values ('e0000000-0000-0000-0000-000000000000', pg_temp.j(4), 'garde', false);
insert into camp_stock (expedition_id, resource, quantity)
values ('e0000000-0000-0000-0000-000000000000', 'bois_de_coeur', 5);
update expeditions set status = 'terminee' where id = 'e0000000-0000-0000-0000-000000000000';
select is((select count(*)::int from guild_bank where guild_id = (select id from g) and resource = 'bois_de_coeur'),
  0, 'expédition anéantie : rien n''arrive à la banque');
select is((select count(*)::int from guild_journal where guild_id = (select id from g) and kind = 'expedition_perdue'),
  1, 'la perte est notée dans le journal de guilde');

-- Infos de guilde
select pg_temp.en_tant_que(pg_temp.j(3)::text);
select is((guilde_infos()->'banque'->>'minerai_rare')::int, 9, 'les membres voient la banque');
select is((guilde_infos()->>'mon_rang'), 'membre', 'et leur rang');
select is(jsonb_array_length(guilde_infos()->'demandes'), 0, 'un membre ne voit pas les demandes');
select is((guilde_infos()->'guilde'->>'motd'), 'Départ vendredi, prenez de l''eau', 'le message du jour');

select * from finish();
rollback;

-- Données de test pour la base locale (appliquées par `npx supabase db reset`).
-- Deux expéditions ouvertes aux inscriptions : la mine en mode accéléré (journée de 2 h)
-- et la forêt en journées réelles. Pour lancer une expédition, dans le SQL editor :
--   select public.start_expedition('11111111-1111-1111-1111-111111111111');

insert into public.expeditions (id, zone, status, max_players, day_length) values
  ('11111111-1111-1111-1111-111111111111', 'mine', 'inscription', 15, interval '2 hours'),
  ('22222222-2222-2222-2222-222222222222', 'foret', 'inscription', 15, interval '24 hours');

-- Provisions de départ du camp
insert into public.camp_stock (expedition_id, resource, quantity)
select e.id, r.resource, r.quantity
from public.expeditions e
cross join (values ('bois', 6), ('eau', 6), ('vivres', 6)) as r(resource, quantity);

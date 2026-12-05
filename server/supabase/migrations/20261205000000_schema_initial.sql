-- Maddie : schéma initial du MVP (une expédition, zones forêt et mine).
-- Les joueurs lisent via RLS ; toute écriture passera par des fonctions security definer (à venir).

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  pseudo text not null unique check (char_length(pseudo) between 3 and 20),
  created_at timestamptz not null default now()
);

create table public.expeditions (
  id uuid primary key default gen_random_uuid(),
  zone text not null check (zone in ('foret', 'mine')),
  status text not null default 'inscription'
    check (status in ('inscription', 'en_cours', 'terminee')),
  day int not null default 0 check (day >= 0),
  max_days int not null default 30 check (max_days between 1 and 30),
  max_players int not null default 15 check (max_players between 1 and 15),
  -- Durée d'une journée de jeu : 24 h en vrai, plus court en mode test accéléré.
  day_length interval not null default interval '24 hours',
  defense int not null default 0,
  gate_open boolean not null default true,
  started_at timestamptz,
  created_at timestamptz not null default now()
);

create table public.expedition_members (
  expedition_id uuid not null references public.expeditions (id) on delete cascade,
  player_id uuid not null references public.profiles (id) on delete cascade,
  role text not null check (role in ('eclaireur', 'batisseur', 'artisan', 'garde', 'intendant')),
  action_points int not null default 6 check (action_points >= 0),
  pos_x int not null default 0,
  pos_y int not null default 0,
  alive boolean not null default true,
  died_on_day int,
  days_without_food int not null default 0,
  days_without_water int not null default 0,
  ate_today boolean not null default false,
  drank_today boolean not null default false,
  joined_at timestamptz not null default now(),
  primary key (expedition_id, player_id)
);

-- Réserve commune du camp.
create table public.camp_stock (
  expedition_id uuid not null references public.expeditions (id) on delete cascade,
  resource text not null,
  quantity int not null default 0 check (quantity >= 0),
  primary key (expedition_id, resource)
);

-- Journal du camp : chaque dépôt, retrait, chantier, attaque, mort.
create table public.journal (
  id bigint generated always as identity primary key,
  expedition_id uuid not null references public.expeditions (id) on delete cascade,
  player_id uuid references public.profiles (id) on delete set null,
  day int not null,
  kind text not null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index journal_expedition_day_idx on public.journal (expedition_id, day);

-- Vrai si l'utilisateur connecté fait partie de l'expédition.
create function public.is_member(exp_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.expedition_members m
    where m.expedition_id = exp_id and m.player_id = auth.uid()
  );
$$;

alter table public.profiles enable row level security;
alter table public.expeditions enable row level security;
alter table public.expedition_members enable row level security;
alter table public.camp_stock enable row level security;
alter table public.journal enable row level security;

create policy "profils lisibles par les joueurs connectés"
  on public.profiles for select to authenticated using (true);

create policy "chacun modifie son profil"
  on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create policy "chacun crée son profil"
  on public.profiles for insert to authenticated
  with check (id = auth.uid());

create policy "expéditions lisibles par les joueurs connectés"
  on public.expeditions for select to authenticated using (true);

create policy "membres visibles par leur expédition"
  on public.expedition_members for select to authenticated
  using (public.is_member(expedition_id));

create policy "réserve visible par l'expédition"
  on public.camp_stock for select to authenticated
  using (public.is_member(expedition_id));

create policy "journal visible par l'expédition"
  on public.journal for select to authenticated
  using (public.is_member(expedition_id));

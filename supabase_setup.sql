-- ПРЕМИЯ СЛЭЙКСОВ: схема базы данных Supabase
-- Вставьте весь файл в Supabase → SQL Editor → New query → Run.
-- Дата раскрытия результатов: 27 декабря 2026, 00:00 по UTC+1.
-- Если у вашей компании другой часовой пояс, измените отметку времени ниже
-- в ОБЕИХ функциях cast_vote и get_winners.

create extension if not exists pgcrypto;

create table if not exists public.nominations (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  description text not null default '',
  sort_order bigint not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.candidates (
  id uuid primary key default gen_random_uuid(),
  nomination_id uuid not null references public.nominations(id) on delete cascade,
  name text not null,
  image_url text,
  sort_order bigint not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.votes (
  id uuid primary key default gen_random_uuid(),
  nomination_id uuid not null references public.nominations(id) on delete cascade,
  candidate_id uuid not null references public.candidates(id) on delete cascade,
  voter_id uuid not null,
  created_at timestamptz not null default now(),
  constraint one_vote_per_nomination_per_browser unique(nomination_id, voter_id)
);

alter table public.nominations enable row level security;
alter table public.candidates enable row level security;
alter table public.votes enable row level security;

drop policy if exists "Public can read nominations" on public.nominations;
create policy "Public can read nominations" on public.nominations
for select to anon, authenticated using (active = true or auth.role() = 'authenticated');

drop policy if exists "Admins manage nominations" on public.nominations;
create policy "Admins manage nominations" on public.nominations
for all to authenticated using (true) with check (true);

drop policy if exists "Public can read candidates" on public.candidates;
create policy "Public can read candidates" on public.candidates
for select to anon, authenticated using (true);

drop policy if exists "Admins manage candidates" on public.candidates;
create policy "Admins manage candidates" on public.candidates
for all to authenticated using (true) with check (true);

-- У таблицы votes намеренно нет публичных SELECT/INSERT policies:
-- голоса записываются только через защищённую RPC-функцию, подсчёт скрыт до даты объявления.

create or replace function public.cast_vote(
  p_nomination_id uuid,
  p_candidate_id uuid,
  p_voter_id uuid
) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if now() >= timestamptz '2026-12-27 00:00:00+01' then
    raise exception 'Голосование завершено';
  end if;
  if p_voter_id is null then
    raise exception 'Не удалось определить участника';
  end if;
  if not exists (
    select 1 from public.nominations
    where id = p_nomination_id and active = true
  ) then
    raise exception 'Номинация не найдена или отключена';
  end if;
  if not exists (
    select 1 from public.candidates
    where id = p_candidate_id and nomination_id = p_nomination_id
  ) then
    raise exception 'Кандидат не относится к этой номинации';
  end if;
  insert into public.votes(nomination_id, candidate_id, voter_id)
  values (p_nomination_id, p_candidate_id, p_voter_id);
end;
$$;

create or replace function public.get_winners()
returns table(nomination_id uuid, candidate_id uuid, vote_count bigint)
language plpgsql
security definer
set search_path = public
as $$
begin
  if now() < timestamptz '2026-12-27 00:00:00+01' then
    raise exception 'Победители будут объявлены 27 декабря';
  end if;
  return query
  with totals as (
    select v.nomination_id, v.candidate_id, count(*)::bigint as total
    from public.votes v
    group by v.nomination_id, v.candidate_id
  ), ranked as (
    select t.*, dense_rank() over(partition by t.nomination_id order by t.total desc) as place
    from totals t
  )
  select r.nomination_id, r.candidate_id, r.total
  from ranked r
  where r.place = 1;
end;
$$;

revoke all on function public.cast_vote(uuid, uuid, uuid) from public;
grant execute on function public.cast_vote(uuid, uuid, uuid) to anon, authenticated;
revoke all on function public.get_winners() from public;
grant execute on function public.get_winners() to anon, authenticated;

grant select on public.nominations, public.candidates to anon, authenticated;
grant insert, update, delete on public.nominations, public.candidates to authenticated;

-- Публичное хранилище для фотографий кандидатов.
insert into storage.buckets(id, name, public)
values ('slayks-photos', 'slayks-photos', true)
on conflict (id) do update set public = true;

drop policy if exists "Public can view slayks photos" on storage.objects;
create policy "Public can view slayks photos" on storage.objects
for select to public using (bucket_id = 'slayks-photos');

drop policy if exists "Admins upload slayks photos" on storage.objects;
create policy "Admins upload slayks photos" on storage.objects
for insert to authenticated with check (bucket_id = 'slayks-photos');

drop policy if exists "Admins update slayks photos" on storage.objects;
create policy "Admins update slayks photos" on storage.objects
for update to authenticated using (bucket_id = 'slayks-photos') with check (bucket_id = 'slayks-photos');

drop policy if exists "Admins delete slayks photos" on storage.objects;
create policy "Admins delete slayks photos" on storage.objects
for delete to authenticated using (bucket_id = 'slayks-photos');

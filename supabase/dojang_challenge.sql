-- AI 도장깨기 챌린지 (기수제) — Supabase SQL 편집기에 한 번 붙여 넣어 실행
-- 기존 해봤수다 테이블(hbsd_lives, hbsd_registrations, hbsd_profiles, hbsd_admins)을 그대로 써요.
--  · 신청·입금·참여확정 = 기존 '모임'(hbsd_lives) + 신청자(hbsd_registrations, status='confirmed')
--  · 이 파일은 기수 / 인증 / 사진 보관함 / 달성률 순위만 추가해요.

-- 1) 기수 ---------------------------------------------------------------
create table if not exists public.hbsd_dojang_cohorts (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,                     -- 예: '1기'
  live_id     uuid references public.hbsd_lives(id) on delete set null, -- 신청·입금은 이 모임으로
  starts_on   date not null,                     -- 1일차 날짜 (한국 날짜)
  days        int  not null default 28,
  weekly_min  int  not null default 5,           -- 졸업 기준: 주마다 최소 도장 수
  reward      text,                              -- 예: '달성률 1~3위 스타벅스 쿠폰'
  is_published boolean not null default false,
  created_at  timestamptz not null default now()
);

-- 2) 인증 (하루 1장) ----------------------------------------------------
create table if not exists public.hbsd_dojang_proofs (
  id          uuid primary key default gen_random_uuid(),
  cohort_id   uuid not null references public.hbsd_dojang_cohorts(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  day         int  not null check (day between 1 and 60),
  image_path  text,                              -- storage 'dojang-proofs' 안의 경로
  note        text check (char_length(note) <= 500),
  status      text not null default 'pending' check (status in ('pending','approved','needs_fix')),
  admin_note  text,                              -- 보완 요청 사유
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  reviewed_at timestamptz,
  unique (cohort_id, user_id, day)
);
create index if not exists hbsd_dojang_proofs_cohort_status on public.hbsd_dojang_proofs(cohort_id, status);

-- 3) 도우미 함수 ----------------------------------------------------------
-- public.hbsd_is_admin() 은 이미 있는 함수를 그대로 써요 (hbsd_admins 에 있으면 관리자).

-- 이 기수에 참여 확정된 사람인가 (기존 모임 신청에서 입금 확인 = confirmed)
create or replace function public.hbsd_dojang_is_member(p_cohort uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from public.hbsd_dojang_cohorts c
    join public.hbsd_registrations r on r.live_id = c.live_id
    where c.id = p_cohort and r.user_id = auth.uid() and r.status = 'confirmed');
$$;

-- 그 날 미션이 열렸는가 (한국 날짜 기준, 끝난 뒤 3일까지 인증 받음)
create or replace function public.hbsd_dojang_day_open(p_cohort uuid, p_day int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from public.hbsd_dojang_cohorts c
    where c.id = p_cohort and p_day between 1 and c.days
      and (now() at time zone 'Asia/Seoul')::date >= c.starts_on + (p_day - 1)
      and (now() at time zone 'Asia/Seoul')::date <= c.starts_on + c.days + 2);
$$;

-- 4) 권한 (RLS) ----------------------------------------------------------
alter table public.hbsd_dojang_cohorts enable row level security;
alter table public.hbsd_dojang_proofs  enable row level security;

drop policy if exists dj_cohort_read  on public.hbsd_dojang_cohorts;
drop policy if exists dj_cohort_admin on public.hbsd_dojang_cohorts;
create policy dj_cohort_read  on public.hbsd_dojang_cohorts for select using (is_published or public.hbsd_is_admin());
create policy dj_cohort_admin on public.hbsd_dojang_cohorts for all    using (public.hbsd_is_admin()) with check (public.hbsd_is_admin());

drop policy if exists dj_proof_read   on public.hbsd_dojang_proofs;
drop policy if exists dj_proof_insert on public.hbsd_dojang_proofs;
drop policy if exists dj_proof_update on public.hbsd_dojang_proofs;
drop policy if exists dj_proof_admin  on public.hbsd_dojang_proofs;
-- 내 인증은 나만, 관리자는 전부
create policy dj_proof_read on public.hbsd_dojang_proofs for select
  using (user_id = auth.uid() or public.hbsd_is_admin());
-- 참여 확정자만, 열린 날만, '검토 대기'로만 올릴 수 있음
create policy dj_proof_insert on public.hbsd_dojang_proofs for insert
  with check (user_id = auth.uid() and status = 'pending'
              and public.hbsd_dojang_is_member(cohort_id)
              and public.hbsd_dojang_day_open(cohort_id, day));
-- 승인 전(대기·보완)인 내 인증만 다시 올릴 수 있고, 다시 올리면 '검토 대기'로
create policy dj_proof_update on public.hbsd_dojang_proofs for update
  using (user_id = auth.uid() and status in ('pending','needs_fix'))
  with check (user_id = auth.uid() and status = 'pending' and public.hbsd_dojang_day_open(cohort_id, day));
-- 관리자: 승인 / 보완 / 삭제
create policy dj_proof_admin on public.hbsd_dojang_proofs for all
  using (public.hbsd_is_admin()) with check (public.hbsd_is_admin());

-- 회원이 승인·보완 칸을 직접 바꾸지 못하게
create or replace function public.hbsd_dojang_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := now();
  if not public.hbsd_is_admin() then
    new.status := 'pending'; new.admin_note := null; new.reviewed_at := null;
    if tg_op = 'UPDATE' then new.cohort_id := old.cohort_id; new.day := old.day; new.user_id := old.user_id; end if;
  elsif tg_op = 'UPDATE' and new.status is distinct from old.status and new.status in ('approved','needs_fix') then
    new.reviewed_at := now();
  end if;
  return new;
end $$;
drop trigger if exists hbsd_dojang_guard on public.hbsd_dojang_proofs;
create trigger hbsd_dojang_guard before insert or update on public.hbsd_dojang_proofs
  for each row execute function public.hbsd_dojang_guard();

-- 5) 달성률 순위 (닉네임·승인 도장 수만 공개, 사진·글은 비공개) -------------
create or replace function public.hbsd_dojang_board(p_cohort uuid)
returns table(user_id uuid, nickname text, avatar_url text, approved int, is_me boolean)
language sql stable security definer set search_path = public as $$
  select r.user_id, p.nickname, p.avatar_url,
         coalesce((select count(*) from public.hbsd_dojang_proofs x
                   where x.cohort_id = c.id and x.user_id = r.user_id and x.status = 'approved'), 0)::int,
         r.user_id = auth.uid()
  from public.hbsd_dojang_cohorts c
  join public.hbsd_registrations r on r.live_id = c.live_id and r.status = 'confirmed'
  left join public.hbsd_profiles p on p.id = r.user_id
  where c.id = p_cohort and (c.is_published or public.hbsd_is_admin())
  order by 4 desc, p.nickname;
$$;
grant execute on function public.hbsd_dojang_board(uuid) to anon, authenticated;
grant execute on function public.hbsd_dojang_is_member(uuid) to authenticated;

-- 6) 인증 사진 보관함 (비공개: 본인 폴더 + 관리자만) ---------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dojang-proofs', 'dojang-proofs', false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','image/heif'])
on conflict (id) do nothing;

drop policy if exists dj_img_insert on storage.objects;
drop policy if exists dj_img_read   on storage.objects;
drop policy if exists dj_img_update on storage.objects;
drop policy if exists dj_img_delete on storage.objects;
-- 경로: {user_id}/{cohort_id}/{day}-{시각}.jpg
create policy dj_img_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'dojang-proofs' and (storage.foldername(name))[1] = auth.uid()::text);
create policy dj_img_read on storage.objects for select to authenticated
  using (bucket_id = 'dojang-proofs' and ((storage.foldername(name))[1] = auth.uid()::text or public.hbsd_is_admin()));
create policy dj_img_update on storage.objects for update to authenticated
  using (bucket_id = 'dojang-proofs' and (storage.foldername(name))[1] = auth.uid()::text);
create policy dj_img_delete on storage.objects for delete to authenticated
  using (bucket_id = 'dojang-proofs' and ((storage.foldername(name))[1] = auth.uid()::text or public.hbsd_is_admin()));

-- 도장깨기: 28일 → 평일 20개(월~금 5개 × 4주). 워크북 v8 기준.
-- n번째 미션은 시작일(월)부터 평일만 세어 열린다: starts_on + (n-1)/5*7 + (n-1)%5
alter table public.hbsd_dojang_cohorts alter column days set default 20;
alter table public.hbsd_dojang_cohorts alter column weekly_min set default 4;

create or replace function public.hbsd_dojang_day_open(p_cohort uuid, p_day int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from public.hbsd_dojang_cohorts c
    where c.id = p_cohort and p_day between 1 and c.days
      and (now() at time zone 'Asia/Seoul')::date >= c.starts_on + ((p_day - 1) / 5) * 7 + ((p_day - 1) % 5)
      and (now() at time zone 'Asia/Seoul')::date <= c.starts_on + ((c.days - 1) / 5) * 7 + ((c.days - 1) % 5) + 3);
$$;

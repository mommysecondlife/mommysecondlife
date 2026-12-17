-- 인스타툰 도장깨기: 2주 · 평일 도장 10개 (주 5개). 열리는 날 계산(hbsd_dojang_day_open)은 dojang_20.sql 그대로 써요.
alter table public.hbsd_dojang_cohorts alter column days set default 10;
alter table public.hbsd_dojang_cohorts alter column weekly_min set default 4;

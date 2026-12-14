-- 스킬 검토 사본 (Claude 공식 목록 규칙 2.F·3.F 대응, 2026-12-15 솔빈 결정: 남의 스킬은 검토한 사본만 전한다)
-- AI 커넥터(skillbook-mcp)는 더 이상 GitHub에서 그 자리에서 받아 오지 않는다.
-- 검토기(skillbook-copy)가 미리 원본을 한 번 받아 규칙 검사 + AI 검토를 하고, 통과한 사본(verdict = 'ok')만 커넥터가 전한다.
-- 사본은 고정: 원본이 나중에 바뀌어도 다시 받지 않는다.
-- 실행 순서: 이 파일 실행 → skillbook-copy 함수 배포(verify_jwt 끔) → skillbook-mcp 배포

-- ① 사본 표에 검토 결과 칸
alter table skillbook.skill_files add column if not exists verdict text check (verdict in ('ok','block'));
alter table skillbook.skill_files add column if not exists reason text;
alter table skillbook.skill_files add column if not exists reviewed_at timestamptz;

-- ② 회원이 쓰려고 했는데 사본이 없던 스킬 (커넥터가 넣고, 검토기가 먼저 처리)
create table if not exists skillbook.copy_wanted (
  skill_id bigint primary key references skillbook.skills(id) on delete cascade,
  at timestamptz not null default now(),
  tries int not null default 0
);
alter table skillbook.copy_wanted enable row level security;

-- ③ 검토할 차례인 스킬: 요청된 것 → 이번 주 순위(세트 포함)·한국 업무 세트·누군가 담은 스킬 순.
--    라이선스 확인된 공개(public) 남의 스킬 중 SKILL.md 검토 결과가 아직 없는 것
create or replace function skillbook.copy_next(p_n int)
returns table(id bigint, repo text, path text, wanted boolean)
language sql stable security definer set search_path = '' as $$
  with cur as (select max(week) w from skillbook.index_entries),
  want as (
    select skill_id id, 0 pri, at from skillbook.copy_wanted where tries < 3
    union all
    select m.id, 1, null from skillbook.index_entries e, cur
      cross join lateral unnest(coalesce(e.set_members, array[e.skill_id])) m(id)
      where e.week = cur.w and e.rank is not null
    union all select unnest(ids), 1, null from skillbook.kr_bundles
    union all select skill_id, 1, null from skillbook.saved
  ),
  w as (select id, min(pri) pri, min(at) at from want group by id)
  select k.id, k.origin_repo, k.origin_path, w.pri = 0
  from skillbook.skills k join w on w.id = k.id
  where not k.own and k.visibility = 'public' and k.origin_repo is not null and k.origin_path is not null
    and k.ko_summary is not null and not coalesce(k.risky,false) and coalesce(k.review_verdict,'') <> 'block'
    and k.dup_of is null and k.safety in ('pass','warn')
    and not exists (select 1 from skillbook.skill_files f where f.skill_id = k.id and f.path = k.origin_path and f.verdict is not null)
  order by w.pri, w.at nulls last, k.score desc nulls last, k.id
  limit greatest(1, least(p_n, 20))
$$;

create or replace function skillbook.trigger_copy()
returns bigint language sql security definer set search_path = '' as $$
  select net.http_post(
    url := 'https://pqqkugazcwmscwcoviww.supabase.co/functions/v1/skillbook-copy',
    headers := jsonb_build_object('Content-Type','application/json','x-krfit-token',(select token from skillbook.krfit_cfg where id = 1)),
    body := '{}'::jsonb, timeout_milliseconds := 150000)
  where exists (select 1 from skillbook.krfit_cfg where id = 1 and enabled)
    and exists (select 1 from skillbook.copy_next(1));
$$;

revoke all on function skillbook.copy_next(int), skillbook.trigger_copy() from public, anon, authenticated;

-- ④ 2분마다 검토 (skillbook-copy 배포 뒤)
select cron.unschedule(jobname) from cron.job where jobname = 'skillbook-copy-every-2min';
select cron.schedule('skillbook-copy-every-2min', '1-59/2 * * * *', 'select skillbook.trigger_copy()');

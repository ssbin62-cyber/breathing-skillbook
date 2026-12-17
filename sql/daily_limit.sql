-- 하루 무료 사용 횟수 (2026-12-17 솔빈 결정)
-- 무료 회원: AI 커넥터에서 스킬을 하루 3번까지 불러 쓸 수 있다. 모든 스킬을 쓸 수 있고 횟수만 다르다.
-- 제한 없음: 월 5,000원 구독 회원(결제 붙이면 status='active', plan='pro', paid_until 로 기록),
--            지금처럼 무료 체험 기간 안인 회원, 관리자 (skillbook.connector_ok 와 같은 기준).
-- 세는 법: use_skill 로 스킬 하나를 처음 부를 때 1번. 같은 날 같은 스킬을 다시 부르거나
--          그 스킬의 다른 파일을 받는 건 세지 않는다(그 스킬로 계속 대화하는 것). 날짜는 한국 시간 자정에 바뀐다.
-- 읽기·쓰기는 엣지함수(skillbook-mcp)만 한다. 표는 RLS 켜고 정책 없음.

create table if not exists skillbook.skill_uses (
  user_id uuid not null references auth.users(id) on delete cascade,
  day date not null,
  skill_id bigint not null,
  at timestamptz not null default now(),
  primary key (user_id, day, skill_id)
);
alter table skillbook.skill_uses enable row level security;

create or replace function skillbook.free_daily()
returns integer language sql immutable set search_path to '' as $$ select 3 $$;

create or replace function skillbook.kst_today()
returns date language sql stable set search_path to '' as $$ select (now() at time zone 'Asia/Seoul')::date $$;

-- 횟수 제한 없이 쓰는 회원인지
create or replace function skillbook.unlimited(p_user uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select skillbook.connector_ok(p_user);
$$;

-- 오늘 쓴 횟수와 남은 횟수 (사이트 내 정보 · 커넥터 안내용)
create or replace function skillbook.uses_today(p_user uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  with u as (select count(*)::int n from skillbook.skill_uses where user_id = p_user and day = skillbook.kst_today())
  select jsonb_build_object(
    'unlimited', skillbook.unlimited(p_user),
    'limit', skillbook.free_daily(),
    'used', u.n,
    'left', greatest(0, skillbook.free_daily() - u.n))
  from u;
$$;

-- 스킬을 부를 때 1번 쓰기. 남은 횟수가 없으면 ok=false (아무것도 적지 않음)
create or replace function skillbook.use_take(p_user uuid, p_skill bigint)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare d date := skillbook.kst_today(); n int; lim int := skillbook.free_daily();
begin
  if skillbook.unlimited(p_user) then
    insert into skillbook.skill_uses (user_id, day, skill_id) values (p_user, d, p_skill) on conflict do nothing;
    return jsonb_build_object('ok', true, 'unlimited', true);
  end if;
  -- 같은 회원이 동시에 여러 번 불러도 3번을 넘지 않게
  perform pg_advisory_xact_lock(hashtext('skill_uses:' || p_user::text));
  select count(*) into n from skillbook.skill_uses where user_id = p_user and day = d;
  if exists (select 1 from skillbook.skill_uses where user_id = p_user and day = d and skill_id = p_skill) then
    return jsonb_build_object('ok', true, 'unlimited', false, 'again', true, 'left', greatest(0, lim - n));
  end if;
  if n >= lim then
    return jsonb_build_object('ok', false, 'unlimited', false, 'left', 0);
  end if;
  insert into skillbook.skill_uses (user_id, day, skill_id) values (p_user, d, p_skill);
  return jsonb_build_object('ok', true, 'unlimited', false, 'again', false, 'left', lim - n - 1);
end $$;

revoke all on function skillbook.uses_today(uuid), skillbook.use_take(uuid, bigint), skillbook.unlimited(uuid) from public, anon, authenticated;

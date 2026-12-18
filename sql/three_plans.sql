-- 요금제 셋 (2026-12-18 솔빈 결정)
--   무료            하루 3회 스킬 불러 쓰기 (sql/daily_limit.sql)
--   베이직 월 5,000원  스킬만 횟수 제한 없이. 다른 스킬북 서비스는 넣지 않는다.
--   프로   월 19,900원 베이직 + 스킬북 서비스 전부: 사장님 비서, AI별 맞춤 묶음, 내 가게 정보 기억, 사장님 마감 달력(알림·로드맵)
-- members.plan: 'basic' = 베이직, 'pro' = 프로 ('lite'는 예전 값이라 베이직으로 본다).
-- 가입 후 30일 무료 체험(status='trial')은 그대로이고, 체험 중에는 프로와 같다. 관리자도 프로와 같다.
-- 결제는 아직 붙이지 않았다. 결제가 붙으면 status='active', plan, paid_until 로 기록한다.

-- 지금 회원의 요금제 단계: 0 무료, 1 베이직, 2 프로
create or replace function skillbook.plan_level(p_user uuid)
returns integer language sql stable security definer set search_path to '' as $$
  select case when skillbook.is_admin(p_user) then 2 else coalesce((
    select case
      when m.status = 'trial' and m.trial_end > now() then 2
      when m.status = 'active' and m.paid_until is not null and m.paid_until >= now()
        then case when m.plan = 'pro' then 2 else 1 end
      else 0 end
    from skillbook.members m where m.user_id = p_user), 0) end;
$$;

-- 기능마다 어느 단계부터 열리는지. 한곳에서만 정한다 (사이트 index.html 의 FEAT_TIER 와 같이 맞춘다).
--   shop 내 가게 정보 기억 · cal 사장님 마감 달력(알림·로드맵) · ai AI별 맞춤 묶음 · bundles 사장님 비서
-- 베이직에 열려면 그 기능을 1로 바꾼다.
create or replace function skillbook.feat_tier(p_feat text)
returns integer language sql immutable set search_path to '' as $$
  select case p_feat
    when 'shop' then 2
    when 'cal' then 2
    when 'ai' then 2
    when 'bundles' then 2
    else 2 end;
$$;

create or replace function skillbook.feat_ok(p_user uuid, p_feat text)
returns boolean language sql stable security definer set search_path to '' as $$
  select skillbook.plan_level(p_user) >= skillbook.feat_tier(p_feat);
$$;

-- 스킬을 횟수 제한 없이: 베이직 이상
create or replace function skillbook.unlimited(p_user uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select skillbook.plan_level(p_user) >= 1;
$$;

-- 예전 이름. 지금 쓰는 곳: 마감 알림 푸시(skillbook-push), 커넥터 출입증의 plan 값.
-- 마감 달력과 같은 기준으로 둔다.
create or replace function skillbook.connector_ok(p_user uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select skillbook.feat_ok(p_user, 'cal');
$$;

revoke all on function skillbook.plan_level(uuid), skillbook.feat_ok(uuid, text), skillbook.unlimited(uuid) from public, anon, authenticated;

-- 광고 (2026-12-18 솔빈: "베이직에도 광고를 넣어 무료버전의 절반 수준으로 광고해")
--   무료: 스킬 화면마다 광고 1개 · 베이직: 스킬 화면 두 번에 한 번 꼴로 광고 1개 (사이트 fillAds에서 나눈다) · 프로·체험·관리자: 광고 없음
-- 예전에는 기본(basic)도 광고가 없었다. 이제 광고 없음은 프로 단계만.
create or replace function skillbook.ad_free(p_user uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select p_user is not null and skillbook.plan_level(p_user) >= 2;
$$;
revoke all on function skillbook.ad_free(uuid) from public, anon, authenticated;

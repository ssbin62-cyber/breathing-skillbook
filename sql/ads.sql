-- 사이트 광고 카드 (2026-12-13 솔빈 결정, 약관 5-1)
-- 광고는 비회원 · 요금제 없는 회원(체험 끝남·결제 끊김) · 라이트 회원 화면에만.
-- 기본 · 프로 회원, 무료 체험 중인 회원, 관리자는 광고 없음. AI 커넥터(AI 대화)에는 광고를 넣지 않는다.
-- 맞춤은 스킬 주제로만 한다. 회원 정보로 고르지 않고, 기록은 광고별·날짜별 노출·클릭 수만 남긴다.
-- 표는 엣지함수 skillbook-desk(postgres 역할)만 읽고 쓴다.

create table if not exists skillbook.ads (
  id bigint generated always as identity primary key,
  advertiser text not null check (char_length(advertiser) between 1 and 40),   -- 광고주 이름 (카드 맨 위에 크게)
  title text not null check (char_length(title) between 1 and 40),            -- 상품 이름
  body text not null default '' check (char_length(body) <= 120),             -- 한 줄 설명
  link text not null check (link ~ '^https://'),                              -- 누르면 가는 곳
  image text check (image is null or image ~ '^https://'),                    -- 그림 주소 (없어도 됨)
  topics text[] not null default '{}',                                        -- 보일 스킬 주제. 비우면 모든 주제
  code text check (code is null or char_length(code) <= 30),                  -- 광고별 할인 코드 (효과 확인용)
  starts_on date not null default (now() at time zone 'Asia/Seoul')::date,
  ends_on date,                                                               -- 이날까지 보임 (비우면 계속)
  active boolean not null default true,                                       -- 끄면 바로 안 보임
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists skillbook.ad_events (
  ad_id bigint not null references skillbook.ads(id) on delete cascade,
  day date not null,
  imps int not null default 0,
  clicks int not null default 0,
  primary key (ad_id, day)
);

alter table skillbook.ads enable row level security;
alter table skillbook.ad_events enable row level security;
revoke all on skillbook.ads, skillbook.ad_events from anon, authenticated;

-- 이 사람이 광고 없이 보는지. 관리자, 체험 기간 안, 결제 기한이 남은 기본·프로 회원이면 true (2026-12-18부터는 sql/three_plans.sql에서 프로 단계만 true로 바꾼다)
create or replace function skillbook.ad_free(p_user uuid)
 returns boolean language sql stable security definer set search_path to ''
as $f$
  select p_user is not null and (skillbook.is_admin(p_user) or exists (
    select 1 from skillbook.members m where m.user_id = p_user and (
      (m.status = 'trial' and m.trial_end > now())
      or (m.status = 'active' and m.plan in ('basic', 'pro') and m.paid_until is not null and m.paid_until >= now())
    )));
$f$;
revoke all on function skillbook.ad_free(uuid) from public, anon, authenticated;

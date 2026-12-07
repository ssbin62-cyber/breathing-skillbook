-- 관리자 통계 + 문의함 (2026-12-07)
-- 엣지함수 skillbook-desk만 읽고 쓴다 (postgres 권한). 사이트·일반 회원은 표를 직접 못 본다.

-- ① 이용 기록: 방문·페이지·검색·로그인·커넥터 호출
--   vid = 브라우저마다 무작위로 만든 방문자 표시(이름·이메일 아님). 로그인 기록이 vid와 회원을 이어 준다.
create table if not exists skillbook.events (
  id bigserial primary key,
  at timestamptz not null default now(),
  kind text not null,            -- visit, page, search, login, mcp
  vid text,
  user_id uuid,
  v text,                        -- 페이지 경로, 검색어, 로그인 방법, 도구 이름
  n integer,                     -- 검색 결과 수 등
  meta jsonb                     -- 유입 경로(ref), 기기(dev), AI 서비스(svc)
);
create index if not exists events_at on skillbook.events (at);
create index if not exists events_kind_at on skillbook.events (kind, at);
create index if not exists events_vid_at on skillbook.events (vid, at);
alter table skillbook.events enable row level security;
revoke all on skillbook.events from anon, authenticated;

-- ② 문의함
create table if not exists skillbook.inquiries (
  id bigserial primary key,
  at timestamptz not null default now(),
  user_id uuid,
  email text,
  kind text not null default '기타',
  body text not null,
  page text,
  ip_hash text,
  status text not null default 'new' check (status in ('new', 'done', 'spam')),
  reply text,
  replied_at timestamptz,
  reply_seen timestamptz
);
create index if not exists inquiries_at on skillbook.inquiries (at desc);
create index if not exists inquiries_user on skillbook.inquiries (user_id);
alter table skillbook.inquiries enable row level security;
revoke all on skillbook.inquiries from anon, authenticated;

-- ③ 관리자 통계 (최근 p_days일, 날짜는 한국 시간). 관리자 본인의 기록은 빼고 센다.
create or replace function skillbook.admin_stats(p_days integer)
 returns jsonb language sql stable security definer set search_path to ''
as $f$
with
adm as (select user_id from skillbook.members where is_admin),
advid as (select distinct e.vid from skillbook.events e where e.vid is not null and e.user_id in (select user_id from adm)),
since as (select now() - make_interval(days => p_days) t),
ev as (
  select e.*, (e.at at time zone 'Asia/Seoul')::date d from skillbook.events e
  where e.at > (select t from since)
    and (e.user_id is null or e.user_id not in (select user_id from adm))
    and (e.vid is null or e.vid not in (select vid from advid))),
mem as (select m.* from skillbook.members m where not coalesce(m.is_admin, false)),
days as (
  select generate_series((now() at time zone 'Asia/Seoul')::date - (p_days - 1), (now() at time zone 'Asia/Seoul')::date, interval '1 day')::date d),
firstid as (
  select distinct on (i.user_id) i.user_id, i.provider from auth.identities i
  where i.user_id in (select user_id from mem) order by i.user_id, i.created_at)
select jsonb_build_object(
  'days', p_days,
  'summary', jsonb_build_object(
    'members', (select count(*) from mem),
    'new_members', (select count(*) from mem where created_at > (select t from since)),
    'visitors', (select count(distinct vid) from ev where kind = 'visit'),
    'visits', (select count(*) from ev where kind = 'visit'),
    'pages', (select count(*) from ev where kind = 'page'),
    'searches', (select count(*) from ev where kind = 'search'),
    'logins', (select count(*) from ev where kind = 'login'),
    'mcp_calls', (select count(*) from ev where kind = 'mcp'),
    'mcp_users', (select count(distinct user_id) from ev where kind = 'mcp'),
    'asks_new', (select count(*) from skillbook.inquiries where status = 'new'),
    'asks', (select count(*) from skillbook.inquiries where at > (select t from since) and status <> 'spam')),
  'daily', (select jsonb_agg(jsonb_build_object(
      'd', x.d,
      'visitors', (select count(distinct vid) from ev where kind = 'visit' and ev.d = x.d),
      'signups', (select count(*) from mem where (created_at at time zone 'Asia/Seoul')::date = x.d),
      'searches', (select count(*) from ev where kind = 'search' and ev.d = x.d),
      'mcp', (select count(*) from ev where kind = 'mcp' and ev.d = x.d)) order by x.d) from days x),
  'funnel', jsonb_build_object(
    'visitors', (select count(distinct vid) from ev where kind = 'visit'),
    'join_view', (select count(distinct vid) from ev where kind = 'page' and v = 'join'),
    'signups', (select count(*) from mem where created_at > (select t from since)),
    'searched', (select count(distinct vid) from ev where kind = 'search'),
    'skill_view', (select count(distinct vid) from ev where kind = 'page' and (v ~ '^k-\d+$' or v ~ '^s-'))),
  'members', jsonb_build_object(
    'trial', (select count(*) from mem where status = 'trial' and trial_end > now()),
    'trial_over', (select count(*) from mem where status = 'trial' and trial_end <= now()),
    'paid', (select coalesce(jsonb_object_agg(plan, n), '{}'::jsonb) from (select plan, count(*) n from mem where status = 'active' and paid_until >= now() group by plan) p),
    'ended_trials', (select count(*) from mem where trial_end <= now()),
    'converted', (select count(*) from mem where trial_end <= now() and status = 'active' and paid_until >= now())),
  'join_by', (select coalesce(jsonb_object_agg(provider, n), '{}'::jsonb) from (select provider, count(*) n from firstid group by provider) p),
  'linked_by', (select coalesce(jsonb_object_agg(provider, n), '{}'::jsonb) from (
      select i.provider, count(*) n from auth.identities i where i.user_id in (select user_id from mem) group by i.provider) p),
  'login_by', (select coalesce(jsonb_object_agg(v, n), '{}'::jsonb) from (select v, count(*) n from ev where kind = 'login' group by v) p),
  'top_pages', (select coalesce(jsonb_agg(jsonb_build_object('v', v, 'n', n, 'u', u) order by n desc), '[]'::jsonb) from (
      select v, count(*) n, count(distinct vid) u from ev where kind = 'page' group by v order by n desc limit 15) p),
  'top_skills', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', k.name, 'n', p.n) order by p.n desc), '[]'::jsonb) from (
      select substring(v from 3)::bigint id, count(*) n from ev where kind = 'page' and v ~ '^k-\d{1,15}$' group by 1 order by 2 desc limit 15) p
      left join skillbook.skills k on k.id = p.id),
  'top_searches', (select coalesce(jsonb_agg(jsonb_build_object('q', q, 'n', n, 'zero', z) order by n desc), '[]'::jsonb) from (
      select lower(v) q, count(*) n, bool_and(coalesce(ev.n, 1) = 0) z from ev where kind = 'search' group by 1 order by 2 desc limit 20) p),
  'zero_searches', (select coalesce(jsonb_agg(jsonb_build_object('q', q, 'n', n) order by n desc), '[]'::jsonb) from (
      select lower(v) q, count(*) n from ev where kind = 'search' and ev.n = 0 group by 1 order by 2 desc limit 15) p),
  'referrers', (select coalesce(jsonb_agg(jsonb_build_object('v', r, 'n', n) order by n desc), '[]'::jsonb) from (
      select coalesce(nullif(meta->>'ref', ''), '직접 방문') r, count(*) n from ev where kind = 'visit' group by 1 order by 2 desc limit 12) p),
  'devices', (select coalesce(jsonb_object_agg(dv, n), '{}'::jsonb) from (
      select coalesce(meta->>'dev', '?') dv, count(distinct vid) n from ev where kind = 'visit' group by 1) p),
  'mcp_by_svc', (select coalesce(jsonb_agg(jsonb_build_object('v', s, 'n', n, 'u', u) order by n desc), '[]'::jsonb) from (
      select coalesce(meta->>'svc', '?') s, count(*) n, count(distinct user_id) u from ev where kind = 'mcp' group by 1) p),
  'mcp_by_tool', (select coalesce(jsonb_agg(jsonb_build_object('v', v, 'n', n) order by n desc), '[]'::jsonb) from (
      select v, count(*) n from ev where kind = 'mcp' group by 1) p),
  'mcp_connected', (select count(distinct x.user_id) from auth.sessions x where x.oauth_client_id is not null and x.user_id in (select user_id from mem)),
  'requests', jsonb_build_object(
    'n', (select count(*) from skillbook.skill_requests r where r.at > (select t from since) and (r.user_id is null or r.user_id not in (select user_id from adm))),
    'added', (select coalesce(sum(added), 0) from skillbook.skill_requests r where r.at > (select t from since) and (r.user_id is null or r.user_id not in (select user_id from adm))),
    'recent', (select coalesce(jsonb_agg(jsonb_build_object('at', at, 'q', q, 'via', via, 'found', found, 'added', added) order by at desc), '[]'::jsonb) from (
        select r.* from skillbook.skill_requests r where r.at > (select t from since) and (r.user_id is null or r.user_id not in (select user_id from adm))
        order by r.at desc limit 10) p)),
  'details_made', (select count(*) from skillbook.detail_requests r where r.at > (select t from since) and r.ok and (r.user_id is null or r.user_id not in (select user_id from adm))),
  'community', jsonb_build_object(
    'posts', (select count(*) from skillbook.posts where created_at > (select t from since) and user_id not in (select user_id from adm)),
    'comments', (select count(*) from skillbook.comments where created_at > (select t from since) and user_id not in (select user_id from adm)),
    'likes', (select count(*) from skillbook.post_likes where at > (select t from since)),
    'reports', (select count(*) from skillbook.reports where at > (select t from since)),
    'saved', (select count(*) from skillbook.saved where at > (select t from since) and user_id not in (select user_id from adm)),
    'follows', (select count(*) from skillbook.follows where at > (select t from since) and user_id not in (select user_id from adm)),
    'votes', (select count(*) from skillbook.ratings where at > (select t from since) and user_id not in (select user_id from adm))),
  'recent_members', (select coalesce(jsonb_agg(jsonb_build_object('email', m.email, 'at', m.created_at, 'status', m.status, 'plan', m.plan,
      'trial_end', m.trial_end, 'via', f.provider) order by m.created_at desc), '[]'::jsonb) from (
      select * from mem order by created_at desc limit 15) m left join firstid f on f.user_id = m.user_id)
);
$f$;
revoke all on function skillbook.admin_stats(integer) from public, anon, authenticated;

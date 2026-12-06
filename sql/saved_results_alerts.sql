-- 브리딩 스킬북: ① 내 스킬함(즐겨찾기) ② 써 본 결과 사진 ③ 관심 주제 알림
-- 모든 읽기·쓰기는 엣지함수(skillbook-me, skillbook-community)가 대신 한다. 표는 RLS 켜고 정책 없음.

-- ① 내 스킬함 ─────────────────────────────────────────────
create table if not exists skillbook.saved (
  user_id uuid not null,
  skill_id bigint not null references skillbook.skills(id) on delete cascade,
  at timestamptz not null default now(),
  primary key (user_id, skill_id)
);
create index if not exists saved_skill on skillbook.saved (skill_id);

-- ② 써 본 결과(전후 사진) ─────────────────────────────────
-- 글 종류에 '결과'(result) 추가, 글마다 사진 최대 4장 [{"p":"u/<회원>/<이름>.webp","l":"before|after|"}]
alter table skillbook.posts drop constraint if exists posts_kind_check;
alter table skillbook.posts add constraint posts_kind_check check (kind in ('tip','idea','question','result'));
alter table skillbook.posts add column if not exists images jsonb not null default '[]'::jsonb;
create index if not exists posts_result on skillbook.posts (skill_id, created_at desc) where not hidden and images <> '[]'::jsonb;

-- 올린 사진 기록 (하루 올리기 한도 계산, 글에 안 쓰인 사진 정리용)
create table if not exists skillbook.images (
  path text primary key,
  user_id uuid not null,
  bytes int not null,
  at timestamptz not null default now(),
  post_id bigint references skillbook.posts(id) on delete set null
);
create index if not exists images_user on skillbook.images (user_id, at desc);

-- 사진 보관함: 누구나 볼 수 있고(공개), 한 장 2MB까지, jpg·png·webp만. 올리기는 엣지함수만 한다.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('community', 'community', true, 2097152, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = true, file_size_limit = 2097152, allowed_mime_types = array['image/jpeg','image/png','image/webp'];

-- ③ 관심 주제 알림 ─────────────────────────────────────────
create table if not exists skillbook.follows (
  user_id uuid not null,
  topic text not null,
  at timestamptz not null default now(),
  primary key (user_id, topic)
);
create index if not exists follows_topic on skillbook.follows (topic);

alter table skillbook.members add column if not exists alert_seen timestamptz not null default now(); -- 사이트 알림함을 마지막으로 본 때

-- 지난번 순위 사진(비교용)
create table if not exists skillbook.alert_snap (
  topic text not null,
  skill_id bigint not null,
  rank int not null,
  primary key (topic, skill_id)
);
-- 새 소식: top1 = 주제 1위가 바뀜, new = TOP 10에 새로 들어옴
create table if not exists skillbook.alerts (
  id bigint generated always as identity primary key,
  topic text not null,
  skill_id bigint not null references skillbook.skills(id) on delete cascade,
  kind text not null check (kind in ('top1','new')),
  rank int not null,
  at timestamptz not null default now()
);
create index if not exists alerts_topic on skillbook.alerts (topic, at desc);

alter table skillbook.saved enable row level security;
alter table skillbook.images enable row level security;
alter table skillbook.follows enable row level security;
alter table skillbook.alert_snap enable row level security;
alter table skillbook.alerts enable row level security;
revoke all on skillbook.saved, skillbook.images, skillbook.follows, skillbook.alert_snap, skillbook.alerts from anon, authenticated;

-- 매일 순위를 다시 매긴 뒤(04:00 KST) 지난번과 비교해 새 소식을 만든다. 처음 한 번은 비교 기준만 만든다.
create or replace function skillbook.make_alerts()
returns int language plpgsql security definer set search_path to '' as $$
declare w date; n int := 0; first boolean;
begin
  select max(week) into w from skillbook.index_entries;
  if w is null then return 0; end if;
  select not exists (select 1 from skillbook.alert_snap) into first;
  if not first then
    with cur as (
      select topic, skill_id, rank from skillbook.index_entries where week = w and rank is not null and rank <= 10
    ), ev as (
      select c.topic, c.skill_id, 'top1'::text kind, c.rank from cur c
      where c.rank = 1 and not exists (select 1 from skillbook.alert_snap s where s.topic = c.topic and s.skill_id = c.skill_id and s.rank = 1)
      union all
      select c.topic, c.skill_id, 'new', c.rank from cur c
      where c.rank > 1 and not exists (select 1 from skillbook.alert_snap s where s.topic = c.topic and s.skill_id = c.skill_id)
    ), ins as (
      insert into skillbook.alerts (topic, skill_id, kind, rank)
      select ev.topic, ev.skill_id, ev.kind, ev.rank from ev
      where not exists (select 1 from skillbook.alerts a where a.topic = ev.topic and a.skill_id = ev.skill_id and a.kind = ev.kind and a.at > now() - interval '14 days')
      returning 1
    ) select count(*) into n from ins;
  end if;
  delete from skillbook.alert_snap;
  insert into skillbook.alert_snap (topic, skill_id, rank)
  select topic, skill_id, min(rank) from skillbook.index_entries where week = w and rank is not null and rank <= 10 group by topic, skill_id;
  delete from skillbook.alerts where at < now() - interval '90 days';
  return n;
end $$;
revoke all on function skillbook.make_alerts() from public, anon, authenticated;

select skillbook.make_alerts();  -- 비교 기준 만들기

-- 알림은 메일 없이 사이트 알림함으로만 (2026-12-06 솔빈 결정)
select cron.unschedule(jobname) from cron.job where jobname = 'skillbook-alerts-daily';
select cron.schedule('skillbook-alerts-daily', '30 19 * * *', 'select skillbook.make_alerts()');

-- 사이트·커넥터가 내 스킬함을 볼 때 쓰는 목록 (스킬 카드 + 이번 주 순위)
create or replace function skillbook.saved_list(p_uid uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  with cur as (select max(week) w from skillbook.index_entries)
  select coalesce(jsonb_agg(x order by x.at desc), '[]'::jsonb) from (
    select s.at, k.id, k.name, k.ko_summary ko, k.topic, k.visibility vis, k.review_verdict = 'caution' caution,
      (select min(e.rank) from skillbook.index_entries e, cur where e.week = cur.w and e.rank is not null and (e.skill_id = k.id or k.id = any(e.set_members))) rank
    from skillbook.saved s join skillbook.skills k on k.id = s.skill_id
    where s.user_id = p_uid
  ) x
$$;
revoke all on function skillbook.saved_list(uuid) from public, anon, authenticated;

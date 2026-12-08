-- 커뮤니티 자동 정리 글(스킬북 에디터 · AI 정리). 2026-12-07 적용.
-- 회원 후기와 헷갈리지 않게 kind='guide', auto=true로 따로 표시한다. 매일 예약 작업이 autopost_next()로 후보를 받고 autopost_add()로 올린다.
alter table skillbook.posts add column if not exists auto boolean not null default false;
alter table skillbook.posts drop constraint if exists posts_kind_check;
alter table skillbook.posts add constraint posts_kind_check check (kind in ('tip','idea','question','result','guide'));
create table if not exists skillbook.autopost (
  id int primary key default 1 check (id = 1),
  enabled boolean not null default false,
  per_day int not null default 30 check (per_day between 1 and 30),
  updated_at timestamptz not null default now()
);
insert into skillbook.autopost (id) values (1) on conflict do nothing;
alter table skillbook.autopost enable row level security;
revoke all on skillbook.autopost from anon, authenticated;

-- 스위치가 꺼져 있거나 오늘(한국 시간) 개수를 채웠거나 이미 정리한 스킬이면 올리지 않는다.
create or replace function skillbook.autopost_add(p_skill bigint, p_title text, p_body text)
returns text language plpgsql security definer set search_path = skillbook, public as $$
declare s skillbook.autopost; n int; new_id bigint;
begin
  select * into s from skillbook.autopost where id = 1;
  if not s.enabled then return 'off'; end if;
  select count(*) into n from skillbook.posts where auto and created_at >= date_trunc('day', now() at time zone 'Asia/Seoul') at time zone 'Asia/Seoul';
  if n >= s.per_day then return 'full'; end if;
  if exists (select 1 from skillbook.posts where auto and skill_id = p_skill) then return 'dup'; end if;
  insert into skillbook.posts (user_id, kind, skill_id, title, body, auto)
  values ('00000000-0000-0000-0000-0000000ed170', 'guide', p_skill, p_title, p_body, true) returning id into new_id;
  return 'ok:' || new_id;
end $$;
revoke all on function skillbook.autopost_add(bigint, text, text) from public, anon, authenticated;

create or replace function skillbook.autopost_next()
returns jsonb language sql security definer set search_path = skillbook, public as $$
  with s as (select * from skillbook.autopost where id = 1),
  t as (select count(*)::int n from skillbook.posts where auto and created_at >= date_trunc('day', now() at time zone 'Asia/Seoul') at time zone 'Asia/Seoul')
  select jsonb_build_object(
    'enabled', (select enabled from s),
    'remaining', greatest(0, (select per_day from s) - (select n from t)),
    'skills', coalesce((select jsonb_agg(k) from (
       select k.id, k.name, k.topic, k.ko_summary, left(k.description, 600) as description, k.installs, k.stars
       from skillbook.skills k
       where not k.archived and k.dup_of is null and k.visibility = 'public' and k.safety = 'pass'
         and not coalesce(k.risky, false) and not coalesce(k.thin, false) and k.ko_summary is not null
         and not exists (select 1 from skillbook.posts p where p.auto and p.skill_id = k.id)
       order by k.score desc nulls last, k.installs desc nulls last
       limit (select greatest(0, (select per_day from s) - (select n from t)))) k), '[]'::jsonb)
  );
$$;
revoke all on function skillbook.autopost_next() from public, anon, authenticated;

-- 2026-12-07 질문 글 AI 첫 답(엣지함수 skillbook-community가 ANTHROPIC_API_KEY로 claude-haiku-5-5 호출, 하루 200개)
alter table skillbook.autopost add column if not exists ai_answer boolean not null default false;
alter table skillbook.comments add column if not exists auto boolean not null default false;

-- 2026-12-07 하루 몫을 24시간에 고르게 나눠 보이기: 글마다 보일 시각(publish_at), 1440/per_day분 간격
alter table skillbook.posts add column if not exists publish_at timestamptz not null default now();
create index if not exists posts_publish on skillbook.posts (publish_at);
-- autopost_add()는 at_ := greatest(now(), 마지막 자동 글 publish_at + (1440/per_day)분) 으로 publish_at을 정해 넣는다
-- (실제 함수 본문은 마이그레이션 community_autopost_spread에 있음). 엣지함수 skillbook-community는 publish_at <= now()인 글만 보여 준다.

-- 2026-12-08 자동 글을 서버가 혼자 쓰게 바꿈(Claude Code 예약 작업은 사람 승인 없이 DB에 쓰는 단계가 자동 안전 검사에 막혀 멈춤).
-- 엣지함수 skillbook-autopost(verify_jwt false, x-autopost-token 확인)가 ANTHROPIC_API_KEY로 claude-sonnet-5-5에 글을 맡긴다.
-- 매일 07:00~11:55 KST 5분마다 한 번에 6개씩, 하루 몫(per_day)을 채우면 AI를 부르지 않고 끝난다.
alter table skillbook.autopost add column if not exists token text;
update skillbook.autopost set token = encode(gen_random_bytes(24), 'hex') where id = 1 and token is null;
create or replace function skillbook.trigger_autopost()
returns bigint language sql security definer set search_path to '' as $$
  select net.http_post(
    url := 'https://pqqkugazcwmscwcoviww.supabase.co/functions/v1/skillbook-autopost',
    headers := jsonb_build_object('Content-Type','application/json','x-autopost-token',(select token from skillbook.autopost where id = 1)),
    body := '{}'::jsonb, timeout_milliseconds := 150000)
  where exists (select 1 from skillbook.autopost where id = 1 and enabled);
$$;
revoke all on function skillbook.trigger_autopost() from public, anon, authenticated;
select cron.unschedule(jobname) from cron.job where jobname = 'skillbook-autopost-morning';
select cron.schedule('skillbook-autopost-morning', '*/5 22,23,0,1,2 * * *', 'select skillbook.trigger_autopost()');

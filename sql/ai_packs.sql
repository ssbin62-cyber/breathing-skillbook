-- AI별 맞춤 스킬 묶음 (2026-12-09 솔빈 요청: "각각의 AI에게 맞는 스킬을 묶어서 주제마다 미리 분류하고 매주 업데이트")
--
-- 판단 방법 (두 단계로 나눠서, AI 서비스 기능이 바뀌면 표 한 줄만 고치면 되게 함)
--   ① 스킬마다 "일할 때 꼭 필요한 기능"(ai_needs)을 Haiku가 원본 SKILL.md를 읽고 고른다 (함수 skillbook-aifit, 3분마다 12개)
--      text 글·대화만 / files_in 올린 파일 읽기 / files_out 워드·엑셀·PPT·PDF 파일 만들기 / code_run 파이썬·스크립트 실행
--      image_gen 그림 생성 / web 웹 검색·페이지 읽기 / other_tools 다른 커넥터·API 키·외부 계정
--      local_dev 내 컴퓨터 폴더·터미널·git (코딩 도구 전용) / claude_feat Claude 전용 기능(아티팩트, Claude Code 하위 에이전트·훅 등)
--   ② AI 서비스마다 그 기능을 얼마나 하는지(ai_caps: 2 잘 됨, 1 일부·조건부, 0 안 됨)를 공식 도움말 근거로 적어 둔다
--   → 그 AI에서의 맞춤 정도 = 스킬에 필요한 기능들 중 가장 약한 칸 (하나라도 안 되면 그 AI에선 못 씀)
--
-- 묶음(ai_packs): 이번 주 주제별 순위(index_entries) + 스킬북 제작 스킬을 후보로,
--   AI마다 맞춤 정도 높은 순 → 스킬북 제작 먼저 → 외국 기준(kr_fit=no)은 뒤로 → 이번 주 순위 순으로 주제마다 5개.
--   cron skillbook-aipacks-daily (매일 04:20 KST, rebalance 뒤) — 월요일 첫 실행이 새 주 묶음을 만들고, 그 주 동안은 새 판정이 들어오면 매일 보충.
-- 모든 읽기·쓰기는 엣지함수가 한다. 표는 RLS 켜고 정책 없음.

alter table skillbook.skills add column if not exists ai_needs text[];
alter table skillbook.skills add column if not exists ai_why text;
alter table skillbook.skills add column if not exists ai_at timestamptz;

create table if not exists skillbook.ai_svcs (
  svc text primary key,            -- skillbook.ai_service()가 주는 값과 같게 (claude, chatgpt, gemini)
  name text not null,
  ord int not null,
  status text not null,            -- 스킬북 커넥터 연결 상태 (사장님께 보여 줄 한 줄)
  how text not null                -- 연결하는 곳
);
create table if not exists skillbook.ai_need (
  need text primary key, label text not null, ord int not null
);
create table if not exists skillbook.ai_caps (
  svc text not null references skillbook.ai_svcs(svc) on delete cascade,
  need text not null references skillbook.ai_need(need) on delete cascade,
  lvl smallint not null check (lvl between 0 and 2),
  note text not null,
  src text,
  checked date not null default current_date,
  primary key (svc, need)
);
create table if not exists skillbook.ai_packs (
  week date not null, svc text not null, topic text not null,
  ids bigint[] not null, lv smallint[] not null,
  made_at timestamptz not null default now(),
  primary key (week, svc, topic)
);

insert into skillbook.ai_svcs (svc, name, ord, status, how) values
 ('claude', 'Claude', 1, '연결 확인됨 (2026-12-06)', 'claude.ai 왼쪽 플러그인 → 추가 → 커스텀 커넥터 추가'),
 ('chatgpt', 'ChatGPT', 2, '아직 시험 전 · 설정 > 앱에서 개발자 모드를 켜야 연결돼요', 'ChatGPT 설정 → 앱(커넥터) → 고급 → 개발자 모드 → 만들기'),
 ('gemini', 'Gemini', 3, '아직 시험 전 · 구글 안내로는 지금 사용자 지정 앱이 미국 18세 이상만 돼요', 'Gemini 웹 → 앱 → 사용자 지정 앱 추가(MCP 서버 주소)')
on conflict (svc) do update set name = excluded.name, ord = excluded.ord, status = excluded.status, how = excluded.how;

insert into skillbook.ai_need (need, label, ord) values
 ('text', '글·대화만', 1), ('files_in', '올린 파일 읽기', 2), ('files_out', '워드·엑셀·PPT·PDF 파일 만들기', 3),
 ('code_run', '파이썬·스크립트 실행', 4), ('image_gen', '그림 생성', 5), ('web', '웹 검색', 6),
 ('other_tools', '다른 커넥터·API 키 필요', 7), ('local_dev', '내 컴퓨터 폴더·터미널(코딩 도구)', 8), ('claude_feat', 'Claude 전용 기능', 9)
on conflict (need) do update set label = excluded.label, ord = excluded.ord;

-- 근거: Claude 도움말(파일 만들기·코드 실행, 웹 검색, 커스텀 커넥터), OpenAI 도움말 12584461(개발자 모드·MCP), Google Gemini 도움말 17209137(사용자 지정 앱)
insert into skillbook.ai_caps (svc, need, lvl, note, src) values
 ('claude','text',2,'잘 돼요',null),
 ('claude','files_in',2,'PDF·엑셀·사진을 올려 읽어요',null),
 ('claude','files_out',2,'파일 만들기·코드 실행을 켜면 워드·엑셀·PPT·PDF를 바로 만들어 줘요','https://support.claude.com'),
 ('claude','code_run',2,'코드 실행(분석 도구)으로 파이썬을 돌려요','https://support.claude.com'),
 ('claude','image_gen',1,'도표·SVG·웹 그림은 되지만 사진 같은 그림 생성은 못 해요',null),
 ('claude','web',2,'웹 검색이 돼요',null),
 ('claude','other_tools',2,'커스텀 커넥터를 여러 개 함께 쓸 수 있어요','https://support.claude.com'),
 ('claude','local_dev',1,'Claude Code·데스크톱 앱에서만 돼요(웹 대화창은 안 됨)',null),
 ('claude','claude_feat',2,'Claude 기능 그대로 써요',null),
 ('chatgpt','text',2,'잘 돼요',null),
 ('chatgpt','files_in',2,'PDF·엑셀·사진을 올려 읽어요',null),
 ('chatgpt','files_out',2,'파이썬으로 엑셀·워드·PDF 파일을 만들어 줘요',null),
 ('chatgpt','code_run',2,'데이터 분석(파이썬)이 돼요',null),
 ('chatgpt','image_gen',2,'그림 생성이 돼요',null),
 ('chatgpt','web',2,'웹 검색이 돼요',null),
 ('chatgpt','other_tools',1,'개발자 모드에서 커넥터를 더 붙일 수 있지만 요금제에 따라 읽기만 돼요','https://help.openai.com/en/articles/12584461'),
 ('chatgpt','local_dev',1,'Codex에서만 돼요(대화창은 안 됨)',null),
 ('chatgpt','claude_feat',1,'Claude 전용 부분은 비슷한 기능으로 바꿔 써야 해요',null),
 ('gemini','text',2,'잘 돼요',null),
 ('gemini','files_in',2,'PDF·엑셀·사진을 올려 읽어요',null),
 ('gemini','files_out',1,'파일을 바로 주기보다 구글 문서·시트로 내보내요',null),
 ('gemini','code_run',1,'코드 실행이 되는 곳이 제한적이에요',null),
 ('gemini','image_gen',2,'그림 생성이 돼요',null),
 ('gemini','web',2,'구글 검색이 돼요',null),
 ('gemini','other_tools',1,'사용자 지정 앱(MCP)이 지금은 미국 18세 이상만 돼요','https://support.google.com/gemini/answer/17209137'),
 ('gemini','local_dev',1,'Gemini CLI에서만 돼요(대화창은 안 됨)',null),
 ('gemini','claude_feat',1,'Claude 전용 부분은 비슷한 기능으로 바꿔 써야 해요',null)
on conflict (svc, need) do update set lvl = excluded.lvl, note = excluded.note, src = excluded.src, checked = current_date;

-- 스킬 하나가 AI 하나에서 얼마나 맞는지 (2 잘 맞음, 1 일부만, 0 안 맞음, null 아직 모름)
create or replace function skillbook.ai_lvl(p_svc text, p_needs text[])
returns smallint language sql stable set search_path = '' as $$
  select case when p_needs is null or cardinality(p_needs) = 0 then null
    else coalesce((select min(c.lvl) from skillbook.ai_caps c where c.svc = p_svc and c.need = any(p_needs)), 2)::smallint end;
$$;
create or replace function skillbook.ai_lvls(p_needs text[])
returns jsonb language sql stable set search_path = '' as $$
  select case when p_needs is null then null
    else (select jsonb_object_agg(s.svc, skillbook.ai_lvl(s.svc, p_needs)) from skillbook.ai_svcs s) end;
$$;

-- 판정할 스킬: 이번 주 순위(세트 포함)·사장님 비서·내 스킬함·스킬북 제작. 아직 안 봤거나 60일 지난 것
create or replace function skillbook.aifit_next(p_n int)
returns table(id bigint, name text, ko text, topic text, repo text, path text, descr text, own boolean)
language sql stable security definer set search_path = '' as $$
  with cur as (select max(week) w from skillbook.index_entries),
  want as (
    select m.id from skillbook.index_entries e, cur
      cross join lateral unnest(coalesce(e.set_members, array[e.skill_id])) m(id)
      where e.week = cur.w and e.rank is not null
    union select unnest(ids) from skillbook.kr_bundles
    union select skill_id from skillbook.saved
    union select s.id from skillbook.skills s where s.own
  )
  select k.id, k.name, k.ko_summary, k.topic, k.origin_repo, k.origin_path, k.description, k.own
  from skillbook.skills k join (select distinct id from want) w on w.id = k.id
  where (k.ai_at is null or k.ai_at < now() - interval '60 days') and k.ko_summary is not null
    and k.visibility in ('public','link_only') and k.safety in ('pass','warn')
  order by k.own desc, (k.ai_at is null) desc, k.score desc nulls last, k.id
  limit greatest(1, least(p_n, 30))
$$;

create or replace function skillbook.trigger_aifit()
returns bigint language sql security definer set search_path = '' as $$
  select net.http_post(
    url := 'https://pqqkugazcwmscwcoviww.supabase.co/functions/v1/skillbook-aifit',
    headers := jsonb_build_object('Content-Type','application/json','x-krfit-token',(select token from skillbook.krfit_cfg where id = 1)),
    body := '{}'::jsonb, timeout_milliseconds := 150000)
  where exists (select 1 from skillbook.krfit_cfg where id = 1 and enabled)
    and exists (select 1 from skillbook.aifit_next(1));
$$;

-- 이번 주 AI별·주제별 묶음 만들기
create or replace function skillbook.make_ai_packs()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare wk date := date_trunc('week', now() at time zone 'Asia/Seoul')::date; cw date; n int;
begin
  select max(week) into cw from skillbook.index_entries;
  delete from skillbook.ai_packs where week = wk;
  insert into skillbook.ai_packs (week, svc, topic, ids, lv)
  with cand as (
    select e.topic, k.id, e.rank, false own, k.kr_fit, k.score, k.ai_needs
    from skillbook.index_entries e join skillbook.skills k on k.id = e.skill_id
    where e.week = cw and e.rank is not null
    union all
    select k.topic, k.id, null, true, 'kr', k.score, k.ai_needs
    from skillbook.skills k where k.own and k.visibility = 'public' and k.topic is not null
  ), f as (
    select s.svc, c.*, skillbook.ai_lvl(s.svc, c.ai_needs) lvl
    from cand c cross join skillbook.ai_svcs s
  ), r as (
    select f.*, row_number() over (partition by f.svc, f.topic
      order by f.lvl desc, f.own desc, (f.kr_fit = 'no') asc nulls first, f.rank asc nulls last, f.score desc nulls last, f.id) rk
    from f where f.lvl >= 1
  )
  select wk, svc, topic, array_agg(id order by rk), array_agg(lvl order by rk)
  from r where rk <= 5 group by svc, topic;
  get diagnostics n = row_count;
  delete from skillbook.ai_packs where week < wk - 56;
  return jsonb_build_object('week', wk, 'packs', n);
end $$;

-- 사이트·커넥터가 읽는 묶음 (p_svc 없으면 claude)
create or replace function public.skillbook_ai_packs(p_svc text)
returns jsonb language sql stable security definer set search_path = '' as $$
  with s as (select coalesce((select svc from skillbook.ai_svcs where svc = lower(coalesce(p_svc,''))), 'claude') svc),
  w as (select max(week) wk from skillbook.ai_packs),
  pw as (select max(week) wk from skillbook.ai_packs, w where week < w.wk)
  select jsonb_build_object(
    'week', (select wk from w), 'svc', (select svc from s),
    'svcs', (select jsonb_agg(jsonb_build_object('svc', a.svc, 'name', a.name, 'status', a.status, 'how', a.how) order by a.ord) from skillbook.ai_svcs a),
    'caps', (select jsonb_agg(jsonb_build_object('need', c.need, 'label', n.label, 'lvl', c.lvl, 'note', c.note, 'checked', c.checked) order by n.ord)
             from skillbook.ai_caps c join skillbook.ai_need n on n.need = c.need, s where c.svc = s.svc),
    'judged', (select count(*) from skillbook.skills where ai_needs is not null),
    'topics', coalesce((select jsonb_agg(jsonb_build_object('topic', p.topic, 'items',
        (select jsonb_agg(skillbook.card(k) || jsonb_build_object('lvl', p.lv[u.n], 'why', k.ai_why, 'needs', k.ai_needs,
            'new', (select wk from pw) is not null and not exists (select 1 from skillbook.ai_packs q, pw where q.week = pw.wk and q.svc = p.svc and q.topic = p.topic and k.id = any(q.ids)))
          order by u.n)
         from unnest(p.ids) with ordinality u(id, n) join skillbook.skills k on k.id = u.id))
      order by p.topic)
      from skillbook.ai_packs p, w, s where p.week = w.wk and p.svc = s.svc), '[]'::jsonb));
$$;

-- 스킬 카드에 AI별 맞춤 정도를 붙임 (사이트 모든 카드에서 보임)
create or replace function skillbook.card(k skillbook.skills)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', k.id, 'name', k.name, 'ko', k.ko_summary, 'topic', k.topic,
    'repo', case when k.own then '' else k.origin_repo end, 'path', case when k.own then '' else k.origin_path end,
    'stars', coalesce(k.stars,0), 'copies', coalesce(k.copies,1), 'useful', k.useful,
    'lic', coalesce(k.license,''), 'vis', k.visibility,
    'caution', case when k.review_verdict = 'caution' then k.review_reason end,
    'own', k.own, 'kr', case when k.own then 'kr' else k.kr_fit end, 'krw', k.kr_why,
    'ai', skillbook.ai_lvls(k.ai_needs));
$$;

alter table skillbook.ai_svcs enable row level security;
alter table skillbook.ai_need enable row level security;
alter table skillbook.ai_caps enable row level security;
alter table skillbook.ai_packs enable row level security;
revoke all on skillbook.ai_svcs, skillbook.ai_need, skillbook.ai_caps, skillbook.ai_packs from anon, authenticated;
revoke all on function skillbook.aifit_next(int), skillbook.trigger_aifit(), skillbook.make_ai_packs(), public.skillbook_ai_packs(text) from public, anon, authenticated;

-- 3분마다 판정 (skillbook-aifit 배포 뒤), 매일 04:20 KST 묶음 갱신
select cron.unschedule(jobname) from cron.job where jobname in ('skillbook-aifit-every-3min', 'skillbook-aipacks-daily');
select cron.schedule('skillbook-aifit-every-3min', '1-58/3 * * * *', 'select skillbook.trigger_aifit()');
select cron.schedule('skillbook-aipacks-daily', '20 19 * * *', 'select skillbook.make_ai_packs()');

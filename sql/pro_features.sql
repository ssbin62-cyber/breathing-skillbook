-- 브리딩 스킬북 프로 전용 기능 (2026-12-08 솔빈 결정: 이 순서로 셋 다)
-- ① 스킬북 제작 스킬: 원문은 이 저장소(공개)에 두지 않고 DB(own_files)에만 둔다. 커넥터로만 전한다.
-- ② 한국 맞춤 표시: 스킬마다 한국에서 그대로 쓰기 좋은지 AI가 기준대로 검사 (skillbook-krfit)
-- ③ 내 가게 정보: 한 번 적어 두면 커넥터가 스킬을 부를 때 함께 넘긴다
-- ④ 사장님 마감 달력: 세금·시즌 마감과 내가 넣은 마감을 날짜 전에 알림함으로 알려 준다
-- 모든 읽기·쓰기는 엣지함수(skillbook-me, skillbook-mcp, skillbook-public, skillbook-krfit)가 한다. 표는 RLS 켜고 정책 없음.

-- ① 스킬북 제작 스킬 ──────────────────────────────────────
alter table skillbook.skills add column if not exists own boolean not null default false;
create table if not exists skillbook.own_files (
  skill_id bigint not null references skillbook.skills(id) on delete cascade,
  path text not null default 'SKILL.md',
  body text not null,
  updated_at timestamptz not null default now(),
  primary key (skill_id, path)
);

-- ② 한국 맞춤 ─────────────────────────────────────────────
-- kr: 한국 서비스·제도를 직접 다룸(한국 전용) / ok: 한국에서 그대로 써도 됨 / no: 다른 나라 기준이라 한국에선 맞지 않음
alter table skillbook.skills add column if not exists kr_fit text check (kr_fit in ('kr','ok','no'));
alter table skillbook.skills add column if not exists kr_why text;
alter table skillbook.skills add column if not exists kr_at timestamptz;

create table if not exists skillbook.krfit_cfg (
  id int primary key default 1 check (id = 1),
  token text not null default replace(gen_random_uuid()::text, '-', ''),
  enabled boolean not null default true
);
insert into skillbook.krfit_cfg (id) values (1) on conflict do nothing;

-- 검사할 차례인 스킬: 이번 주 순위(세트 포함)·한국 업무 세트·누군가 담은 스킬 중 아직 안 본 것
create or replace function skillbook.krfit_next(p_n int)
returns table (id bigint, name text, ko text, topic text, repo text, path text, descr text)
language sql stable security definer set search_path to '' as $$
  with cur as (select max(week) w from skillbook.index_entries),
  want as (
    select m.id from skillbook.index_entries e, cur
      cross join lateral unnest(coalesce(e.set_members, array[e.skill_id])) m(id)
      where e.week = cur.w and e.rank is not null
    union select unnest(ids) from skillbook.kr_bundles
    union select skill_id from skillbook.saved
  )
  select k.id, k.name, k.ko_summary, k.topic, k.origin_repo, k.origin_path, k.description
  from skillbook.skills k join (select distinct id from want) w on w.id = k.id
  where k.kr_at is null and not k.own and k.ko_summary is not null
    and k.visibility in ('public','link_only') and k.safety in ('pass','warn')
  order by k.score desc nulls last, k.id
  limit greatest(1, least(p_n, 30))
$$;

create or replace function skillbook.trigger_krfit()
returns bigint language sql security definer set search_path to '' as $$
  select net.http_post(
    url := 'https://pqqkugazcwmscwcoviww.supabase.co/functions/v1/skillbook-krfit',
    headers := jsonb_build_object('Content-Type','application/json','x-krfit-token',(select token from skillbook.krfit_cfg where id = 1)),
    body := '{}'::jsonb, timeout_milliseconds := 150000)
  where exists (select 1 from skillbook.krfit_cfg where id = 1 and enabled);
$$;

-- 사이트·커넥터가 쓰는 스킬 카드에 제작·한국 맞춤 표시를 더한다
create or replace function skillbook.card(k skillbook.skills)
returns jsonb language sql stable set search_path to '' as $$
  select jsonb_build_object('id', k.id, 'name', k.name, 'ko', k.ko_summary, 'topic', k.topic,
    'repo', case when k.own then '' else k.origin_repo end, 'path', case when k.own then '' else k.origin_path end,
    'stars', coalesce(k.stars,0), 'copies', coalesce(k.copies,1), 'useful', k.useful,
    'lic', coalesce(k.license,''), 'vis', k.visibility,
    'caution', case when k.review_verdict = 'caution' then k.review_reason end,
    'own', k.own, 'kr', case when k.own then 'kr' else k.kr_fit end, 'krw', k.kr_why);
$$;

-- 하고 싶은 일로 찾기: 맞은 낱말 수가 같으면 스킬북 제작 → 한국 맞춤 → 순위 스킬 순으로
create or replace function public.skillbook_find(p_q text, p_limit integer default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $function$
declare
  toks text[];
  t text; s text; g int;
  concepts jsonb := '[]'::jsonb;
  seen int[] := '{}';
  res jsonb;
begin
  toks := regexp_split_to_array(lower(regexp_replace(coalesce(p_q,''), '[^[:alnum:]가-힣\s\-]', ' ', 'g')), '\s+');
  foreach t in array toks loop
    continue when t is null or t = '' or exists (select 1 from skillbook.search_stop where word = t);
    g := null;
    select grp into g from skillbook.search_syn
      where t = word or (char_length(word) >= 2 and t like word || '%')
      order by (t = word) desc, char_length(word) desc limit 1;
    if g is not null then
      if not g = any(seen) then
        seen := seen || g;
        concepts := concepts || jsonb_build_array(jsonb_build_object('label', t,
          'alts', (select jsonb_agg(word) from skillbook.search_syn where grp = g and not key_only)));
      end if;
      continue;
    end if;
    s := regexp_replace(t, '(에서|으로|이랑|하고|까지|부터|처럼|해줘|하기|하는|을|를|은|는|에|로|의|도|만|과|와|랑)$', '');
    if char_length(s) < 2 then s := t; end if;
    continue when char_length(s) < 2 or exists (select 1 from skillbook.search_stop where word = s);
    concepts := concepts || jsonb_build_array(jsonb_build_object('label', s, 'alts', jsonb_build_array(s)));
  end loop;

  if jsonb_array_length(concepts) = 0 then
    return jsonb_build_object('words', '[]'::jsonb, 'items', '[]'::jsonb);
  end if;
  concepts := (select jsonb_agg(c) from (select c from jsonb_array_elements(concepts) c limit 6) x);

  with cur as (select max(week) w from skillbook.index_entries),
  ranked as (
    select distinct m.id from skillbook.index_entries e, cur
    cross join lateral unnest(coalesce(e.set_members, array[e.skill_id])) m(id)
    where e.week = cur.w and e.rank is not null
  ),
  pool as (
    select k.id, k.score, k.own, (case when k.own then 2 when k.kr_fit = 'kr' then 1 when k.kr_fit = 'no' then -1 else 0 end) krs,
           lower(k.name || ' ' || k.ko_summary || ' ' || coalesce(k.topic,'')) core,
           lower(coalesce(array_to_string(d.who,' '),'') || ' ' || coalesce(array_to_string(d.prompts,' '),'')) more,
           (r.id is not null) is_ranked
    from skillbook.skills k
    left join skillbook.details d on d.skill_id = k.id and d.failed is null
    left join ranked r on r.id = k.id
    where k.ko_summary is not null and not coalesce(k.risky,false) and coalesce(k.review_verdict,'') <> 'block'
      and k.visibility in ('public','link_only') and k.dup_of is null and k.safety in ('pass','warn')
  ),
  scored as (
    select p.id, p.score, p.is_ranked, p.krs, m.matched, m.w
    from pool p cross join lateral (
      select coalesce(jsonb_agg(c->>'label') filter (where x.w > 0), '[]') matched, coalesce(sum(x.w),0) w
      from jsonb_array_elements(concepts) c
      cross join lateral (select case
        when exists (select 1 from jsonb_array_elements_text(c->'alts') a where p.core like '%' || lower(a) || '%') then 2
        when exists (select 1 from jsonb_array_elements_text(c->'alts') a where p.more like '%' || lower(a) || '%') then 1
        else 0 end w) x
    ) m
  ),
  top as (
    select id, score, is_ranked, krs, matched, jsonb_array_length(matched) hits, w from scored
    where w > 0
    order by jsonb_array_length(matched) desc, krs = 2 desc, w desc, krs desc, is_ranked desc, score desc nulls last, id
    limit least(greatest(coalesce(p_limit,30),1),300)
  )
  select jsonb_build_object(
    'words', (select jsonb_agg(c->>'label') from jsonb_array_elements(concepts) c),
    'items', coalesce((select jsonb_agg(skillbook.card(k) || jsonb_build_object('hits', x.hits, 'matched', x.matched, 'ranked', x.is_ranked)
                         order by x.hits desc, x.krs = 2 desc, x.w desc, x.krs desc, x.is_ranked desc, x.score desc nulls last, x.id)
                       from top x join skillbook.skills k on k.id = x.id), '[]'::jsonb))
  into res;
  return res;
end $function$;

-- 스킬북 제작 스킬 목록 (사이트 #own, 누구나 볼 수 있음. 원문은 없음)
create or replace function public.skillbook_own()
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(skillbook.card(k) || jsonb_build_object('who', d.who, 'prompts', d.prompts) order by k.id), '[]'::jsonb)
  from skillbook.skills k left join skillbook.details d on d.skill_id = k.id and d.failed is null
  where k.own and k.visibility = 'public'
$$;
revoke all on function public.skillbook_own() from public, anon, authenticated;

-- ③ 내 가게 정보 ───────────────────────────────────────────
create table if not exists skillbook.shop (
  user_id uuid primary key,
  name text,        -- 상호
  biz text,         -- 업종 (예: 분식집, 수학학원, 스마트스토어 의류)
  region text,      -- 지역 (예: 서울 마포구)
  items text,       -- 대표 상품·서비스와 가격
  customers text,   -- 주 손님
  tone text,        -- 말투 (예: 친근하게, 존댓말)
  extra text,       -- 그 밖에 AI가 알면 좋은 것 (영업시간, 대표색, 수신거부 080 번호 등)
  tax text check (tax in ('일반','간이','면세')),  -- 사업자 종류 (마감 달력이 맞춰 보여 줌)
  staff boolean not null default false,          -- 직원이 있음 (원천세·연말정산 마감)
  updated_at timestamptz not null default now()
);

-- ④ 사장님 마감 달력 ───────────────────────────────────────
create table if not exists skillbook.deadlines (
  id bigint generated always as identity primary key,
  day date not null,
  title text not null,
  about text,
  kind text not null check (kind in ('tax','season')),
  who text not null default 'all' check (who in ('all','vat','general','simple','free','staff')),
  skill_ids bigint[] not null default '{}',
  remind int not null default 7,   -- 며칠 전부터 알릴지
  unique (day, title)
);
create table if not exists skillbook.my_deadlines (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  day date not null,
  title text not null,
  note text,
  at timestamptz not null default now()
);
create index if not exists my_deadlines_user on skillbook.my_deadlines (user_id, day);
alter table skillbook.members add column if not exists cal_seen date not null default (now() at time zone 'Asia/Seoul')::date;

-- 내 달력: 앞으로 p_days일 안의 마감 (가게 정보의 사업자 종류·직원 여부에 맞춰 거름)
create or replace function skillbook.cal_for(p_uid uuid, p_days int default 120)
returns jsonb language sql stable security definer set search_path to '' as $$
  with today as (select (now() at time zone 'Asia/Seoul')::date d),
  sh as (select tax, staff from skillbook.shop where user_id = p_uid),
  pub as (
    select x.id, x.day, x.title, x.about, x.kind, x.remind, x.skill_ids, false mine
    from skillbook.deadlines x, today
    left join sh on true
    where x.day >= today.d and x.day <= today.d + p_days
      and (x.who = 'all'
        or (x.who = 'vat' and coalesce(sh.tax,'') <> '면세')
        or (x.who = 'general' and coalesce(sh.tax,'일반') = '일반')
        or (x.who = 'simple' and coalesce(sh.tax,'간이') = '간이')
        or (x.who = 'free' and coalesce(sh.tax,'면세') = '면세')
        or (x.who = 'staff' and coalesce(sh.staff, true)))
  ),
  mine as (
    select m.id, m.day, m.title, m.note about, 'mine'::text kind, 7 remind, '{}'::bigint[] skill_ids, true mine
    from skillbook.my_deadlines m, today where m.user_id = p_uid and m.day >= today.d and m.day <= today.d + p_days
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'day', a.day, 'title', a.title, 'about', a.about, 'kind', a.kind,
      'mine', a.mine, 'remind', a.remind, 'left', a.day - (select d from today), 'soon', a.day - a.remind <= (select d from today),
      'skills', (select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name, 'own', k.own) order by array_position(a.skill_ids, k.id)), '[]'::jsonb)
                 from skillbook.skills k where k.id = any(a.skill_ids)))
    order by a.day, a.mine, a.id), '[]'::jsonb)
  from (select * from pub union all select * from mine) a
$$;

-- 알림함 숫자: 알릴 때가 된 마감 중 마지막으로 달력을 본 뒤에 알림 기간이 시작된 것
create or replace function skillbook.cal_due(p_uid uuid)
returns int language sql stable security definer set search_path to '' as $$
  select count(*)::int from jsonb_array_elements(skillbook.cal_for(p_uid, 60)) e
  where (e->>'soon')::boolean
    and (e->>'day')::date - (e->>'remind')::int > (select cal_seen from skillbook.members where user_id = p_uid)
$$;

alter table skillbook.own_files enable row level security;
alter table skillbook.krfit_cfg enable row level security;
alter table skillbook.shop enable row level security;
alter table skillbook.deadlines enable row level security;
alter table skillbook.my_deadlines enable row level security;
revoke all on skillbook.own_files, skillbook.krfit_cfg, skillbook.shop, skillbook.deadlines, skillbook.my_deadlines from anon, authenticated;
revoke all on function skillbook.krfit_next(int), skillbook.trigger_krfit(), skillbook.cal_for(uuid,int), skillbook.cal_due(uuid) from public, anon, authenticated;

-- 매일 3분마다 한국 맞춤 검사 (skillbook-krfit 함수 배포 뒤 실행)
select cron.unschedule(jobname) from cron.job where jobname = 'skillbook-krfit-every-3min';
select cron.schedule('skillbook-krfit-every-3min', '2-59/3 * * * *', 'select skillbook.trigger_krfit()');

-- 스킬북 제작 스킬(지원사업 계획서·광고 문자·상세페이지·리뷰 답글 49198~49201, 알바 계약서와 급여 53023)은 skills(own=true)·details·own_files에
-- 직접 넣었다. 원문은 공개 저장소에 두지 않는다 (원본은 프로젝트 파일 skillbook/own-skills/).

-- 마감 달력 기본 일정 (2026-12 ~ 2028-01). 해마다 새 해 일정을 더 넣는다.
-- 세무 날짜: 주말·공휴일이면 다음 평일 (국세청 세무일정 기준, 2027 월력요항으로 확인)
insert into skillbook.deadlines (day,title,about,kind,who,skill_ids,remind) values
('2027-01-25','부가가치세 확정신고 (2026년 하반기분)','일반과세자는 7~12월분, 간이과세자는 2026년 1년치를 신고·납부해요. 홈택스나 손택스에서 할 수 있어요.','tax','vat','{12388,4973,4955}',14),
('2027-02-10','면세사업자 사업장현황신고','학원·병원·농산물 판매처럼 부가세가 면제되는 사업자는 2026년 수입 금액을 신고해요.','tax','free','{12388,4973,4955}',14),
('2027-03-10','근로소득 지급명세서 제출 (직원 연말정산)','직원이 있으면 2026년 연말정산 결과(근로소득 지급명세서)를 제출해요.','tax','staff','{12388,4973}',14),
('2027-04-26','부가가치세 예정고지 납부 (1기)','일반과세 개인사업자는 국세청이 보낸 고지서 금액을 내요. 고지서가 없으면 낼 게 없어요.','tax','general','{12388}',7),
('2027-05-31','종합소득세 신고·납부 (2026년 소득)','개인사업자는 2026년 1년 동안 번 돈을 신고해요. 성실신고확인 대상은 6월 30일까지예요.','tax','all','{12388,4973,4955}',21),
('2027-06-30','종합소득세 신고 (성실신고확인 대상)','매출이 업종별 기준보다 큰 성실신고확인 대상 사업자의 종합소득세 신고 마감이에요.','tax','all','{12388,4973}',14),
('2027-07-26','부가가치세 확정신고 (2027년 상반기분)','일반과세자는 1~6월분을 신고·납부해요. 간이과세자는 고지서를 받은 경우에만 내요. (7월 25일이 일요일이라 26일까지)','tax','vat','{12388,4973,4955}',14),
('2027-10-25','부가가치세 예정고지 납부 (2기)','일반과세 개인사업자는 고지서 금액을 내요.','tax','general','{12388}',7),
('2027-11-30','종합소득세 중간예납 납부','지난해 종합소득세를 낸 개인사업자는 고지서 금액을 내요.','tax','all','{12388}',7),
('2028-01-25','부가가치세 확정신고 (2027년 하반기분)','일반과세자는 7~12월분, 간이과세자는 2027년 1년치를 신고·납부해요.','tax','vat','{12388,4973,4955}',14),
('2026-12-10','12월 원천세 신고·납부','직원·알바에게 준 월급에서 뗀 세금(원천세)을 신고·납부해요. 반기 납부 승인을 받았다면 1월·7월에만 내요.','tax','staff','{12388}',5),
('2026-12-25','크리스마스','연말 예약·선물·케이크 안내를 미리 준비해요.','season','all','{49199,49200}',14),
('2026-12-31','연말·새해 인사','단골에게 한 해 감사 인사와 새해 첫 방문 혜택을 알리기 좋은 때예요.','season','all','{49199,49201}',10),
('2027-02-07','설날','설 연휴(2월 6~9일) 휴무 안내, 선물 세트, 명절 인사 문자를 2~3주 전부터 준비해요.','season','all','{49199,49200}',21),
('2027-02-14','밸런타인데이','디저트·선물 가게라면 상세페이지와 이벤트 문자를 미리 준비해요.','season','all','{49200,49199}',14),
('2027-03-02','새 학기 개학','학원·문구·교육 가게는 새 학기 모집·특강 안내를 2월 중순부터 해요.','season','all','{49199}',21),
('2027-03-14','화이트데이','선물·디저트 가게 이벤트 준비 때예요.','season','all','{49200,49199}',14),
('2027-05-05','어린이날','가정의 달 이벤트(어린이날·어버이날) 문자와 선물 상세페이지를 준비해요.','season','all','{49199,49200}',14),
('2027-05-08','어버이날','꽃·선물·외식 가게는 예약 안내 문자를 미리 보내요.','season','all','{49199,49200}',14),
('2027-09-15','추석','추석 연휴(9월 14~16일) 휴무 안내, 선물 세트, 명절 인사 문자를 2~3주 전부터 준비해요.','season','all','{49199,49200}',21),
('2027-11-11','빼빼로데이','과자·선물 가게 이벤트 준비 때예요.','season','all','{49200,49199}',14),
('2027-11-26','블랙프라이데이','온라인 판매라면 할인 상세페이지와 단골 문자를 준비해요.','season','all','{49200,49199}',14),
('2027-12-25','크리스마스','연말 예약·선물·케이크 안내를 미리 준비해요.','season','all','{49199,49200}',14)
on conflict do nothing;
-- 원천세: 직원이 있으면 매달 10일 (주말이면 다음 월요일, 10월은 한글날 대체공휴일 때문에 12일)
insert into skillbook.deadlines (day,title,about,kind,who,skill_ids,remind)
select (d::date) + case extract(isodow from d) when 6 then 2 when 7 then 1 else 0 end,
  to_char(d,'FMMM') || '월 원천세 신고·납부',
  '직원·알바에게 준 월급에서 뗀 세금(원천세)을 신고·납부해요. 반기 납부 승인을 받았다면 1월·7월에만 내요.', 'tax','staff','{12388}',5
from generate_series('2027-01-10'::date,'2027-12-10'::date,'1 month') d
on conflict do nothing;
update skillbook.deadlines set day='2027-10-12', about = about || ' (10월 11일이 한글날 대체공휴일이라 12일까지)'
where title='10월 원천세 신고·납부' and day <> '2027-10-12';

-- 2026-12-08: 창고 주제 목록에서 스킬북 제작 스킬을 맨 위에 (별 점수가 없어 맨 뒤에 묻혀 있었음)
create or replace function public.skillbook_warehouse(p_topic text default null, p_q text default null, p_limit integer default 100)
 returns jsonb language sql stable security definer set search_path to ''
as $function$
  select coalesce(jsonb_agg(skillbook.card(k) order by coalesce(k.own,false) desc, k.score desc nulls last, k.id), '[]')
  from (
    select * from skillbook.skills k
    where k.ko_summary is not null and not coalesce(k.risky,false) and coalesce(k.review_verdict,'') <> 'block'
      and k.visibility in ('public','link_only') and k.dup_of is null and k.safety in ('pass','warn')
      and (p_topic is null or k.topic = p_topic)
      and (p_q is null or length(trim(p_q)) < 1 or (k.name || ' ' || k.ko_summary || ' ' || coalesce(k.topic,'')) ilike '%' || trim(p_q) || '%')
    order by coalesce(k.own,false) desc, k.score desc nulls last, k.id
    limit least(greatest(coalesce(p_limit,100),1), 300)
  ) k;
$function$;

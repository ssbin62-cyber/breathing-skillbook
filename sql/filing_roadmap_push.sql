-- 브리딩 스킬북: 신고 완료 로드맵 + 폰·PC 마감 알림(웹 푸시)
-- 2026-12-08 솔빈 요청: "나에게 해당하는 업종을 수집하고 해당 기간에 묻지 않아도 알림을 보내 확인하도록",
-- "사용자가 확인을 하면 신고 방법과 사이트 등을 안내하고 신고 완료를 목표로 로드맵을 잡고 움직여",
-- 알림 방식은 폰·PC 알림(웹 푸시)로 결정.
-- Supabase SQL 편집기에서 한 번 실행. 여러 번 실행해도 안전.

-- ① 로드맵: 마감 종류별 단계 (사이트·AI 커넥터가 같이 씀)
create table if not exists skillbook.roadmaps (
  key text primary key,
  goal text not null,     -- 마지막 목표 (예: 부가세 신고·납부 완료)
  steps jsonb not null    -- [{t: 단계 이름, d: 하는 법, links: [{l: 이름, u: 주소}], skill: 스킬 번호}]
);
alter table skillbook.deadlines add column if not exists road text;

-- ② 회원별 진행: 끝낸 단계 번호(0부터)와 완료 시각
create table if not exists skillbook.road_progress (
  user_id uuid not null,
  deadline_id bigint not null,
  done int[] not null default '{}',
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (user_id, deadline_id)
);

-- ③ 웹 푸시 구독 (기기마다 1줄, 회원당 10개까지는 함수에서 막음)
create table if not exists skillbook.push_subs (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  ua text,
  fails int not null default 0,
  at timestamptz not null default now()
);
create index if not exists push_subs_user on skillbook.push_subs (user_id);
-- 같은 알림을 두 번 보내지 않게 (mark: d7·d3·d1·d0, 내 마감은 m7…)
create table if not exists skillbook.push_log (
  user_id uuid not null,
  deadline_id bigint not null,
  mark text not null,
  at timestamptz not null default now(),
  primary key (user_id, deadline_id, mark)
);
create table if not exists skillbook.push_cfg (
  id int primary key default 1 check (id = 1),
  token text not null default encode(extensions.gen_random_bytes(24), 'hex'),
  enabled boolean not null default true
);
-- 웹 푸시 열쇠(VAPID). 값은 이 파일에 쓰지 않고 따로 넣는다 (비밀 열쇠라 공개 저장소에 안 올림)
alter table skillbook.push_cfg add column if not exists vapid_pub text;
alter table skillbook.push_cfg add column if not exists vapid_priv text;
insert into skillbook.push_cfg (id) values (1) on conflict do nothing;

alter table skillbook.roadmaps enable row level security;
alter table skillbook.road_progress enable row level security;
alter table skillbook.push_subs enable row level security;
alter table skillbook.push_log enable row level security;
alter table skillbook.push_cfg enable row level security;
revoke all on skillbook.roadmaps, skillbook.road_progress, skillbook.push_subs, skillbook.push_log, skillbook.push_cfg from anon, authenticated;

-- ④ 로드맵 내용 (세무 단계는 국세청 안내 기준, 메뉴 이름은 바뀔 수 있음)
insert into skillbook.roadmaps (key, goal, steps) values
('vat_confirm', '부가세 신고·납부 완료', $j$[
 {"t":"내 신고 확인하기","d":"사업자 종류(일반·간이)와 신고 기간을 확인해요. 간이과세자는 1월에 1년치를 한 번에 신고해요. 매출이 4,800만 원 미만인 간이과세자는 낼 세금은 없어도 신고는 해야 해요.","skill":53178},
 {"t":"매출 자료 모으기","d":"홈택스에서 카드·현금영수증·전자세금계산서 매출을 조회하고, 배달앱·스마트스토어 사장님 사이트에서 '부가세 신고 자료'를 내려받아요. 카드매출과 겹치는 앱결제분은 빼요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"매입 자료 모으기","d":"사업용 카드·세금계산서·지출증빙 현금영수증으로 산 재료·임대료·소모품·장비를 모아요. 접대비, 개인 지출, 간이영수증만 받은 것은 빼요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"대략 세금 계산 + 절세 점검","d":"스킬북 세금 스킬로 대략 낼 세금과 받을 수 있는 공제(의제매입, 카드매출 공제 등)를 확인해요.","skill":53178},
 {"t":"홈택스에서 신고서 쓰기","d":"홈택스(또는 손택스 앱)에 간편인증으로 로그인 → 세금신고 → 부가가치세 신고 → 정기신고(확정) → 조회된 매출·매입 불러오기 → 빠진 매출 직접 넣기 → 공제 칸 확인.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"제출하고 접수증 저장","d":"제출 버튼을 누른 뒤 '신고서 접수증'이 나오는지 확인하고 저장해 둬요."},
 {"t":"세금 내기","d":"기한까지 홈택스 '납부·고지·환급'에서 계좌이체·카드로 내거나, 접수증의 가상계좌로 내요. 낼 세금이 0원이면 이 단계는 끝난 것으로 체크해요.","links":[{"l":"홈택스 납부","u":"https://www.hometax.go.kr"}]}
]$j$::jsonb),
('vat_prepay', '부가세 예정고지 납부 완료', $j$[
 {"t":"고지서 확인하기","d":"우편·모바일로 온 예정고지서나 홈택스 '조회·발급 → 고지내역'에서 낼 금액을 확인해요. 직전 기 세금의 절반쯤이에요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"사정이 어려우면 예정신고 검토","d":"이번 매출이 크게 줄었으면 고지서 대신 예정신고로 실제 금액만 낼 수 있는지 홈택스나 126에서 확인해요."},
 {"t":"세금 내기","d":"기한까지 홈택스 '납부·고지·환급'이나 고지서의 가상계좌로 내요.","links":[{"l":"홈택스 납부","u":"https://www.hometax.go.kr"}]}
]$j$::jsonb),
('free_report', '면세 사업장현황신고 완료', $j$[
 {"t":"대상인지 확인하기","d":"학원·병의원·농축수산물 판매처럼 면세사업자만 해요. 일반·간이과세자는 해당 없어요.","skill":53178},
 {"t":"수입금액 모으기","d":"카드·현금영수증·계산서·현금으로 받은 1년치 수입을 홈택스와 장부에서 모아요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"기본 경비 정리하기","d":"임차료, 인건비, 매입 계산서 합계 같은 기본 사항을 정리해요."},
 {"t":"홈택스에서 신고서 쓰기","d":"홈택스 → 세금신고 → 사업장현황신고에서 조회된 금액을 확인하고 빠진 수입을 넣어요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"제출하고 접수증 저장","d":"제출 뒤 접수증을 저장해요. 이 신고 자료가 5월 종합소득세의 바탕이 돼요."}
]$j$::jsonb),
('income_tax', '종합소득세 신고·납부 완료', $j$[
 {"t":"신고 안내 확인하기","d":"홈택스 '종합소득세 신고 도움 서비스'에서 내 신고 유형, 장부 의무, 모두채움 대상인지 확인해요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"수입·경비 자료 모으기","d":"1년치 매출과 경비(재료, 임대료, 인건비, 카드 사용액 등)를 모아요. 장부를 쓸지 경비율(추계)로 할지 스킬로 비교해요.","skill":53178},
 {"t":"절세 점검","d":"노란우산공제, 창업 감면, 중소기업 특별감면, 고용 공제, 부양가족·연금저축 공제를 빠짐없이 확인해요.","skill":53178},
 {"t":"홈택스에서 신고서 쓰기","d":"홈택스(또는 손택스) → 세금신고 → 종합소득세 신고. 모두채움 대상이면 내용만 확인하고 넘어가요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"제출하고 접수증 저장","d":"제출 뒤 접수증과 납부서를 확인해요."},
 {"t":"종합소득세 내기","d":"기한까지 홈택스 납부나 가상계좌로 내요. 1,000만 원이 넘으면 나눠 낼(분납) 수 있어요.","links":[{"l":"홈택스 납부","u":"https://www.hometax.go.kr"}]},
 {"t":"지방소득세 신고·내기","d":"홈택스 제출 뒤 위택스로 이어지는 화면에서 지방소득세(종합소득세의 10%쯤)를 신고하고 내요.","links":[{"l":"위택스","u":"https://www.wetax.go.kr"}]}
]$j$::jsonb),
('income_mid', '종합소득세 중간예납 납부 완료', $j$[
 {"t":"고지서 확인하기","d":"11월에 오는 중간예납 고지서나 홈택스 고지내역에서 금액을 확인해요. 지난해 세금의 절반쯤이에요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"올해 매출이 크게 줄었으면 추계신고 검토","d":"올해 상반기 실적이 지난해의 30%에 못 미치면 실제 실적으로 신고해 줄일 수 있는지 확인해요."},
 {"t":"세금 내기","d":"기한까지 홈택스 납부나 고지서 가상계좌로 내요.","links":[{"l":"홈택스 납부","u":"https://www.hometax.go.kr"}]}
]$j$::jsonb),
('withhold', '원천세 신고·납부 완료', $j$[
 {"t":"지난달 준 급여 정리하기","d":"직원·알바에게 지난달 준 급여와 뗀 소득세를 정리해요. 스킬북 급여 스킬로 계산할 수 있어요.","skill":53023},
 {"t":"홈택스에서 원천세 신고서 쓰기","d":"홈택스 → 세금신고 → 원천세 신고. 반기납부 승인을 받은 사장님은 1월·7월에만 해요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"제출하고 원천세 내기","d":"제출 뒤 홈택스 납부나 가상계좌로 내요. 뗀 세금이 없으면 신고만 해요.","links":[{"l":"홈택스 납부","u":"https://www.hometax.go.kr"}]},
 {"t":"지방소득세(특별징수) 내기","d":"위택스에서 원천세의 10%를 신고하고 내요.","links":[{"l":"위택스","u":"https://www.wetax.go.kr"}]},
 {"t":"지급명세서 대상 확인","d":"일용직·알바에게 준 돈이 있으면 지급명세서를 내야 하는지 홈택스 '지급명세서 제출'에서 확인해요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]}
]$j$::jsonb),
('paystmt', '연말정산·지급명세서 제출 완료', $j$[
 {"t":"직원 공제 자료 받기","d":"직원에게 홈택스 연말정산 간소화 자료와 부양가족 정보를 받아요.","skill":53023},
 {"t":"연말정산 계산하기","d":"홈택스 '편리한 연말정산'이나 세무사로 직원별 환급·추가 납부액을 계산해요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"근로소득 지급명세서 제출","d":"홈택스 → 지급명세서 제출에서 제출하고 접수증을 저장해요.","links":[{"l":"홈택스","u":"https://www.hometax.go.kr"}]},
 {"t":"환급·추가 납부 반영","d":"계산된 금액을 이번 달 급여와 원천세 신고에 반영해요.","skill":53023}
]$j$::jsonb),
('season', '대목 홍보 준비 완료', $j$[
 {"t":"무엇을 팔지 정하기","d":"이번 대목에 밀 메뉴·상품, 할인·선물 구성을 정해요."},
 {"t":"광고 문자·소식 글 만들기","d":"스킬북 광고 문자 스킬로 단골에게 보낼 문자를 만들어요.","skill":49199},
 {"t":"상세페이지·안내 고치기","d":"온라인 판매라면 대목 문구로 상세페이지를 손봐요.","skill":49200},
 {"t":"보내고 올리기","d":"문자를 보내고, 네이버 플레이스·인스타·스마트스토어에 올려요."}
]$j$::jsonb)
on conflict (key) do update set goal = excluded.goal, steps = excluded.steps;

update skillbook.deadlines set road = case
  when title like '부가가치세 확정신고%' then 'vat_confirm'
  when title like '부가가치세 예정고지%' then 'vat_prepay'
  when title like '면세사업자%' then 'free_report'
  when title like '종합소득세 중간예납%' then 'income_mid'
  when title like '종합소득세 신고%' then 'income_tax'
  when title like '%원천세%' then 'withhold'
  when title like '근로소득 지급명세서%' then 'paystmt'
  when kind = 'season' then 'season'
  else road end;

-- ⑤ 내 달력에 로드맵 진행을 더함 (road, done, total, finished)
create or replace function skillbook.cal_for(p_uid uuid, p_days int default 120)
returns jsonb language sql stable security definer set search_path to '' as $$
  with today as (select (now() at time zone 'Asia/Seoul')::date d),
  sh as (select tax, staff from skillbook.shop where user_id = p_uid),
  pub as (
    select x.id, x.day, x.title, x.about, x.kind, x.remind, x.skill_ids, false mine, x.road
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
    select m.id, m.day, m.title, m.note about, 'mine'::text kind, 7 remind, '{}'::bigint[] skill_ids, true mine, null::text road
    from skillbook.my_deadlines m, today where m.user_id = p_uid and m.day >= today.d and m.day <= today.d + p_days
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'day', a.day, 'title', a.title, 'about', a.about, 'kind', a.kind,
      'mine', a.mine, 'remind', a.remind, 'left', a.day - (select d from today), 'soon', a.day - a.remind <= (select d from today),
      'road', a.road, 'total', coalesce(jsonb_array_length(r.steps), 0),
      'done', coalesce(cardinality(p.done), 0), 'finished', p.finished_at is not null,
      'skills', (select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name, 'own', k.own) order by array_position(a.skill_ids, k.id)), '[]'::jsonb)
                 from skillbook.skills k where k.id = any(a.skill_ids)))
    order by a.day, a.mine, a.id), '[]'::jsonb)
  from (select * from pub union all select * from mine) a
  left join skillbook.roadmaps r on r.key = a.road
  left join skillbook.road_progress p on p.user_id = p_uid and p.deadline_id = a.id and not a.mine
$$;

-- 알림함 숫자: 끝낸 마감은 빼고 센다
create or replace function skillbook.cal_due(p_uid uuid)
returns int language sql stable security definer set search_path to '' as $$
  select count(*)::int from jsonb_array_elements(skillbook.cal_for(p_uid, 60)) e
  where (e->>'soon')::boolean and not (e->>'finished')::boolean
    and (e->>'day')::date - (e->>'remind')::int > (select cal_seen from skillbook.members where user_id = p_uid)
$$;
revoke all on function skillbook.cal_for(uuid,int), skillbook.cal_due(uuid) from public, anon, authenticated;

-- ⑥ 매일 아침 10시(한국)에 폰·PC 알림 보내기
create or replace function skillbook.trigger_push()
returns bigint language sql security definer set search_path to '' as $$
  select net.http_post(
    url := 'https://pqqkugazcwmscwcoviww.supabase.co/functions/v1/skillbook-push',
    headers := jsonb_build_object('Content-Type','application/json','x-push-token',(select token from skillbook.push_cfg where id = 1)),
    body := '{}'::jsonb, timeout_milliseconds := 120000)
  where exists (select 1 from skillbook.push_cfg where id = 1 and enabled);
$$;
revoke all on function skillbook.trigger_push() from public, anon, authenticated;
select cron.unschedule(jobname) from cron.job where jobname = 'skillbook-push-daily';
select cron.schedule('skillbook-push-daily', '0 1 * * *', 'select skillbook.trigger_push()');

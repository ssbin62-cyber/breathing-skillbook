-- 찾는 스킬이 없을 때 회원이 남긴 요청과 그 결과 (엣지함수 skillbook-request만 읽고 씀)
create table if not exists skillbook.skill_requests (
  id bigserial primary key,
  at timestamptz not null default now(),
  user_id uuid not null,
  via text not null default 'site',          -- site | connector
  q text not null,                            -- 사용자가 적은 문장
  queries text[] not null default '{}',       -- AI가 만든 GitHub 검색어
  found int not null default 0,               -- GitHub에서 찾은 SKILL.md 수
  added int not null default 0,               -- 검사를 통과해 새로 들어간 스킬 수
  held int not null default 0,                -- 1차 검사에 걸려 숨겨 둔 새 스킬 수
  result_ids bigint[] not null default '{}',  -- 이번에 찾은 스킬 번호
  refused boolean not null default false,     -- 안전 기준에 맞지 않아 거절
  error text,
  done_at timestamptz
);
create index if not exists skill_requests_user_at on skillbook.skill_requests (user_id, at desc);
create index if not exists skill_requests_at on skillbook.skill_requests (at desc);
alter table skillbook.skill_requests enable row level security;  -- 정책 없음: 함수만 접근

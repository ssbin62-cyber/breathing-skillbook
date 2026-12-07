-- 카카오 연결 해제 웹훅 기록 (2026-12-07)
-- 카카오에서 회원이 스킬북 연결을 끊거나 카카오 계정을 탈퇴하면 엣지함수 kakao-unlink가 불리고,
-- 처리 결과를 여기 남긴다. 회원 정보는 남기지 않고 카카오 회원번호와 처리 결과만 남긴다.
create table if not exists skillbook.kakao_unlinks (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  kakao_id text,
  reason text,
  action text not null   -- identity_removed | member_deleted | not_found | bad_key | no_key_set | bad_request | error
);
alter table skillbook.kakao_unlinks enable row level security;  -- 정책 없음: 함수(서비스 연결)만 접근

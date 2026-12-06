-- 브리딩 스킬북 커뮤니티: 스킬 사용법·아이디어·질문 글, 댓글, 좋아요, 신고
-- 읽기는 누구나, 쓰기는 로그인한 회원만. 모든 읽기·쓰기는 엣지함수 skillbook-community가 대신 한다(RLS 켜고 정책 없음).
alter table skillbook.members add column if not exists nick text;

create table if not exists skillbook.posts (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  kind text not null default 'tip' check (kind in ('tip','idea','question')),
  skill_id bigint references skillbook.skills(id) on delete set null,
  title text not null check (char_length(title) between 2 and 80),
  body text not null check (char_length(body) between 5 and 3000),
  created_at timestamptz not null default now(),
  edited_at timestamptz,
  hidden boolean not null default false,
  hidden_why text
);
create index if not exists posts_new on skillbook.posts (created_at desc) where not hidden;
create index if not exists posts_skill on skillbook.posts (skill_id, created_at desc) where not hidden;
create index if not exists posts_user on skillbook.posts (user_id, created_at desc);

create table if not exists skillbook.comments (
  id bigint generated always as identity primary key,
  post_id bigint not null references skillbook.posts(id) on delete cascade,
  user_id uuid not null,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now(),
  hidden boolean not null default false
);
create index if not exists comments_post on skillbook.comments (post_id, created_at);
create index if not exists comments_user on skillbook.comments (user_id, created_at desc);

create table if not exists skillbook.post_likes (
  post_id bigint not null references skillbook.posts(id) on delete cascade,
  user_id uuid not null,
  at timestamptz not null default now(),
  primary key (post_id, user_id)
);

create table if not exists skillbook.reports (
  kind text not null check (kind in ('post','comment')),
  target_id bigint not null,
  user_id uuid not null,
  at timestamptz not null default now(),
  primary key (kind, target_id, user_id)
);

alter table skillbook.posts enable row level security;
alter table skillbook.comments enable row level security;
alter table skillbook.post_likes enable row level security;
alter table skillbook.reports enable row level security;
revoke all on skillbook.posts, skillbook.comments, skillbook.post_likes, skillbook.reports from anon, authenticated;

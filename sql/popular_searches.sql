-- 이번 주 인기 검색어 (2026-12-13)
-- skillbook.events(kind=search)에서 최근 p_days일 검색어를 모아, 찾은 사람 수(방문자 기준) 순으로 돌려준다.
-- 거르는 것: 관리자 기록, 결과 0개 검색, 1글자·30자 넘는 말, 메일·주소·4자리 넘는 숫자(전화번호 등),
--           덜 친 자모(ㅂㄹ), 욕설·성인 낱말, 두 사람 미만이 찾은 말, 더 긴 인기 검색어의 앞부분(덜 친 말).
-- 엣지함수 skillbook-public ?fn=popular 가 부른다. 검색어 원문은 사이트에 보여 줄 말만 나간다.
create or replace function public.skillbook_popular(p_days integer default 7, p_limit integer default 10)
 returns jsonb language sql stable security definer set search_path to ''
as $f$
with
adm as (select user_id from skillbook.members where is_admin),
advid as (select distinct e.vid from skillbook.events e where e.vid is not null and e.user_id in (select user_id from adm)),
ev as (
  select lower(regexp_replace(btrim(e.v), '\s+', ' ', 'g')) q, coalesce(e.vid, e.user_id::text) who
  from skillbook.events e
  where e.kind = 'search' and e.at > now() - make_interval(days => least(greatest(p_days, 1), 31))
    and coalesce(e.n, 0) > 0
    and (e.user_id is null or e.user_id not in (select user_id from adm))
    and (e.vid is null or e.vid not in (select vid from advid))),
ok as (
  select q, who from ev
  where who is not null
    and char_length(q) between 2 and 30
    and q ~ '[가-힣a-z]'
    and q !~ '@|https?:|www\.|\.(com|kr|net)|\d{4,}|[ㄱ-ㅎㅏ-ㅣ]'
    and q !~ '(시발|씨발|씨빨|병신|개새|좆|섹스|야동|성인|fuck|sex|porn)'),
agg as (select q, count(distinct who) u, count(*) n from ok group by q having count(distinct who) >= 2),
top as (
  select a.* from agg a
  where not exists (select 1 from agg b where b.q <> a.q and starts_with(b.q, a.q) and b.u >= a.u)
  order by a.u desc, a.n desc, a.q limit least(greatest(p_limit, 1), 20))
select jsonb_build_object('days', p_days,
  'items', coalesce((select jsonb_agg(jsonb_build_object('q', q, 'u', u) order by u desc, n desc, q) from top), '[]'::jsonb))
$f$;
revoke all on function public.skillbook_popular(integer, integer) from public, anon, authenticated;

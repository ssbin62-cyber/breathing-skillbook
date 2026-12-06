-- 순위 밖 창고 스킬을 주소(#k-번호)로 바로 열 수 있게, 상세 응답에 스킬 카드를 함께 실어 보낸다.
-- 기존 응답 내용은 그대로 두고 'card' 항목만 덧붙인다.
create or replace function public.skillbook_detail(p_id bigint, p_limit integer default 3)
returns jsonb language sql stable security definer set search_path to '' as $function$
  with cur as (select max(week) w from skillbook.index_entries),
  rk as (
    select min(e.rank) r from skillbook.index_entries e, cur
    where e.week = cur.w and e.rank is not null and (e.skill_id = p_id or p_id = any(e.set_members))
  ),
  det as (
    select jsonb_build_object('state', 'open', 'rank', (select r from rk), 'who', d.who, 'examples', d.examples,
             'prompts', d.prompts, 'steps', d.steps, 'warn', d.warn, 'compare', d.compare) j
    from skillbook.details d where d.skill_id = p_id and d.failed is null
  ),
  crd as (
    select skillbook.card(k) c from skillbook.skills k
    where k.id = p_id and k.ko_summary is not null and not coalesce(k.risky,false) and coalesce(k.review_verdict,'') <> 'block'
      and k.visibility in ('public','link_only') and k.dup_of is null and k.safety in ('pass','warn')
  )
  select (case
    when (select r from rk) is null then
      case when coalesce(p_limit,3) >= 10 then
        coalesce((select j from det), jsonb_build_object('state', 'not_ranked', 'can_write', skillbook.detail_writable(p_id)))
      else jsonb_build_object('state', 'not_ranked', 'members', true) end
    when (select r from rk) > least(greatest(coalesce(p_limit,3),3),10) then jsonb_build_object('state', 'locked', 'rank', (select r from rk))
    else coalesce((select j from det), jsonb_build_object('state', 'writing', 'rank', (select r from rk)))
  end) || jsonb_build_object('card', (select c from crd));
$function$;

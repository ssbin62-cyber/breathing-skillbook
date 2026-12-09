-- 2026-12-08 솔빈: 세금 알림 설명 보강 + 나중에 업종을 더 넣거나 고칠 수 있는 카드
-- 한 사람이 사업을 여러 개(예: 음식점 일반과세 + 학원 면세) 할 수 있게 shop.bizs 목록을 둔다.
-- shop.biz·shop.tax는 첫 번째 사업과 같게 유지해 예전 화면·커넥터도 그대로 돈다.

alter table skillbook.shop add column if not exists bizs jsonb not null default '[]'::jsonb;

update skillbook.shop set bizs = jsonb_build_array(jsonb_build_object('biz', coalesce(biz, ''), 'tax', tax))
where bizs = '[]'::jsonb and (biz is not null or tax is not null);

-- 마감 고르기: 넣은 사업들의 사업자 종류를 모두 합쳐서 해당 마감을 보여 준다. 아무것도 없으면 전부 보여 줌(예전과 같음)
create or replace function skillbook.cal_for(p_uid uuid, p_days integer default 120)
returns jsonb language sql stable security definer set search_path to '' as $function$
  with today as (select (now() at time zone 'Asia/Seoul')::date d),
  sh as (
    select s.staff,
      array(select distinct t from (
        select e->>'tax' t from jsonb_array_elements(coalesce(s.bizs, '[]'::jsonb)) e
        union all select s.tax) z where t in ('일반','간이','면세')) taxes
    from skillbook.shop s where s.user_id = p_uid),
  pub as (
    select x.id, x.day, x.title, x.about, x.kind, x.remind, x.skill_ids, false mine, x.road
    from skillbook.deadlines x, today
    left join sh on true
    where x.day >= today.d and x.day <= today.d + p_days
      and (x.who = 'all'
        or (x.who = 'vat' and (coalesce(cardinality(sh.taxes), 0) = 0 or exists (select 1 from unnest(sh.taxes) t where t <> '면세')))
        or (x.who = 'general' and (coalesce(cardinality(sh.taxes), 0) = 0 or '일반' = any(sh.taxes)))
        or (x.who = 'simple' and (coalesce(cardinality(sh.taxes), 0) = 0 or '간이' = any(sh.taxes)))
        or (x.who = 'free' and (coalesce(cardinality(sh.taxes), 0) = 0 or '면세' = any(sh.taxes)))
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
$function$;

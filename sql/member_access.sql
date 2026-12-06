-- 회원이 지금 유료 기능(AI 커넥터 등)을 쓸 수 있는지. 커넥터는 도구를 부를 때마다 이걸 다시 확인한다.
-- 관리자만 기한 없이 통과. 일반 회원은 체험 기간 안이거나, 결제 기한(paid_until)이 있고 아직 안 지났어야 한다.
CREATE OR REPLACE FUNCTION skillbook.connector_ok(p_user uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $f$
  select skillbook.is_admin(p_user) or exists (
    select 1 from skillbook.members m where m.user_id = p_user and (
      (m.status = 'trial' and m.trial_end > now())
      or (m.status = 'active' and m.plan = 'pro' and m.paid_until is not null and m.paid_until >= now())
    ));
$f$;

CREATE OR REPLACE FUNCTION skillbook.member_limit(p_user uuid)
 RETURNS integer LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $f$
  select case when skillbook.is_admin(p_user) then 10 else coalesce((
    select case when m.plan = 'lite' then 3 else 10 end
    from skillbook.members m
    where m.user_id = p_user
      and ((m.status = 'trial' and m.trial_end > now()) or (m.status = 'active' and m.paid_until is not null and m.paid_until >= now()))
  ), 3) end;
$f$;

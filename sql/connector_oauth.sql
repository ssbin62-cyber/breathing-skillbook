-- AI 커넥터 로그인(OAuth) 연결 관리. 엣지함수 skillbook-mcp만 부른다 (postgres 권한).
-- 규칙: 스킬북 아이디 하나는 AI 서비스(Claude, ChatGPT, Gemini …)마다 연결 1개.
--   서로 다른 서비스는 동시에 연결해도 된다.
--   같은 서비스에 새로 연결하면(다른 계정이든 같은 계정이든) 그 서비스의 이전 연결은 바로 끊긴다.
-- 연결 = Supabase OAuth 서버가 만든 세션(auth.sessions.oauth_client_id 있음).

-- OAuth 클라이언트가 어느 AI 서비스인지: 돌아갈 주소(redirect_uri)의 도메인으로 판단
CREATE OR REPLACE FUNCTION skillbook.ai_service(p_client uuid)
 RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $f$
  with c as (
    select lower(coalesce(substring(c.redirect_uris from '://([^/:,\s]+)'), '')) host, lower(coalesce(c.client_name, '')) nm
    from auth.oauth_clients c where c.id = p_client)
  select case
    when host ~ '(^|\.)(claude\.ai|claude\.com|anthropic\.com)$' then 'claude'
    when host ~ '(^|\.)(chatgpt\.com|openai\.com)$' then 'chatgpt'
    when host ~ '(^|\.)(gemini\.google\.com|google\.com|googleusercontent\.com)$' then 'gemini'
    when host in ('localhost', '127.0.0.1', '[::1]', '') then 'app:' || coalesce(nullif(split_part(nm, ' ', 1), ''), 'local')
    else host end
  from c;
$f$;

CREATE OR REPLACE FUNCTION skillbook.ai_service_name(p_svc text, p_client uuid)
 RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $f$
  select case p_svc when 'claude' then 'Claude' when 'chatgpt' then 'ChatGPT' when 'gemini' then 'Gemini'
    else coalesce((select nullif(c.client_name, '') from auth.oauth_clients c where c.id = p_client), p_svc) end;
$f$;

-- 커넥터 요청마다: 이 연결이 아직 살아 있는지, 같은 서비스의 이전 연결 정리, 요금제 확인
CREATE OR REPLACE FUNCTION skillbook.connector_gate(p_user uuid, p_sid uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $f$
declare s record; svc text; newest uuid;
begin
  select id, oauth_client_id, created_at into s from auth.sessions
   where id = p_sid and user_id = p_user and oauth_client_id is not null;
  if not found then return jsonb_build_object('ok', false, 'why', 'gone'); end if;
  svc := skillbook.ai_service(s.oauth_client_id);
  select x.id into newest from auth.sessions x
   where x.user_id = p_user and x.oauth_client_id is not null and skillbook.ai_service(x.oauth_client_id) = svc
   order by x.created_at desc, x.id desc limit 1;
  if newest is distinct from p_sid then
    delete from auth.sessions where id = p_sid;
    return jsonb_build_object('ok', false, 'why', 'replaced', 'svc', skillbook.ai_service_name(svc, s.oauth_client_id));
  end if;
  delete from auth.sessions x where x.user_id = p_user and x.oauth_client_id is not null and x.id <> p_sid
    and skillbook.ai_service(x.oauth_client_id) = svc;
  return jsonb_build_object('ok', true, 'plan', skillbook.connector_ok(p_user), 'lim', skillbook.member_limit(p_user),
    'svc', skillbook.ai_service_name(svc, s.oauth_client_id));
end $f$;

-- 내 정보 화면: 서비스마다 지금 살아 있는(가장 최근) 연결
CREATE OR REPLACE FUNCTION skillbook.connector_list(p_user uuid)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $f$
  select coalesce(jsonb_agg(jsonb_build_object('svc', t.svc, 'name', skillbook.ai_service_name(t.svc, t.oauth_client_id),
    'since', t.created_at, 'last', coalesce(t.refreshed_at::timestamptz, t.updated_at, t.created_at)) order by t.created_at), '[]'::jsonb)
  from (
    select distinct on (svc) x.*, skillbook.ai_service(x.oauth_client_id) svc
    from auth.sessions x where x.user_id = p_user and x.oauth_client_id is not null
    order by svc, x.created_at desc, x.id desc) t;
$f$;

-- 연결 끊기 (p_svc 없으면 전부)
CREATE OR REPLACE FUNCTION skillbook.connector_cut(p_user uuid, p_svc text)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $f$
declare n integer;
begin
  delete from auth.sessions x where x.user_id = p_user and x.oauth_client_id is not null
    and (p_svc is null or skillbook.ai_service(x.oauth_client_id) = p_svc);
  get diagnostics n = row_count;
  return n;
end $f$;

REVOKE ALL ON FUNCTION skillbook.ai_service(uuid), skillbook.ai_service_name(text, uuid), skillbook.connector_gate(uuid, uuid),
  skillbook.connector_list(uuid), skillbook.connector_cut(uuid, text) FROM PUBLIC, anon, authenticated;

-- 예전 '주소에 열쇠' 방식(skillbook.connector_keys)은 커넥터가 더 이상 읽지 않는다 → 받은 주소는 모두 무효.

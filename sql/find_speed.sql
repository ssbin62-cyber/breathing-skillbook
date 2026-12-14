-- 찾기 속도 줄이기 (2026-12-14)
-- 전에는 검색할 때마다 스킬 7만 8천 개의 글을 소문자로 바꾸고 이어 붙인 뒤, 낱말마다 하나씩 비교해서 5~11초 걸렸다.
-- 이제는 ① 비교할 글을 미리 만들어 두고(find_core·find_more, 저절로 바뀌는 칸) ② 낱말 전체를 한 번에 거르는
-- 정규식 + 글자 조각(trigram) 색인으로 후보만 먼저 뽑은 뒤, ③ 후보에만 점수를 매긴다. 결과 순서는 전과 같다.
create extension if not exists pg_trgm with schema extensions;
alter table skillbook.skills add column if not exists find_core text
  generated always as (lower(name || ' ' || coalesce(ko_summary,'') || ' ' || coalesce(topic,''))) stored;
create index if not exists skills_find_core_trgm on skillbook.skills using gin (find_core extensions.gin_trgm_ops)
  where ko_summary is not null and dup_of is null;
create or replace function skillbook.find_more_txt(who text[], prompts text[]) returns text language sql immutable set search_path to '' as $$
  select lower(coalesce(array_to_string(who,' '),'') || ' ' || coalesce(array_to_string(prompts,' '),'')) $$;
alter table skillbook.details add column if not exists find_more text
  generated always as (skillbook.find_more_txt(who, prompts)) stored;
create index if not exists details_find_more_trgm on skillbook.details using gin (find_more extensions.gin_trgm_ops) where failed is null;

create or replace function public.skillbook_find(p_q text, p_limit integer default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $function$
declare
  toks text[];
  t text; s text; g int;
  concepts jsonb := '[]'::jsonb;
  seen int[] := '{}';
  rx text;
  labs text[]; rxs text[];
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
          'alts', (select jsonb_agg(lower(word)) from skillbook.search_syn where grp = g and not key_only)));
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
  -- 모든 낱말(비슷한 말 포함)을 한 정규식으로: 후보 거르기용
  select string_agg(distinct regexp_replace(a, '([.^$*+?()\[\]{}|\\])', '\\\1', 'g'), '|') into rx
    from jsonb_array_elements(concepts) c cross join lateral jsonb_array_elements_text(c->'alts') a where a <> '';
  -- 낱말 묶음마다 정규식 하나 (점수 매기기용, 순서 유지)
  select array_agg(c->>'label' order by o), array_agg(r order by o) into labs, rxs
    from jsonb_array_elements(concepts) with ordinality e(c, o)
    cross join lateral (select string_agg(regexp_replace(a, '([.^$*+?()\[\]{}|\\])', '\\\1', 'g'), '|') r
                        from jsonb_array_elements_text(c->'alts') a where a <> '') z;

  with cur as (select max(week) w from skillbook.index_entries),
  ranked as (
    select distinct m.id from skillbook.index_entries e, cur
    cross join lateral unnest(coalesce(e.set_members, array[e.skill_id])) m(id)
    where e.week = cur.w and e.rank is not null
  ),
  cand as (
    select k.id from skillbook.skills k where k.ko_summary is not null and k.dup_of is null and k.find_core ~ rx
    union
    select d.skill_id from skillbook.details d where d.failed is null and d.find_more ~ rx
  ),
  pool as (
    select k.id, k.score, k.own, (case when k.own then 2 when k.kr_fit = 'kr' then 1 when k.kr_fit = 'no' then -1 else 0 end) krs,
           k.find_core core, coalesce(d.find_more,'') more, (r.id is not null) is_ranked
    from cand
    join skillbook.skills k on k.id = cand.id
    left join skillbook.details d on d.skill_id = k.id and d.failed is null
    left join ranked r on r.id = k.id
    where k.ko_summary is not null and not coalesce(k.risky,false) and coalesce(k.review_verdict,'') <> 'block'
      and k.visibility in ('public','link_only') and k.dup_of is null and k.safety in ('pass','warn')
  ),
  scored as (
    select p.id, p.score, p.is_ranked, p.krs, m.matched, m.w
    from pool p cross join lateral (
      select coalesce(jsonb_agg(labs[i] order by i) filter (where x.w > 0), '[]') matched, coalesce(sum(x.w),0) w
      from generate_subscripts(rxs, 1) i
      cross join lateral (select case when rxs[i] is null then 0 when p.core ~ rxs[i] then 2 when p.more ~ rxs[i] then 1 else 0 end w) x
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
revoke all on function public.skillbook_find(text, integer) from public, anon, authenticated;

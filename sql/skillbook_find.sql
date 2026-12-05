-- 하고 싶은 일을 문장으로 적으면, 낱말을 뽑고 비슷한 말로 넓혀서 가장 잘 맞는 스킬부터 돌려준다
-- 비슷한 말: skillbook.search_syn (grp 묶음), 빼는 말: skillbook.search_stop
create or replace function public.skillbook_find(p_q text, p_limit integer default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  toks text[];
  t text; s text; g int;
  concepts jsonb := '[]'::jsonb;   -- [{label, alts[]}]
  seen int[] := '{}';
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
          'alts', (select jsonb_agg(word) from skillbook.search_syn where grp = g and not key_only)));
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

  with cur as (select max(week) w from skillbook.index_entries),
  ranked as (
    select distinct m.id from skillbook.index_entries e, cur
    cross join lateral unnest(coalesce(e.set_members, array[e.skill_id])) m(id)
    where e.week = cur.w and e.rank is not null
  ),
  pool as (
    select k.id, k.score, lower(k.name || ' ' || k.ko_summary || ' ' || coalesce(k.topic,'')) core,
           lower(coalesce(array_to_string(d.who,' '),'') || ' ' || coalesce(array_to_string(d.prompts,' '),'')) more,
           (r.id is not null) is_ranked
    from skillbook.skills k
    left join skillbook.details d on d.skill_id = k.id and d.failed is null
    left join ranked r on r.id = k.id
    where k.ko_summary is not null and not coalesce(k.risky,false) and coalesce(k.review_verdict,'') <> 'block'
      and k.visibility in ('public','link_only') and k.dup_of is null and k.safety in ('pass','warn')
  ),
  scored as (
    -- 이름·한 줄 설명·주제에 맞으면 2점, 상세 설명(추천 대상·복사 문구)에만 맞으면 1점
    select p.id, p.score, p.is_ranked, m.matched, m.w
    from pool p cross join lateral (
      select coalesce(jsonb_agg(c->>'label') filter (where x.w > 0), '[]') matched, coalesce(sum(x.w),0) w
      from jsonb_array_elements(concepts) c
      cross join lateral (select case
        when exists (select 1 from jsonb_array_elements_text(c->'alts') a where p.core like '%' || lower(a) || '%') then 2
        when exists (select 1 from jsonb_array_elements_text(c->'alts') a where p.more like '%' || lower(a) || '%') then 1
        else 0 end w) x
    ) m
  ),
  top as (
    select id, score, is_ranked, matched, jsonb_array_length(matched) hits, w from scored
    where w > 0
    order by jsonb_array_length(matched) desc, w desc, is_ranked desc, score desc nulls last, id
    limit least(greatest(coalesce(p_limit,30),1),300)
  )
  select jsonb_build_object(
    'words', (select jsonb_agg(c->>'label') from jsonb_array_elements(concepts) c),
    'items', coalesce((select jsonb_agg(skillbook.card(k) || jsonb_build_object('hits', x.hits, 'matched', x.matched, 'ranked', x.is_ranked)
                         order by x.hits desc, x.w desc, x.is_ranked desc, x.score desc nulls last, x.id)
                       from top x join skillbook.skills k on k.id = x.id), '[]'::jsonb))
  into res;
  return res;
end $$;
revoke all on function public.skillbook_find(text, integer) from public, anon, authenticated;

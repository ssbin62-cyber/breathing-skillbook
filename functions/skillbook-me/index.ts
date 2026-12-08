// 브리딩 스킬북 "내 것" 창구 (Supabase Edge Function: skillbook-me, verify_jwt false — 직접 로그인 확인)
// 로그인한 회원만. 알림은 메일 없이 사이트 알림함으로만 보여 준다 (2026-12-06 솔빈 결정).
//   GET  ?fn=state                  내 스킬함 번호들, 알림 받는 주제, 안 읽은 새 소식 수 (사이트가 처음에 한 번 부름)
//   GET  ?fn=saved                  내 스킬함 목록 (스킬 이름·설명·이번 주 순위)
//   POST ?fn=save   {skill_id, on?} 담기/빼기 (on 없으면 바꾸기)
//   POST ?fn=follow {topic, on?}    주제 알림 켜기/끄기
//   GET  ?fn=alerts                 알림 받는 주제의 새 소식 (최근 30일)
//   POST ?fn=seen                   새 소식·마감 알림 다 읽음
// 프로 전용 (체험 중 포함, skillbook.connector_ok):
//   GET  ?fn=shop                   내 가게 정보
//   POST ?fn=shop {name, biz, ...}  내 가게 정보 저장 (AI 커넥터가 스킬을 쓸 때 함께 넘김)
//   GET  ?fn=cal                    사장님 마감 달력 (앞으로 120일)
//   POST ?fn=cal_add {day, title, note?}  내 마감 넣기
//   POST ?fn=cal_del {id}           내 마감 지우기
import postgres from "npm:postgres@3.4.4";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });
const auth = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, { auth: { persistSession: false } });
const MAX_SAVED = 300, MAX_FOLLOW = 30, MAX_MINE = 50;
const SHOP_K = ["name", "biz", "region", "items", "customers", "tone", "extra"] as const;
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "content-type, authorization",
};
const out = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" } });

async function userOf(req: Request) {
  const h = req.headers.get("authorization") ?? "";
  const token = h.startsWith("Bearer ") ? h.slice(7) : "";
  if (!token || token.split(".").length !== 3) return null;
  const { data, error } = await auth.auth.getUser(token);
  return error ? null : data.user;
}


// 알림 받는 주제의 새 소식
const alertsOf = (uid: string, since: string) => sql`
  select a.id, a.topic, a.kind, a.rank, a.at, k.id skill_id, k.name, k.ko_summary ko
  from skillbook.alerts a
  join skillbook.follows f on f.topic = a.topic and f.user_id = ${uid}
  join skillbook.skills k on k.id = a.skill_id
  where a.at > ${since}::timestamptz
  order by a.at desc, a.rank limit 60`;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  const u = new URL(req.url);
  const fn = u.searchParams.get("fn") ?? "";
  try {
    const user = await userOf(req);
    if (!user) return out({ error: "로그인이 필요해요" }, 401);
    const [me] = await sql`select user_id, alert_seen, skillbook.connector_ok(user_id) pro from skillbook.members where user_id = ${user.id}`;
    if (!me) return out({ error: "회원만 쓸 수 있어요" }, 403);
    const uid = user.id;

    if (req.method === "GET") {
      if (fn === "state") {
        const [r] = await sql`select
          (select coalesce(json_agg(skill_id order by at desc), '[]') from skillbook.saved where user_id = ${uid}) saved,
          (select coalesce(json_agg(topic order by at), '[]') from skillbook.follows where user_id = ${uid}) follows,
          (select count(*)::int from skillbook.alerts a join skillbook.follows f on f.topic = a.topic and f.user_id = ${uid} where a.at > ${me.alert_seen}) unread,
          case when ${me.pro} then skillbook.cal_due(${uid}::uuid) else 0 end due`;
        return out({ saved: r.saved, follows: r.follows, unread: r.unread, due: r.due, pro: me.pro });
      }
      if (fn === "saved") {
        const [r] = await sql`select skillbook.saved_list(${uid}::uuid) j`;
        return out({ items: r.j ?? [] });
      }
      if (fn === "alerts") {
        const rows = await alertsOf(uid, new Date(Date.now() - 30 * 864e5).toISOString());
        return out({ items: rows.map((r) => ({ ...r, unread: r.at > me.alert_seen })) });
      }
      if (fn === "shop" || fn === "cal") {
        if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
        if (fn === "shop") {
          const [s] = await sql`select name, biz, region, items, customers, tone, extra, tax, staff, updated_at from skillbook.shop where user_id = ${uid}`;
          return out({ shop: s ?? null });
        }
        const [r] = await sql`select skillbook.cal_for(${uid}::uuid, 120) j, (select tax from skillbook.shop where user_id = ${uid}) tax`;
        return out({ items: r.j ?? [], tax: r.tax ?? null });
      }
      return out({ error: "fn은 state, saved, alerts, shop, cal 중 하나예요" }, 400);
    }
    if (req.method !== "POST") return out({ error: "안 되는 방법이에요" }, 405);
    const b = await req.json().catch(() => ({}));

    if (fn === "save") {
      const id = Number(b?.skill_id);
      if (!Number.isSafeInteger(id) || id <= 0) return out({ error: "스킬 번호가 이상해요" }, 400);
      const [has] = await sql`select 1 from skillbook.saved where user_id = ${uid} and skill_id = ${id}`;
      const on = typeof b?.on === "boolean" ? b.on : !has;
      if (on && !has) {
        const [k] = await sql`select 1 from skillbook.skills where id = ${id}`;
        if (!k) return out({ error: "없는 스킬이에요" }, 404);
        const [c] = await sql`select count(*)::int n from skillbook.saved where user_id = ${uid}`;
        if (c.n >= MAX_SAVED) return out({ error: `내 스킬함에는 ${MAX_SAVED}개까지 담을 수 있어요. 안 쓰는 스킬을 먼저 빼 주세요.` }, 400);
        await sql`insert into skillbook.saved (user_id, skill_id) values (${uid}, ${id}) on conflict do nothing`;
      } else if (!on && has) await sql`delete from skillbook.saved where user_id = ${uid} and skill_id = ${id}`;
      return out({ saved: on });
    }
    if (fn === "follow") {
      const topic = String(b?.topic ?? "").trim().slice(0, 80);
      if (!topic) return out({ error: "주제를 골라 주세요" }, 400);
      const [has] = await sql`select 1 from skillbook.follows where user_id = ${uid} and topic = ${topic}`;
      const on = typeof b?.on === "boolean" ? b.on : !has;
      if (on && !has) {
        const [t] = await sql`select 1 from skillbook.index_entries where topic = ${topic} limit 1`;
        if (!t) return out({ error: "없는 주제예요" }, 404);
        const [c] = await sql`select count(*)::int n from skillbook.follows where user_id = ${uid}`;
        if (c.n >= MAX_FOLLOW) return out({ error: `알림은 주제 ${MAX_FOLLOW}개까지 받을 수 있어요.` }, 400);
        await sql`insert into skillbook.follows (user_id, topic) values (${uid}, ${topic}) on conflict do nothing`;
      } else if (!on && has) await sql`delete from skillbook.follows where user_id = ${uid} and topic = ${topic}`;
      return out({ follow: on });
    }
    if (fn === "seen") {
      await sql`update skillbook.members set alert_seen = now(), cal_seen = (now() at time zone 'Asia/Seoul')::date where user_id = ${uid}`;
      return out({ ok: true });
    }
    if (fn === "shop" || fn === "cal_add" || fn === "cal_del") {
      if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
      if (fn === "shop") {
        const v: Record<string, unknown> = {};
        for (const k of SHOP_K) { const x = String(b?.[k] ?? "").trim(); v[k] = x ? x.slice(0, k === "items" || k === "extra" ? 600 : 200) : null; }
        v.tax = ["일반", "간이", "면세"].includes(b?.tax) ? b.tax : null;
        v.staff = b?.staff === true;
        await sql`insert into skillbook.shop ${sql({ user_id: uid, ...v })}
          on conflict (user_id) do update set ${sql(v)}, updated_at = now()`;
        return out({ ok: true });
      }
      if (fn === "cal_add") {
        const day = String(b?.day ?? ""), title = String(b?.title ?? "").trim().slice(0, 80), note = String(b?.note ?? "").trim().slice(0, 300) || null;
        if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || isNaN(Date.parse(day))) return out({ error: "날짜를 골라 주세요" }, 400);
        if (!title) return out({ error: "마감 이름을 적어 주세요" }, 400);
        const [c] = await sql`select count(*)::int n from skillbook.my_deadlines where user_id = ${uid} and day >= current_date`;
        if (c.n >= MAX_MINE) return out({ error: `내 마감은 앞으로 ${MAX_MINE}개까지 넣을 수 있어요.` }, 400);
        await sql`insert into skillbook.my_deadlines (user_id, day, title, note) values (${uid}, ${day}, ${title}, ${note})`;
        return out({ ok: true });
      }
      const id = Number(b?.id);
      if (!Number.isSafeInteger(id) || id <= 0) return out({ error: "번호가 이상해요" }, 400);
      await sql`delete from skillbook.my_deadlines where id = ${id} and user_id = ${uid}`;
      return out({ ok: true });
    }
    return out({ error: "fn은 save, follow, seen, shop, cal_add, cal_del 중 하나예요" }, 400);
  } catch (e) {
    console.error(e);
    return out({ error: "잠시 뒤 다시 시도해 주세요" }, 500);
  }
});

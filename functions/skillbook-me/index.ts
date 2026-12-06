// 브리딩 스킬북 "내 것" 창구 (Supabase Edge Function: skillbook-me, verify_jwt false — 직접 로그인 확인)
// 로그인한 회원만. 알림은 메일 없이 사이트 알림함으로만 보여 준다 (2026-12-06 솔빈 결정).
//   GET  ?fn=state                  내 스킬함 번호들, 알림 받는 주제, 안 읽은 새 소식 수 (사이트가 처음에 한 번 부름)
//   GET  ?fn=saved                  내 스킬함 목록 (스킬 이름·설명·이번 주 순위)
//   POST ?fn=save   {skill_id, on?} 담기/빼기 (on 없으면 바꾸기)
//   POST ?fn=follow {topic, on?}    주제 알림 켜기/끄기
//   GET  ?fn=alerts                 알림 받는 주제의 새 소식 (최근 30일)
//   POST ?fn=seen                   새 소식 다 읽음
import postgres from "npm:postgres@3.4.4";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });
const auth = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, { auth: { persistSession: false } });
const MAX_SAVED = 300, MAX_FOLLOW = 30;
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
    const [me] = await sql`select user_id, alert_seen from skillbook.members where user_id = ${user.id}`;
    if (!me) return out({ error: "회원만 쓸 수 있어요" }, 403);
    const uid = user.id;

    if (req.method === "GET") {
      if (fn === "state") {
        const [r] = await sql`select
          (select coalesce(json_agg(skill_id order by at desc), '[]') from skillbook.saved where user_id = ${uid}) saved,
          (select coalesce(json_agg(topic order by at), '[]') from skillbook.follows where user_id = ${uid}) follows,
          (select count(*)::int from skillbook.alerts a join skillbook.follows f on f.topic = a.topic and f.user_id = ${uid} where a.at > ${me.alert_seen}) unread`;
        return out({ saved: r.saved, follows: r.follows, unread: r.unread });
      }
      if (fn === "saved") {
        const [r] = await sql`select skillbook.saved_list(${uid}::uuid) j`;
        return out({ items: r.j ?? [] });
      }
      if (fn === "alerts") {
        const rows = await alertsOf(uid, new Date(Date.now() - 30 * 864e5).toISOString());
        return out({ items: rows.map((r) => ({ ...r, unread: r.at > me.alert_seen })) });
      }
      return out({ error: "fn은 state, saved, alerts 중 하나예요" }, 400);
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
      await sql`update skillbook.members set alert_seen = now() where user_id = ${uid}`;
      return out({ ok: true });
    }
    return out({ error: "fn은 save, follow, seen 중 하나예요" }, 400);
  } catch (e) {
    console.error(e);
    return out({ error: "잠시 뒤 다시 시도해 주세요" }, 500);
  }
});

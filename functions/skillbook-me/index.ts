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
//   POST ?fn=shop_quick {biz?, tax?, staff}  처음 묻는 3문항(업종·사업자 종류·직원)만 저장, 다른 칸은 그대로
//   POST ?fn=biz_list {list:[{biz,tax}], staff}  세금 알림 설정: 내 사업 목록(여러 개)·직원 여부 바꾸기 (sql/biz_list.sql)
//   POST ?fn=cal_seen               마감 알림만 확인함 (사이트 맨 위 알림 닫기)
//   GET  ?fn=vapid                  폰·PC 알림 공개 열쇠 (없으면 처음 한 번 만듦)
//   GET  ?fn=road&id=N              마감 하나의 신고 완료 로드맵 (단계·하는 법·사이트·내 진행)
//   POST ?fn=road_step {id, step, on}  단계 체크/해제 (다 하면 완료)
//   POST ?fn=road_finish {id, on}   완료로 표시/되돌리기
//   POST ?fn=push_sub {endpoint, keys:{p256dh, auth}}  이 기기에서 폰·PC 알림 받기 (시험 알림 1번)
//   POST ?fn=push_unsub {endpoint}  이 기기 알림 끄기
//   아이폰 앱: push_sub {apns:"기기 토큰"} / push_unsub {endpoint:"apns:기기 토큰"}
import postgres from "npm:postgres@3.4.4";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";
import webpush from "npm:web-push@3.6.7";
import { apnsSend } from "./apns.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });
const auth = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, { auth: { persistSession: false } });
// 웹 푸시 열쇠(VAPID)는 DB(skillbook.push_cfg)에만 있다. 없으면 처음 한 번 여기서 만들어 넣는다 (비밀 열쇠는 밖으로 안 나감)
let VAPID_PUB = "";
async function vapid() {
  if (VAPID_PUB) return VAPID_PUB;
  try {
    let [c] = await sql`select vapid_pub, vapid_priv from skillbook.push_cfg where id = 1`;
    if (!c) return "";
    if (!c.vapid_pub || !c.vapid_priv) {
      const k = webpush.generateVAPIDKeys();
      await sql`update skillbook.push_cfg set vapid_pub = ${k.publicKey}, vapid_priv = ${k.privateKey} where id = 1 and (vapid_pub is null or vapid_priv is null)`;
      [c] = await sql`select vapid_pub, vapid_priv from skillbook.push_cfg where id = 1`;
    }
    webpush.setVapidDetails("https://skillbook.sollabs.kr/", c.vapid_pub, c.vapid_priv);
    VAPID_PUB = c.vapid_pub;
  } catch (e) { console.error("vapid", e); }
  return VAPID_PUB;
}
const MAX_SAVED = 300, MAX_FOLLOW = 30, MAX_MINE = 50;
// 내 가게 정보 화면·처음 3문항에서 업종·사업자 종류를 바꾸면 사업 목록(bizs)의 첫 칸도 맞춘다 (칸이 아직 없으면 그냥 넘어감)
async function syncFirstBiz(uid: string) {
  try {
    await sql`update skillbook.shop set bizs = case when jsonb_array_length(bizs) > 0
        then jsonb_set(bizs, '{0}', jsonb_build_object('biz', coalesce(biz, ''), 'tax', tax))
        else case when biz is null and tax is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('biz', coalesce(biz, ''), 'tax', tax)) end end
      where user_id = ${uid}`;
  } catch { /* sql/biz_list.sql 실행 전 */ }
}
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
          case when ${me.pro} then skillbook.cal_due(${uid}::uuid) else 0 end due,
          (select tax from skillbook.shop where user_id = ${uid}) tax,
          (select biz from skillbook.shop where user_id = ${uid}) biz`;
        return out({ saved: r.saved, follows: r.follows, unread: r.unread, due: r.due, pro: me.pro, tax: r.tax ?? null, biz: r.biz ?? null });
      }
      if (fn === "saved") {
        const [r] = await sql`select skillbook.saved_list(${uid}::uuid) j`;
        return out({ items: r.j ?? [] });
      }
      if (fn === "alerts") {
        const rows = await alertsOf(uid, new Date(Date.now() - 30 * 864e5).toISOString());
        return out({ items: rows.map((r) => ({ ...r, unread: r.at > me.alert_seen })) });
      }
      if (fn === "vapid") return out({ key: await vapid() });
      if (fn === "road") {
        if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
        const id = Number(u.searchParams.get("id"));
        if (!Number.isSafeInteger(id) || id <= 0) return out({ error: "번호가 이상해요" }, 400);
        const [r] = await sql`select x.id, x.day, x.title, x.about, x.kind, x.road,
            x.day - (now() at time zone 'Asia/Seoul')::date "left", m.goal, m.steps,
            coalesce(p.done, '{}') done, p.finished_at
          from skillbook.deadlines x left join skillbook.roadmaps m on m.key = x.road
          left join skillbook.road_progress p on p.user_id = ${uid} and p.deadline_id = x.id
          where x.id = ${id}`;
        if (!r) return out({ error: "없는 마감이에요" }, 404);
        return out({ item: r });
      }
      if (fn === "shop" || fn === "cal") {
        if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
        if (fn === "shop") {
          // to_jsonb: bizs 칸(sql/biz_list.sql)이 아직 없어도 돌게
          const [s] = await sql`select to_jsonb(s) - 'user_id' j from skillbook.shop s where user_id = ${uid}`;
          const j = s?.j ?? null;
          if (j && (!Array.isArray(j.bizs) || !j.bizs.length)) j.bizs = j.biz || j.tax ? [{ biz: j.biz ?? "", tax: j.tax ?? null }] : [];
          return out({ shop: j });
        }
        const [r] = await sql`select skillbook.cal_for(${uid}::uuid, 120) j, (select tax from skillbook.shop where user_id = ${uid}) tax`;
        return out({ items: r.j ?? [], tax: r.tax ?? null });
      }
      return out({ error: "fn은 state, saved, alerts, vapid, road, shop, cal 중 하나예요" }, 400);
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
    if (fn === "push_sub" || fn === "push_unsub") {
      if (fn === "push_sub" && b?.apns !== undefined) { // 아이폰 앱(APNs) 기기 토큰
        const tk = String(b.apns);
        if (!/^[0-9a-fA-F]{32,200}$/.test(tk)) return out({ error: "알림 토큰이 이상해요" }, 400);
        if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
        const ep = "apns:" + tk.toLowerCase();
        await sql`insert into skillbook.push_subs (user_id, endpoint, p256dh, auth, ua) values (${uid}, ${ep}, '', '', ${(req.headers.get("user-agent") ?? "").slice(0, 200)})
          on conflict (endpoint) do update set user_id = excluded.user_id, fails = 0, at = now()`;
        await sql`delete from skillbook.push_subs where user_id = ${uid} and id not in (select id from skillbook.push_subs where user_id = ${uid} order by at desc limit 10)`;
        let test = false;
        if (b?.quiet !== true) test = (await apnsSend(tk.toLowerCase(), { title: "📅 스킬북 마감 알림이 켜졌어요", body: "나에게 맞는 세금 신고일이 다가오면 7일·3일·1일 전과 당일에 알려 드려요.", url: "https://skillbook.sollabs.kr/#cal" })) === 200;
        return out({ ok: true, test });
      }
      const ep = String(b?.endpoint ?? "");
      if (!(/^https:\/\//.test(ep) || /^apns:[0-9a-f]{32,200}$/.test(ep)) || ep.length > 1000) return out({ error: "알림 주소가 이상해요" }, 400);
      if (fn === "push_unsub") { await sql`delete from skillbook.push_subs where endpoint = ${ep} and user_id = ${uid}`; return out({ ok: true }); }
      if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
      const p256dh = String(b?.keys?.p256dh ?? ""), au = String(b?.keys?.auth ?? "");
      if (!p256dh || !au || p256dh.length > 200 || au.length > 100) return out({ error: "알림 열쇠가 이상해요" }, 400);
      await sql`insert into skillbook.push_subs (user_id, endpoint, p256dh, auth, ua) values (${uid}, ${ep}, ${p256dh}, ${au}, ${(req.headers.get("user-agent") ?? "").slice(0, 200)})
        on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth, fails = 0, at = now()`;
      await sql`delete from skillbook.push_subs where user_id = ${uid} and id not in (select id from skillbook.push_subs where user_id = ${uid} order by at desc limit 10)`;
      let test = false;
      if (b?.quiet !== true && await vapid()) {
        try {
          await webpush.sendNotification({ endpoint: ep, keys: { p256dh, auth: au } },
            JSON.stringify({ title: "📅 스킬북 마감 알림이 켜졌어요", body: "나에게 맞는 세금 신고일이 다가오면 7일·3일·1일 전과 당일에 알려 드려요.", url: "https://skillbook.sollabs.kr/#cal" }), { TTL: 3600 });
          test = true;
        } catch (e) { console.error("push test", e); }
      }
      return out({ ok: true, test });
    }
    if (fn === "road_step" || fn === "road_finish") {
      if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
      const id = Number(b?.id);
      if (!Number.isSafeInteger(id) || id <= 0) return out({ error: "번호가 이상해요" }, 400);
      const [x] = await sql`select x.id, coalesce(jsonb_array_length(m.steps), 0) total from skillbook.deadlines x left join skillbook.roadmaps m on m.key = x.road where x.id = ${id}`;
      if (!x) return out({ error: "없는 마감이에요" }, 404);
      await sql`insert into skillbook.road_progress (user_id, deadline_id) values (${uid}, ${id}) on conflict do nothing`;
      if (fn === "road_finish") {
        const on = b?.on !== false;
        await sql`update skillbook.road_progress set finished_at = ${on ? sql`now()` : null}, updated_at = now() where user_id = ${uid} and deadline_id = ${id}`;
      } else {
        const st = Number(b?.step);
        if (!Number.isInteger(st) || st < 0 || st >= x.total) return out({ error: "단계 번호가 이상해요" }, 400);
        const on = b?.on !== false;
        await sql`update skillbook.road_progress set
            done = ${on ? sql`(select array_agg(distinct v order by v) from unnest(array_append(done, ${st}::int)) v)` : sql`array_remove(done, ${st}::int)`},
            updated_at = now() where user_id = ${uid} and deadline_id = ${id}`;
        await sql`update skillbook.road_progress set finished_at = case when cardinality(done) >= ${x.total} then coalesce(finished_at, now()) else null end
          where user_id = ${uid} and deadline_id = ${id}`;
      }
      const [p] = await sql`select done, finished_at from skillbook.road_progress where user_id = ${uid} and deadline_id = ${id}`;
      return out({ done: p.done, finished: !!p.finished_at });
    }
    if (fn === "biz_list") {
      if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
      const raw = Array.isArray(b?.list) ? b.list.slice(0, 5) : [];
      const list = raw.map((x: any) => ({ biz: String(x?.biz ?? "").trim().slice(0, 60), tax: ["일반", "간이", "면세"].includes(x?.tax) ? x.tax : null }))
        .filter((x: any) => x.biz || x.tax);
      const staff = b?.staff === true;
      const first = list[0] ?? { biz: null, tax: null };
      try {
        await sql`insert into skillbook.shop (user_id, biz, tax, staff, bizs) values (${uid}, ${first.biz || null}, ${first.tax}, ${staff}, ${sql.json(list)})
          on conflict (user_id) do update set biz = excluded.biz, tax = excluded.tax, staff = excluded.staff, bizs = excluded.bizs, updated_at = now()`;
      } catch (e) {
        console.error(e);
        if (list.length > 1) return out({ error: "업종을 여러 개 넣는 기능은 곧 열려요. 지금은 하나만 저장할 수 있어요." }, 503);
        await sql`insert into skillbook.shop (user_id, biz, tax, staff) values (${uid}, ${first.biz || null}, ${first.tax}, ${staff})
          on conflict (user_id) do update set biz = excluded.biz, tax = excluded.tax, staff = excluded.staff, updated_at = now()`;
      }
      return out({ ok: true });
    }
    if (fn === "shop" || fn === "shop_quick" || fn === "cal_add" || fn === "cal_del" || fn === "cal_seen") {
      if (!me.pro) return out({ error: "프로 요금제(무료 체험 중 포함) 기능이에요", pro: false }, 403);
      if (fn === "shop") {
        const v: Record<string, unknown> = {};
        for (const k of SHOP_K) { const x = String(b?.[k] ?? "").trim(); v[k] = x ? x.slice(0, k === "items" || k === "extra" ? 600 : 200) : null; }
        v.tax = ["일반", "간이", "면세"].includes(b?.tax) ? b.tax : null;
        v.staff = b?.staff === true;
        await sql`insert into skillbook.shop ${sql({ user_id: uid, ...v })}
          on conflict (user_id) do update set ${sql(v)}, updated_at = now()`;
        await syncFirstBiz(uid);
        return out({ ok: true });
      }
      if (fn === "shop_quick") {
        const biz = String(b?.biz ?? "").trim().slice(0, 200) || null;
        const tax = ["일반", "간이", "면세"].includes(b?.tax) ? b.tax : null;
        const staff = b?.staff === true;
        await sql`insert into skillbook.shop (user_id, biz, tax, staff) values (${uid}, ${biz}, ${tax}, ${staff})
          on conflict (user_id) do update set biz = coalesce(skillbook.shop.biz, excluded.biz),
            tax = coalesce(excluded.tax, skillbook.shop.tax), staff = excluded.staff, updated_at = now()`;
        await syncFirstBiz(uid);
        return out({ ok: true });
      }
      if (fn === "cal_seen") {
        await sql`update skillbook.members set cal_seen = (now() at time zone 'Asia/Seoul')::date where user_id = ${uid}`;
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
    return out({ error: "fn은 save, follow, seen, shop, shop_quick, biz_list, cal_add, cal_del, cal_seen, road_step, road_finish, push_sub, push_unsub 중 하나예요" }, 400);
  } catch (e) {
    console.error(e);
    return out({ error: "잠시 뒤 다시 시도해 주세요" }, 500);
  }
});

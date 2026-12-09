// 브리딩 스킬북 폰·PC 마감 알림 (Supabase Edge Function: skillbook-push, verify_jwt false — 비밀 토큰으로 확인)
// cron(skillbook-push-daily, 매일 10:00 KST)이 skillbook.trigger_push()로 부른다.
// 알림 받기를 켠 프로(체험 포함) 회원에게, 나에게 맞는 마감(가게 정보의 사업자 종류·직원 여부 기준) 중
// 아직 로드맵을 끝내지 않은 것을 D-7·D-3·D-1·당일에 한 번씩 보낸다. 누르면 그 마감의 로드맵이 열린다.
// 2026-12-08 솔빈 결정: 사이트를 안 열어도 오는 알림 = 웹 푸시. 아이폰 앱(2026-12-09)은 APNs(apns.ts)로.
import postgres from "npm:postgres@3.4.4";
import webpush from "npm:web-push@3.6.7";
import { apnsSend } from "./apns.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });
const SITE = "https://skillbook.sollabs.kr/";
const MARKS = new Set([7, 3, 1, 0]);

const json = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { "Content-Type": "application/json" } });

async function sendTo(uid: string, payload: string) {
  const subs = await sql`select id, endpoint, p256dh, auth from skillbook.push_subs where user_id = ${uid}`;
  let ok = 0;
  for (const s of subs) {
    if (s.endpoint.startsWith("apns:")) { // 아이폰 앱
      const st = await apnsSend(s.endpoint.slice(5), JSON.parse(payload));
      if (st === 200) { ok++; await sql`update skillbook.push_subs set fails = 0 where id = ${s.id}`; }
      else if (st === 410 || st === 400) await sql`delete from skillbook.push_subs where id = ${s.id}`;
      else if (st) await sql`update skillbook.push_subs set fails = fails + 1 where id = ${s.id}`;
      continue;
    }
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 86400, urgency: "normal" });
      ok++;
      await sql`update skillbook.push_subs set fails = 0 where id = ${s.id}`;
    } catch (e: any) {
      const code = e?.statusCode ?? 0;
      if (code === 404 || code === 410) await sql`delete from skillbook.push_subs where id = ${s.id}`;
      else await sql`update skillbook.push_subs set fails = fails + 1 where id = ${s.id}`;
      console.error("push", code, String(e?.body ?? e).slice(0, 200));
    }
  }
  await sql`delete from skillbook.push_subs where user_id = ${uid} and fails >= 5`;
  return ok;
}

export async function runFor(uid: string, test = false) {
  if (test) return sendTo(uid, JSON.stringify({ title: "📅 스킬북 알림이 켜졌어요", body: "마감이 다가오면 이렇게 알려 드릴게요.", url: SITE + "#cal" }));
  const [r] = await sql`select skillbook.cal_for(${uid}::uuid, 8) j`;
  const L = (Array.isArray(r.j) ? r.j : []).filter((x: any) => !x.finished && MARKS.has(+x.left) && +x.left <= +x.remind);
  const fresh: any[] = [];
  for (const x of L) {
    const ins = await sql`insert into skillbook.push_log (user_id, deadline_id, mark) values (${uid}, ${x.id}, ${(x.mine ? "m" : "d") + x.left})
      on conflict do nothing returning 1`;
    if (ins.length) fresh.push(x);
  }
  if (!fresh.length) return 0;
  const d = (x: any) => (+x.left === 0 ? "오늘" : `D-${x.left}`);
  const prog = (x: any) => (x.total ? ` · 로드맵 ${x.done}/${x.total}단계` : "");
  const first = fresh[0];
  const payload = fresh.length === 1
    ? { title: `📅 ${d(first)} ${first.title}`, body: `${first.done ? "이어서 끝내러 가요" : "신고 완료까지 단계별로 안내해 드려요"}${prog(first)}`, url: SITE + (first.mine ? "#cal" : `#road-${first.id}`) }
    : { title: `📅 마감 ${fresh.length}개가 다가와요`, body: fresh.map((x) => `${d(x)} ${x.title}`).join("\n"), url: SITE + `#road-${first.id}` };
  return sendTo(uid, JSON.stringify({ ...payload, tag: "cal-" + first.id }));
}

Deno.serve(async (req) => {
  const [c] = await sql`select token, enabled, vapid_pub, vapid_priv from skillbook.push_cfg where id = 1`;
  if (!c || !c.enabled || req.headers.get("x-push-token") !== c.token) return json({ error: "no" }, 401);
  if (!c.vapid_pub || !c.vapid_priv) return json({ error: "VAPID 열쇠가 없어요" }, 500);
  webpush.setVapidDetails(SITE, c.vapid_pub, c.vapid_priv);
  const users = await sql`select distinct user_id from skillbook.push_subs where skillbook.connector_ok(user_id)`;
  let sent = 0;
  for (const u of users) {
    try { sent += await runFor(u.user_id); } catch (e) { console.error(e); }
  }
  return json({ users: users.length, sent });
});

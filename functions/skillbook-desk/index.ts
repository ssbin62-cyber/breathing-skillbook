// 브리딩 스킬북 운영 창구 (Supabase Edge Function: skillbook-desk, verify_jwt false — 직접 로그인 확인)
// 누구나:
//   POST ?fn=ev    {vid, kind, v?, n?, meta?}        이용 기록 (visit, page, search, login). 브라우저당 하루 600건까지
//   POST ?fn=ask   {kind, body, email?, page?, hp?}  문의 보내기 (로그인했으면 회원 메일로). IP당 하루 5건, 전체 하루 300건
//   GET  ?fn=ad&topic=..           스킬 주제에 맞는 광고 하나 (sql/ads.sql). 기본·프로·체험·관리자는 늘 {ad:null}
//   POST ?fn=adev  {id, kind}      광고 노출(imp)·클릭(click) 수 세기. 누가 봤는지는 남기지 않음
// 로그인한 회원:
//   GET  ?fn=hello                 관리자인지 + 답변 온 문의 수 (사이트가 로그인 뒤 한 번 부름)
//   GET  ?fn=myasks                내가 보낸 문의와 답변 (부르면 답변 읽음 처리)
// 관리자(skillbook.is_admin)만:
//   GET  ?fn=stats&days=7|30|90    이용 통계 (sql/admin_desk.sql admin_stats)
//   GET  ?fn=asks&status=new|done|spam|all
//   POST ?fn=reply  {id, reply?, status?}   답변 저장(회원은 사이트 '내 문의'에서 봄) · 상태 바꾸기
//   GET  ?fn=ads                   광고 목록 + 노출·클릭 수 (전체, 최근 30일)
//   POST ?fn=adsave {id?, advertiser, title, body, link, image?, topics[], code?, starts_on?, ends_on?, active}  광고 넣기·고치기
import postgres from "npm:postgres@3.4.4";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });
const auth = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, { auth: { persistSession: false } });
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
const isAdmin = async (uid: string) => (await sql`select skillbook.is_admin(${uid}::uuid) as a`)[0].a === true;
const clip = (s: unknown, n: number) => String(s ?? "").replace(/[\u0000-\u001f]/g, " ").trim().slice(0, n);
async function ipHash(req: Request) {
  const ip = (req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() || "?";
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode("skillbook-desk:" + ip));
  return Array.from(new Uint8Array(d).slice(0, 12)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

const KINDS = new Set(["visit", "page", "search", "login"]);
const LOGIN = new Set(["email", "google", "kakao", "naver"]);
const ASK_KINDS = ["이용 방법", "결제·환불", "오류 신고", "스킬 제안", "제휴·기타"];
const EMAIL = /^[^\s@]{1,64}@[^\s@]{1,190}\.[^\s@]{2,}$/;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  const u = new URL(req.url);
  const fn = u.searchParams.get("fn") ?? "";
  try {
    // ── 이용 기록 ──
    if (fn === "ev") {
      if (req.method !== "POST") return out({ error: "POST만 돼요" }, 405);
      const b = await req.json().catch(() => ({}));
      const vid = clip(b?.vid, 40), kind = clip(b?.kind, 12);
      if (!/^[a-z0-9]{8,40}$/.test(vid) || !KINDS.has(kind)) return out({ ok: false }, 400);
      let v = clip(b?.v, 120) || null;
      const n = Number.isSafeInteger(b?.n) ? Math.max(0, Math.min(100000, b.n)) : null;
      const m = b?.meta && typeof b.meta === "object" ? b.meta : {};
      const meta: Record<string, string> = {};
      if (m.ref) meta.ref = clip(m.ref, 80).toLowerCase();
      if (m.dev === "m" || m.dev === "d") meta.dev = m.dev;
      if (m.utm) meta.utm = clip(m.utm, 60);
      let uid: string | null = null;
      if (kind === "login") {
        // 로그인 기록만 회원과 이어 준다 (그래야 방문 → 가입 흐름을 볼 수 있다)
        const user = await userOf(req);
        if (!user) return out({ ok: false }, 401);
        uid = user.id;
        if (!v || !LOGIN.has(v)) v = "email";
      }
      if (kind === "search" && !v) return out({ ok: false }, 400);
      const [r] = await sql`
        insert into skillbook.events (kind, vid, user_id, v, n, meta)
        select ${kind}::text, ${vid}::text, ${uid}::uuid, ${v}::text, ${n}::int, ${Object.keys(meta).length ? JSON.stringify(meta) : null}::jsonb
        where (select count(*) from skillbook.events where vid = ${vid} and at > now() - interval '1 day') < 600
        returning id`;
      // 보관 기간 지키기 (개인정보처리방침): 이용 기록 1년, 답한 문의는 답변 뒤 1년. 가끔 한 번씩만 정리
      if (Math.random() < 0.002) {
        await sql`delete from skillbook.events where at < now() - interval '1 year'`.catch(() => {});
        await sql`delete from skillbook.inquiries where status <> 'new' and coalesce(replied_at, at) < now() - interval '1 year'`.catch(() => {});
      }
      return out({ ok: !!r });
    }

    // ── 문의 보내기 ──
    if (fn === "ask") {
      if (req.method !== "POST") return out({ error: "POST만 돼요" }, 405);
      const b = await req.json().catch(() => ({}));
      if (b?.hp) return out({ ok: true }); // 사람 눈에 안 보이는 칸을 채운 건 자동 프로그램
      const body = String(b?.body ?? "").trim().slice(0, 3000);
      if (body.length < 5) return out({ error: "문의 내용을 5자 이상 적어 주세요." }, 400);
      const kind = ASK_KINDS.includes(b?.kind) ? b.kind : "제휴·기타";
      const user = await userOf(req);
      let email = user?.email ?? clip(b?.email, 254);
      if (!user && !EMAIL.test(email)) return out({ error: "답변 받을 이메일 주소를 정확히 적어 주세요." }, 400);
      if (email && !EMAIL.test(email)) email = "";
      const ih = await ipHash(req);
      const [lim] = await sql`select
        (select count(*)::int from skillbook.inquiries where ip_hash = ${ih} and at > now() - interval '1 day') as mine,
        (select count(*)::int from skillbook.inquiries where at > now() - interval '1 day') as al`;
      if (lim.mine >= 5) return out({ error: "오늘은 문의를 더 보낼 수 없어요. 내일 다시 보내 주세요." }, 429);
      if (lim.al >= 300) return out({ error: "지금 문의가 너무 많아요. 잠시 뒤 다시 보내 주세요." }, 429);
      const [r] = await sql`insert into skillbook.inquiries (user_id, email, kind, body, page, ip_hash)
        values (${user?.id ?? null}, ${email || null}, ${kind}, ${body}, ${clip(b?.page, 120) || null}, ${ih}) returning id`;
      return out({ ok: true, id: r.id });
    }

    // ── 광고 (사이트 화면에만. AI 커넥터에는 넣지 않는다) ──
    if (fn === "ad") {
      const user = await userOf(req);
      if (user) {
        const [f] = await sql`select skillbook.ad_free(${user.id}::uuid) as f`;
        if (f.f === true) return out({ ad: null, free: true });
      }
      const topic = clip(u.searchParams.get("topic"), 60);
      const [ad] = await sql`select id, advertiser, title, body, link, image, code from skillbook.ads
        where active and starts_on <= (now() at time zone 'Asia/Seoul')::date
          and (ends_on is null or ends_on >= (now() at time zone 'Asia/Seoul')::date)
          and (cardinality(topics) = 0 or ${topic}::text = any(topics))
        order by (${topic}::text = any(topics)) desc, random() limit 1`;
      return out({ ad: ad ?? null });
    }
    if (fn === "adev") {
      if (req.method !== "POST") return out({ error: "POST만 돼요" }, 405);
      const b = await req.json().catch(() => ({}));
      const id = Number(b?.id);
      const kind = b?.kind === "click" ? "click" : b?.kind === "imp" ? "imp" : "";
      if (!Number.isSafeInteger(id) || id <= 0 || !kind) return out({ ok: false }, 400);
      const c = kind === "click" ? 1 : 0, i = kind === "imp" ? 1 : 0;
      const [r] = await sql`insert into skillbook.ad_events (ad_id, day, imps, clicks)
        select id, (now() at time zone 'Asia/Seoul')::date, ${i}::int, ${c}::int from skillbook.ads where id = ${id} and active
        on conflict (ad_id, day) do update set imps = skillbook.ad_events.imps + excluded.imps, clicks = skillbook.ad_events.clicks + excluded.clicks
        returning ad_id`;
      return out({ ok: !!r });
    }

    // ── 여기부터 로그인 필요 ──
    const user = await userOf(req);
    if (!user) return out({ error: "로그인이 필요해요" }, 401);
    const uid = user.id;

    if (fn === "hello") {
      const [r] = await sql`select skillbook.is_admin(${uid}::uuid) as admin,
        (select count(*)::int from skillbook.inquiries where user_id = ${uid} and reply is not null and (reply_seen is null or reply_seen < replied_at)) as answers,
        (select count(*)::int from skillbook.inquiries where status = 'new') as new_asks`;
      return out({ admin: r.admin === true, answers: r.answers, new_asks: r.admin === true ? r.new_asks : 0 });
    }
    if (fn === "myasks") {
      const rows = await sql`select id, at, kind, body, status, reply, replied_at,
          (reply is not null and (reply_seen is null or reply_seen < replied_at)) as unread
        from skillbook.inquiries where user_id = ${uid} order by at desc limit 50`;
      await sql`update skillbook.inquiries set reply_seen = now() where user_id = ${uid} and reply is not null and (reply_seen is null or reply_seen < replied_at)`;
      return out({ items: rows });
    }

    // ── 관리자 ──
    if (!(await isAdmin(uid))) return out({ error: "관리자만 볼 수 있어요" }, 403);
    if (fn === "stats") {
      const d = [7, 30, 90].includes(Number(u.searchParams.get("days"))) ? Number(u.searchParams.get("days")) : 30;
      const [r] = await sql`select skillbook.admin_stats(${d}::int) as j`;
      return out(r.j);
    }
    if (fn === "asks") {
      const st = u.searchParams.get("status") ?? "new";
      const rows = await sql`select q.id, q.at, q.kind, q.body, q.email, q.page, q.status, q.reply, q.replied_at, q.reply_seen,
          q.user_id is not null as member, m.plan, m.status as mstatus
        from skillbook.inquiries q left join skillbook.members m on m.user_id = q.user_id
        where (${st}::text = 'all' or q.status = ${st}::text) order by q.at desc limit 200`;
      const [c] = await sql`select count(*) filter (where status = 'new')::int as new, count(*) filter (where status = 'done')::int as done,
        count(*) filter (where status = 'spam')::int as spam from skillbook.inquiries`;
      return out({ items: rows, counts: c });
    }
    if (fn === "reply") {
      if (req.method !== "POST") return out({ error: "POST만 돼요" }, 405);
      const b = await req.json().catch(() => ({}));
      const id = Number(b?.id);
      if (!Number.isSafeInteger(id) || id <= 0) return out({ error: "문의 번호가 이상해요" }, 400);
      const status = ["new", "done", "spam"].includes(b?.status) ? b.status : null;
      const reply = typeof b?.reply === "string" ? b.reply.trim().slice(0, 4000) : null;
      const [r] = await sql`update skillbook.inquiries set
          reply = case when ${reply}::text is null then reply when ${reply}::text = '' then null else ${reply}::text end,
          replied_at = case when ${reply}::text is null then replied_at when ${reply}::text = '' then null else now() end,
          status = coalesce(${status}::text, case when ${reply}::text is not null and ${reply}::text <> '' then 'done' else status end)
        where id = ${id} returning id, status, reply, replied_at`;
      if (!r) return out({ error: "없는 문의예요" }, 404);
      return out(r);
    }
    if (fn === "autopost") {
      // 커뮤니티 자동 글(스킬북 에디터·AI 정리) 스위치와 하루 개수
      if (req.method === "POST") {
        const b = await req.json().catch(() => ({}));
        const en = typeof b?.enabled === "boolean" ? b.enabled : null;
        const pd = Number.isInteger(b?.per_day) && b.per_day >= 1 && b.per_day <= 30 ? b.per_day : null;
        const ai = typeof b?.ai_answer === "boolean" ? b.ai_answer : null;
        await sql`update skillbook.autopost set enabled = coalesce(${en}::boolean, enabled), per_day = coalesce(${pd}::int, per_day),
          ai_answer = coalesce(${ai}::boolean, ai_answer), updated_at = now() where id = 1`;
      }
      const [r] = await sql`select a.enabled, a.per_day, a.updated_at, a.ai_answer,
          (select count(*) from skillbook.comments where auto and created_at > now() - interval '1 day')::int as ai_today,
          (select count(*) from skillbook.posts where auto and created_at >= date_trunc('day', now() at time zone 'Asia/Seoul') at time zone 'Asia/Seoul')::int as today,
          (select count(*) from skillbook.posts where auto and not hidden and publish_at <= now())::int as total,
          (select max(publish_at) from skillbook.posts where auto and publish_at <= now()) as last_at,
          (select count(*) from skillbook.posts where auto and not hidden and publish_at > now())::int as queued,
          (select min(publish_at) from skillbook.posts where auto and not hidden and publish_at > now()) as next_at
        from skillbook.autopost a where a.id = 1`;
      return out({ ...r, ai_key: (Deno.env.get("ANTHROPIC_API_KEY") ?? "").trim().startsWith("sk-ant-") });
    }
    if (fn === "ads") {
      const rows = await sql`select a.*,
          coalesce(sum(e.imps), 0)::int as imps, coalesce(sum(e.clicks), 0)::int as clicks,
          coalesce(sum(e.imps) filter (where e.day > (now() at time zone 'Asia/Seoul')::date - 30), 0)::int as imps30,
          coalesce(sum(e.clicks) filter (where e.day > (now() at time zone 'Asia/Seoul')::date - 30), 0)::int as clicks30
        from skillbook.ads a left join skillbook.ad_events e on e.ad_id = a.id
        group by a.id order by a.active desc, a.created_at desc limit 200`;
      return out({ items: rows });
    }
    if (fn === "adsave") {
      if (req.method !== "POST") return out({ error: "POST만 돼요" }, 405);
      const b = await req.json().catch(() => ({}));
      const id = b?.id == null ? null : Number(b.id);
      if (id !== null && (!Number.isSafeInteger(id) || id <= 0)) return out({ error: "광고 번호가 이상해요" }, 400);
      const active = b?.active !== false;
      if (id !== null && b?.only_active) {
        const [r] = await sql`update skillbook.ads set active = ${active}, updated_at = now() where id = ${id} returning id`;
        return r ? out({ ok: true }) : out({ error: "없는 광고예요" }, 404);
      }
      const advertiser = clip(b?.advertiser, 40), title = clip(b?.title, 40), body = clip(b?.body, 120);
      const link = clip(b?.link, 500), image = clip(b?.image, 500) || null, code = clip(b?.code, 30) || null;
      const topics = (Array.isArray(b?.topics) ? b.topics : []).map((t: unknown) => clip(t, 60)).filter(Boolean).slice(0, 30);
      const day = (v: unknown) => (typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v) ? v : null);
      const starts = day(b?.starts_on), ends = day(b?.ends_on);
      if (!advertiser) return out({ error: "광고주 이름을 적어 주세요" }, 400);
      if (!title) return out({ error: "상품 이름을 적어 주세요" }, 400);
      if (!/^https:\/\/[^\s]+$/.test(link)) return out({ error: "링크는 https:// 로 시작해야 해요" }, 400);
      if (image && !/^https:\/\/[^\s]+$/.test(image)) return out({ error: "그림 주소는 https:// 로 시작해야 해요" }, 400);
      if (starts && ends && ends < starts) return out({ error: "끝나는 날이 시작일보다 빨라요" }, 400);
      const [r] = id === null
        ? await sql`insert into skillbook.ads (advertiser, title, body, link, image, topics, code, starts_on, ends_on, active)
            values (${advertiser}, ${title}, ${body}, ${link}, ${image}, ${topics}::text[], ${code},
              coalesce(${starts}::date, (now() at time zone 'Asia/Seoul')::date), ${ends}::date, ${active}) returning id`
        : await sql`update skillbook.ads set advertiser = ${advertiser}, title = ${title}, body = ${body}, link = ${link}, image = ${image},
            topics = ${topics}::text[], code = ${code}, starts_on = coalesce(${starts}::date, starts_on), ends_on = ${ends}::date,
            active = ${active}, updated_at = now() where id = ${id} returning id`;
      return r ? out({ ok: true, id: r.id }) : out({ error: "없는 광고예요" }, 404);
    }
    return out({ error: "fn은 ev, ask, ad, adev, hello, myasks, stats, asks, reply, autopost, ads, adsave 중 하나예요" }, 400);
  } catch (e) {
    console.error(e);
    return out({ error: "잠시 뒤 다시 시도해 주세요" }, 500);
  }
});

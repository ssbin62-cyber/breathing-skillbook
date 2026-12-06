// 브리딩 스킬북 커뮤니티 창구 (Supabase Edge Function)
// 읽기는 누구나, 쓰기는 로그인한 회원만. 관리자(members.is_admin)는 어떤 글·댓글이든 지울 수 있다.
//   GET  ?fn=list&kind=tip|idea|question&skill=123&before=글번호   글 목록 (20개씩, 최신순)
//   GET  ?fn=post&id=1                     글 하나 + 댓글 (로그인하면 내 좋아요·내 글 표시)
//   GET  ?fn=me                            내 별명, 관리자 여부
//   POST ?fn=write   {kind, title, body, skill_id?, nick?}
//   POST ?fn=comment {post_id, body, nick?}
//   POST ?fn=like    {post_id}             다시 누르면 취소
//   POST ?fn=report  {kind:'post'|'comment', id}   서로 다른 회원 3명이 신고하면 자동으로 숨김
//   POST ?fn=delete  {kind:'post'|'comment', id}   글쓴이 본인 또는 관리자
//   POST ?fn=nick    {nick}
import postgres from "npm:postgres@3.4.4";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 3 });
const auth = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, { auth: { persistSession: false } });
const PAGE = 20;
const LIMIT = { postDay: 5, commentDay: 40, gapSec: 20, links: 3, reportHide: 3 };
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "content-type, authorization",
};
const out = (body: unknown, status = 200, cache = 0) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json; charset=utf-8", "Cache-Control": cache ? `public, max-age=${cache}` : "no-store" },
  });

async function userOf(req: Request) {
  const h = req.headers.get("authorization") ?? "";
  const token = h.startsWith("Bearer ") ? h.slice(7) : "";
  if (!token || token.split(".").length !== 3) return null;
  const { data, error } = await auth.auth.getUser(token);
  return error ? null : data.user;
}

// 보이지 않는 글자·연속 빈 줄 정리
const tidy = (s: unknown, max: number) =>
  typeof s === "string" ? s.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F​-‏‪-‮⁦-⁩]/g, "").replace(/\r\n?/g, "\n").replace(/\n{4,}/g, "\n\n\n").trim().slice(0, max) : "";
const linkCount = (s: string) => (s.match(/https?:\/\/|www\./gi) ?? []).length;
const BAD = /(카지노|토토사이트|바카라|슬롯사이트|대출\s*문의|불법\s*대출|성인\s*용품|야동|텔레그램\s*@)/i;
const NICK = /^[0-9A-Za-z가-힣_.\- ]{2,12}$/;
const KINDS = ["tip", "idea", "question"];
const defaultNick = (uid: string) => "회원" + uid.replace(/-/g, "").slice(-4).toUpperCase();
const nickOf = (nick: string | null, uid: string) => nick || defaultNick(uid);

async function setNick(uid: string, raw: unknown): Promise<string | null> {
  const nick = tidy(raw, 12);
  if (!nick) return null;
  if (!NICK.test(nick) || BAD.test(nick) || /관리자|운영자|스킬북/.test(nick)) return "별명은 2~12자 한글·영문·숫자로 정해 주세요. (관리자·운영자·스킬북은 못 써요)";
  const [dup] = await sql`select 1 from skillbook.members where lower(nick) = lower(${nick}) and user_id <> ${uid}`;
  if (dup) return "이미 다른 회원이 쓰는 별명이에요.";
  await sql`update skillbook.members set nick = ${nick} where user_id = ${uid}`;
  return null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  const u = new URL(req.url);
  const fn = u.searchParams.get("fn") ?? "";
  try {
    if (req.method === "GET") {
      const user = await userOf(req);
      const uid = user?.id ?? null;
      if (fn === "list") {
        const kind = KINDS.includes(u.searchParams.get("kind") ?? "") ? u.searchParams.get("kind") : null;
        const skill = Number(u.searchParams.get("skill")) || null;
        const before = Number(u.searchParams.get("before")) || null;
        const rows = await sql`
          select p.id, p.kind, p.title, left(p.body, 140) as preview, p.created_at, p.skill_id, s.name as skill_name,
                 coalesce(m.nick, '') as nick, p.user_id,
                 (select count(*) from skillbook.post_likes l where l.post_id = p.id)::int as likes,
                 (select count(*) from skillbook.comments c where c.post_id = p.id and not c.hidden)::int as comments,
                 coalesce(m.is_admin, false) as by_admin
          from skillbook.posts p
          left join skillbook.skills s on s.id = p.skill_id
          left join skillbook.members m on m.user_id = p.user_id
          where not p.hidden
            and (${kind}::text is null or p.kind = ${kind})
            and (${skill}::bigint is null or p.skill_id = ${skill})
            and (${before}::bigint is null or p.id < ${before})
          order by p.id desc limit ${PAGE + 1}`;
        const more = rows.length > PAGE;
        const posts = rows.slice(0, PAGE).map((r) => ({ ...r, nick: nickOf(r.nick, r.user_id), mine: r.user_id === uid, user_id: undefined }));
        let skill_name: string | null = null;
        if (skill) { const [k] = await sql`select name from skillbook.skills where id = ${skill}`; skill_name = k?.name ?? null; }
        return out({ posts, more, skill_name }, 200, uid ? 0 : 30);
      }
      if (fn === "post") {
        const id = Number(u.searchParams.get("id"));
        if (!Number.isSafeInteger(id) || id <= 0) return out({ error: "글 번호가 이상해요" }, 400);
        const admin = uid ? (await sql`select skillbook.is_admin(${uid}) as a`)[0].a : false;
        const [p] = await sql`
          select p.id, p.kind, p.title, p.body, p.created_at, p.edited_at, p.skill_id, s.name as skill_name, s.ko_summary as skill_ko,
                 p.user_id, coalesce(m.nick, '') as nick, coalesce(m.is_admin, false) as by_admin, p.hidden,
                 (select count(*) from skillbook.post_likes l where l.post_id = p.id)::int as likes,
                 exists (select 1 from skillbook.post_likes l where l.post_id = p.id and l.user_id = ${uid}) as liked
          from skillbook.posts p
          left join skillbook.skills s on s.id = p.skill_id
          left join skillbook.members m on m.user_id = p.user_id
          where p.id = ${id}`;
        if (!p || (p.hidden && !admin)) return out({ error: "없거나 지워진 글이에요" }, 404);
        const cs = await sql`
          select c.id, c.body, c.created_at, c.user_id, coalesce(m.nick, '') as nick, coalesce(m.is_admin, false) as by_admin
          from skillbook.comments c left join skillbook.members m on m.user_id = c.user_id
          where c.post_id = ${id} and not c.hidden order by c.id limit 300`;
        const post = { ...p, nick: nickOf(p.nick, p.user_id), mine: p.user_id === uid, user_id: undefined };
        const comments = cs.map((c) => ({ ...c, nick: nickOf(c.nick, c.user_id), mine: c.user_id === uid, user_id: undefined }));
        return out({ post, comments, admin }, 200, uid ? 0 : 20);
      }
      if (fn === "me") {
        if (!uid) return out({ error: "로그인이 필요해요" }, 401);
        const [m] = await sql`select nick, is_admin from skillbook.members where user_id = ${uid}`;
        if (!m) return out({ error: "회원이 아니에요" }, 403);
        return out({ nick: nickOf(m.nick, uid), has_nick: !!m.nick, admin: !!m.is_admin });
      }
      return out({ error: "fn은 list, post, me 중 하나예요" }, 400);
    }

    if (req.method !== "POST") return out({ error: "안 되는 방법이에요" }, 405);
    const user = await userOf(req);
    if (!user) return out({ error: "로그인이 필요해요" }, 401);
    const [me] = await sql`select user_id, is_admin from skillbook.members where user_id = ${user.id}`;
    if (!me) return out({ error: "회원만 쓸 수 있어요" }, 403);
    const admin = !!me.is_admin;
    const b = await req.json().catch(() => ({}));

    if (fn === "nick") {
      const why = await setNick(user.id, b?.nick);
      if (why) return out({ error: why }, 400);
      return out({ ok: true });
    }
    if (fn === "write" || fn === "comment") {
      if (b?.nick) { const why = await setNick(user.id, b.nick); if (why) return out({ error: why }, 400); }
      const [q] = await sql`select
          (select count(*) from skillbook.posts where user_id = ${user.id} and created_at > now() - interval '1 day')::int as pd,
          (select count(*) from skillbook.comments where user_id = ${user.id} and created_at > now() - interval '1 day')::int as cd,
          greatest((select max(created_at) from skillbook.posts where user_id = ${user.id}),
                   (select max(created_at) from skillbook.comments where user_id = ${user.id})) > now() - make_interval(secs => ${LIMIT.gapSec}) as tooSoon`;
      if (!admin && q.toosoon) return out({ error: "조금만 쉬었다가 다시 올려 주세요. (20초)" }, 429);
      if (fn === "write") {
        if (!admin && q.pd >= LIMIT.postDay) return out({ error: "글은 하루에 5개까지 올릴 수 있어요. 내일 다시 써 주세요." }, 429);
        const kind = KINDS.includes(b?.kind) ? b.kind : "tip";
        const title = tidy(b?.title, 80).replace(/\n/g, " "), body = tidy(b?.body, 3000);
        if (title.length < 2) return out({ error: "제목을 2자 이상 써 주세요." }, 400);
        if (body.length < 5) return out({ error: "내용을 5자 이상 써 주세요." }, 400);
        if (BAD.test(title + body)) return out({ error: "광고나 불법 정보로 보이는 낱말이 있어 올릴 수 없어요." }, 400);
        if (!admin && linkCount(body) > LIMIT.links) return out({ error: "링크는 글 하나에 3개까지 넣을 수 있어요." }, 400);
        let skill = Number(b?.skill_id) || null;
        if (skill) { const [k] = await sql`select 1 from skillbook.skills where id = ${skill}`; if (!k) skill = null; }
        const [r] = await sql`insert into skillbook.posts (user_id, kind, skill_id, title, body) values (${user.id}, ${kind}, ${skill}, ${title}, ${body}) returning id`;
        return out({ id: r.id });
      }
      if (!admin && q.cd >= LIMIT.commentDay) return out({ error: "댓글은 하루에 40개까지 달 수 있어요." }, 429);
      const pid = Number(b?.post_id), body = tidy(b?.body, 1000);
      if (!Number.isSafeInteger(pid) || pid <= 0) return out({ error: "글 번호가 이상해요" }, 400);
      if (!body) return out({ error: "댓글 내용을 써 주세요." }, 400);
      if (BAD.test(body)) return out({ error: "광고나 불법 정보로 보이는 낱말이 있어 올릴 수 없어요." }, 400);
      if (!admin && linkCount(body) > 2) return out({ error: "댓글에는 링크를 2개까지 넣을 수 있어요." }, 400);
      const [p] = await sql`select 1 from skillbook.posts where id = ${pid} and not hidden`;
      if (!p) return out({ error: "없거나 지워진 글이에요" }, 404);
      const [r] = await sql`insert into skillbook.comments (post_id, user_id, body) values (${pid}, ${user.id}, ${body}) returning id`;
      return out({ id: r.id });
    }
    if (fn === "like") {
      const pid = Number(b?.post_id);
      if (!Number.isSafeInteger(pid) || pid <= 0) return out({ error: "글 번호가 이상해요" }, 400);
      const [p] = await sql`select 1 from skillbook.posts where id = ${pid} and not hidden`;
      if (!p) return out({ error: "없거나 지워진 글이에요" }, 404);
      const del = await sql`delete from skillbook.post_likes where post_id = ${pid} and user_id = ${user.id} returning 1`;
      if (!del.length) await sql`insert into skillbook.post_likes (post_id, user_id) values (${pid}, ${user.id}) on conflict do nothing`;
      const [c] = await sql`select count(*)::int as n from skillbook.post_likes where post_id = ${pid}`;
      return out({ likes: c.n, liked: !del.length });
    }
    if (fn === "report" || fn === "delete") {
      const kind = b?.kind === "comment" ? "comment" : b?.kind === "post" ? "post" : null;
      const id = Number(b?.id);
      if (!kind || !Number.isSafeInteger(id) || id <= 0) return out({ error: "값이 이상해요" }, 400);
      const [t] = kind === "post"
        ? await sql`select user_id from skillbook.posts where id = ${id}`
        : await sql`select user_id from skillbook.comments where id = ${id}`;
      if (!t) return out({ error: "없거나 지워진 글이에요" }, 404);
      if (fn === "delete") {
        if (t.user_id !== user.id && !admin) return out({ error: "내가 쓴 글만 지울 수 있어요" }, 403);
        if (kind === "post") await sql`update skillbook.posts set hidden = true, hidden_why = ${admin && t.user_id !== user.id ? "관리자" : "본인"} where id = ${id}`;
        else await sql`update skillbook.comments set hidden = true where id = ${id}`;
        return out({ ok: true });
      }
      if (t.user_id === user.id) return out({ error: "내 글은 신고할 수 없어요" }, 400);
      await sql`insert into skillbook.reports (kind, target_id, user_id) values (${kind}, ${id}, ${user.id}) on conflict do nothing`;
      const [c] = await sql`select count(*)::int as n from skillbook.reports where kind = ${kind} and target_id = ${id}`;
      if (admin || c.n >= LIMIT.reportHide) {
        if (kind === "post") await sql`update skillbook.posts set hidden = true, hidden_why = ${admin ? "관리자" : "신고"} where id = ${id}`;
        else await sql`update skillbook.comments set hidden = true where id = ${id}`;
      }
      return out({ ok: true });
    }
    return out({ error: "fn은 write, comment, like, report, delete, nick 중 하나예요" }, 400);
  } catch (e) {
    console.error(e);
    return out({ error: "잠시 뒤 다시 시도해 주세요" }, 500);
  }
});

// 카카오 "연결 해제 웹훅" 받는 곳 (Supabase Edge Function: kakao-unlink, verify_jwt false)
// 회원이 카카오 쪽에서 스킬북 연결을 끊거나(UNLINK_FROM_APPS), 카카오 계정을 탈퇴하면(ACCOUNT_DELETE 등)
// 카카오가 GET 또는 POST로 app_id, user_id(카카오 회원번호), referrer_type 을 보내 준다.
// 머리글 Authorization: KakaoAK {대표 어드민 키} 로 진짜 카카오인지 확인한다 (비밀값 KAKAO_ADMIN_KEY).
// 처리:
//   - 카카오 말고 다른 로그인(이메일·구글·네이버)도 묶여 있으면 → 카카오 로그인 연결만 지운다.
//   - 카카오로만 가입한 회원이면 → 회원 탈퇴 처리 (글·댓글은 숨기고, 개인 기록은 지우고, 계정 삭제).
//   - 관리자 계정은 계정을 지우지 않고 카카오 연결만 지운다.
// 카카오 규칙: 무슨 일이 있어도 3초 안에 200으로 답한다.
import postgres from "npm:postgres@3.4.4";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL")!, { prepare: false, max: 2 });
const KEY = Deno.env.get("KAKAO_ADMIN_KEY") ?? "";
const APP_ID = Deno.env.get("KAKAO_APP_ID") ?? "1680202";
const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const ok = () => new Response("OK", { status: 200 });

async function log(kakao_id: string | null, reason: string | null, action: string) {
  try { await sql`insert into skillbook.kakao_unlinks (kakao_id, reason, action) values (${kakao_id}, ${reason}, ${action})`; }
  catch (e) { console.error("log failed", e); }
}

async function params(req: Request): Promise<URLSearchParams> {
  const q = new URL(req.url).searchParams;
  if (req.method !== "POST") return q;
  const ct = req.headers.get("content-type") ?? "";
  const text = await req.text();
  let body = new URLSearchParams();
  if (ct.includes("json")) { try { body = new URLSearchParams(Object.entries(JSON.parse(text)).map(([k, v]) => [k, String(v)])); } catch { /* 무시 */ } }
  else body = new URLSearchParams(text);
  for (const [k, v] of q) if (!body.has(k)) body.set(k, v);
  return body;
}

async function handle(p: URLSearchParams) {
  let photos: string[] = [];
  const kakaoId = p.get("user_id"), reason = p.get("referrer_type");
  if (!kakaoId || (p.get("app_id") && p.get("app_id") !== APP_ID)) return log(kakaoId, reason, "bad_request");

  await sql.begin(async (tx) => {
    const [idt] = await tx`select user_id from auth.identities where provider = 'kakao' and provider_id = ${kakaoId} limit 1`;
    if (!idt) { await tx`insert into skillbook.kakao_unlinks (kakao_id, reason, action) values (${kakaoId}, ${reason}, 'not_found')`; return; }
    const uid = idt.user_id as string;
    const [{ others }] = await tx`select count(*)::int others from auth.identities where user_id = ${uid} and provider <> 'kakao'`;
    const [adm] = await tx`select is_admin from skillbook.members where user_id = ${uid}`;

    if (others > 0 || adm?.is_admin) {
      await tx`delete from auth.identities where provider = 'kakao' and provider_id = ${kakaoId}`;
      await tx`insert into skillbook.kakao_unlinks (kakao_id, reason, action) values (${kakaoId}, ${reason}, 'identity_removed')`;
      return;
    }
    // 카카오로만 가입한 회원 → 탈퇴 처리 (올린 사진은 계정을 지운 뒤 저장소에서도 지운다)
    photos = (await tx`select path from skillbook.images where user_id = ${uid}`).map((r) => r.path as string);
    await tx`update skillbook.posts set hidden = true where user_id = ${uid}`;
    await tx`update skillbook.comments set hidden = true where user_id = ${uid}`;
    for (const t of ["saved", "follows", "post_likes", "ratings", "connector_keys", "detail_requests", "skill_requests", "reports", "images"])
      await tx.unsafe(`delete from skillbook.${t} where user_id = $1`, [uid]);
    await tx`delete from auth.users where id = ${uid}`;   // members·로그인 기록은 함께 지워짐
    await tx`insert into skillbook.kakao_unlinks (kakao_id, reason, action) values (${kakaoId}, ${reason}, 'member_deleted')`;
  });
  if (photos.length) {
    const { error } = await admin.storage.from("community").remove(photos);
    if (error) console.error("photo remove", error);
  }
}

Deno.serve(async (req) => {
  try {
    const auth = req.headers.get("authorization") ?? "";
    const p = await params(req);
    if (!KEY) { await log(p.get("user_id"), p.get("referrer_type"), "no_key_set"); return ok(); }
    if (auth !== `KakaoAK ${KEY}`) { await log(p.get("user_id"), p.get("referrer_type"), "bad_key"); return ok(); }
    await handle(p);
  } catch (e) {
    console.error("kakao-unlink", e);
    await log(null, null, "error");
  }
  return ok();
});

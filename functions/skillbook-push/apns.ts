// 아이폰 앱 알림(APNs, 애플 알림 서버). 비밀값 APNS_KEY_ID·APNS_TEAM_ID·APNS_P8(.p8 파일 내용 전체)이 있어야 보냄.
// 앱 기기 토큰은 push_subs.endpoint 에 "apns:<토큰>" 으로 저장된다 (웹 푸시 구독과 같은 표).
const KID = Deno.env.get("APNS_KEY_ID"), TEAM = Deno.env.get("APNS_TEAM_ID"), P8 = Deno.env.get("APNS_P8");
const TOPIC = "kr.sollabs.skillbook";
export const apnsReady = () => !!(KID && TEAM && P8);
const b64u = (x: string | Uint8Array) => {
  const s = typeof x === "string" ? new TextEncoder().encode(x) : x;
  return btoa(String.fromCharCode(...s)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
};
let key: CryptoKey | null = null, jwt = "", jwtAt = 0;
async function bearer() {
  if (jwt && Date.now() - jwtAt < 40 * 60e3) return jwt; // 애플 토큰은 20~60분마다 새로
  if (!key) {
    const der = Uint8Array.from(atob(P8!.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "")), (c) => c.charCodeAt(0));
    key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  }
  const head = b64u(JSON.stringify({ alg: "ES256", kid: KID })), body = b64u(JSON.stringify({ iss: TEAM, iat: Math.floor(Date.now() / 1000) }));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(head + "." + body)));
  jwt = `${head}.${body}.${b64u(sig)}`; jwtAt = Date.now();
  return jwt;
}
// 돌려주는 값: 200 성공, 410·400(BadDeviceToken) 이면 토큰을 지워야 함, 그 밖은 잠깐 실패
export async function apnsSend(token: string, m: { title: string; body: string; url?: string; tag?: string }) {
  if (!apnsReady()) return 0;
  const r = await fetch(`https://api.push.apple.com/3/device/${token}`, {
    method: "POST",
    headers: {
      authorization: "bearer " + await bearer(), "apns-topic": TOPIC, "apns-push-type": "alert", "apns-priority": "10",
      ...(m.tag ? { "apns-collapse-id": m.tag.slice(0, 64) } : {}),
    },
    body: JSON.stringify({ aps: { alert: { title: m.title, body: m.body }, sound: "default" }, url: m.url }),
  });
  if (!r.ok) console.error("apns", r.status, (await r.text()).slice(0, 200));
  return r.status;
}

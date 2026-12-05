# AI 커넥터 (시험판)

Supabase Edge Function `skillbook-mcp` 의 원본이에요. 배포는 Supabase에 직접 해요 (이 폴더는 기록용).

- 주소: `https://pqqkugazcwmscwcoviww.supabase.co/functions/v1/skillbook-mcp?key=bsb_...`
- 열쇠는 사이트 `내 정보 > AI 커넥터`에서 받아요. DB(`skillbook.connector_keys`)에는 해시만 저장해요.
- 쓸 수 있는 회원: 무료 체험 중이거나 프로 결제 회원 (`skillbook.connector_ok`)
- 도구: `search_skills`, `list_topics`, `weekly_ranking`, `skill_detail` (모두 읽기 전용)
- 열쇠는 주소의 `?key=`, `Authorization: Bearer bsb_...`, `X-API-Key` 중 하나로 받아요.

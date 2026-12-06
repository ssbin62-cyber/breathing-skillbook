# AI 커넥터 (시험판)

Supabase Edge Function `skillbook-mcp` 의 원본이에요. 배포는 Supabase에 직접 해요 (이 폴더는 기록용).

- 주소: `https://pqqkugazcwmscwcoviww.supabase.co/functions/v1/skillbook-mcp?key=bsb_...`
- 열쇠는 사이트 `내 정보 > AI 커넥터`에서 받아요. DB(`skillbook.connector_keys`)에는 해시만 저장해요.
- 쓸 수 있는 회원: 무료 체험 중이거나 프로 결제 회원 (`skillbook.connector_ok`)
- 도구: `recommend_skills`, `search_skills`, `list_topics`, `weekly_ranking`, `skill_detail`, `use_skill` (모두 읽기 전용)
- `use_skill`: 스킬 원본(SKILL.md, 라이선스 확인된 public 스킬만)을 부를 때마다 GitHub에서 받아 준다(DB `skillbook.skill_files`에 24시간 보관). 스킬을 사용자 쪽에 설치하지 않으므로 회원 기간이 끝나면 바로 못 쓴다
- 열쇠는 주소의 `?key=`, `Authorization: Bearer bsb_...`, `X-API-Key` 중 하나로 받아요.

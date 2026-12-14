# AI 커넥터

Supabase Edge Function `skillbook-mcp` 의 원본이에요. 배포는 Supabase에 직접 해요 (이 폴더는 기록용, verify_jwt 끔).

- 주소 (모든 회원 같음): `https://pqqkugazcwmscwcoviww.supabase.co/functions/v1/skillbook-mcp`
- 인증: Supabase Auth의 **OAuth 2.1 서버** (대시보드 Authentication > OAuth Server 켜기, 동적 클라이언트 등록 켜기, Authorization Path = `/oauth.html`).
  AI가 처음 연결할 때 401 + `WWW-Authenticate`로 `/.well-known/oauth-protected-resource`를 알려 주면, AI가 스킬북 로그인 화면(`oauth.html`)을 띄우고 연결마다 따로 토큰을 받아요 (짧은 토큰 + 자동 갱신).
- 규칙 (`sql/connector_oauth.sql`): 스킬북 아이디 하나는 **AI 서비스마다 연결 1개**. 서비스는 OAuth 클라이언트의 돌아갈 주소(redirect_uri) 도메인으로 구분해요 (claude / chatgpt / gemini / 그 밖은 도메인).
  같은 서비스에 새로 연결하면 그 서비스의 이전 연결(auth.sessions)은 지워져 바로 못 써요. 다른 서비스끼리는 함께 써요. 하루 사용량 상한은 없어요.
- 쓸 수 있는 회원: 무료 체험 중이거나 프로 결제 회원 (`skillbook.connector_ok`, 도구 부를 때마다 확인). 관리자(`is_admin`)는 항상 통과.
- 사이트 내 정보: `?fn=status`(연결 목록), `?fn=disconnect`(연결 끊기)
- 도구 13개: `recommend_skills`, `my_skills`, `search_skills`, `ai_skill_pack`, `list_topics`, `weekly_ranking`, `skill_detail`, `use_skill` (읽기), `save_skill`, `my_shop` (쓰기, 지우거나 덮어쓸 수 있어 destructiveHint), `upcoming_deadlines`, `filing_roadmap` (쓰기: 마감·진행 기록), `request_skill` (쓰기, 바깥 GitHub 검색)
- `use_skill`: 스킬북 제작 스킬은 `skillbook.own_files`에서, 남의 공개 스킬(라이선스 확인된 public)은 **스킬북이 미리 검토한 사본**만 준다 (`skillbook.skill_files`, verdict = 'ok'). 커넥터는 GitHub에 가지 않는다.
  사본은 검토기 `functions/skillbook-copy`(2분마다)가 원본을 한 번 받아 규칙 검사 + AI 검토 후 고정 보관한다. 사본이 없으면 `skillbook.copy_wanted`에 검토 요청만 넣는다 (`sql/skill_copies.sql`). 회원 기간이 끝나면 바로 못 쓴다
- 도구 결과에는 AI에게 행동을 지시하는 문장이나 다른 도구와 상관없는 알림을 붙이지 않는다 (Claude 공식 목록 심사 기준). 다가오는 마감은 `my_shop`·`upcoming_deadlines`·`filing_roadmap` 결과에만 정보로 보인다
- 도메인 주소 `https://mcp.sollabs.kr`: `mcp-proxy/`(Netlify)가 이 함수로 중계한다. 비밀값 `MCP_SHOW_PUBLIC=1`을 넣으면 사이트 안내도 새 주소로 바뀐다
- 예전 `?key=bsb_...` 주소 방식(`skillbook.connector_keys`)은 0.4.0부터 쓰지 않아요.

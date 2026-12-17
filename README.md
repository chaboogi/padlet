# MINDLET

Next.js(App Router) · Supabase · Vercel 기반 단일 메모 보드입니다. 주소를 아는 사람은 누구나 메모를 보고 쓸 수 있고, 작성자는 4자리 암호로, 관리자는 별도 로그인으로 삭제합니다.

## 로컬 실행

1. 프로젝트 폴더를 열고 `node -v`, `npm -v`로 버전을 확인합니다(Node.js 22 이상 권장).
2. `npm ci`
3. `cp .env.example .env.local` 후 본인의 Supabase 값을 입력합니다.
4. 관리자 암호 해시 생성 (출력 값을 `ADMIN_PASSWORD_HASH`에 입력):
   ```bash
   node -e "require('bcryptjs').hash(process.argv[1], 12).then(console.log)" "원하는-관리자-암호"
   ```
   Vercel 환경 변수에 넣을 때 `$` 문자가 문제되면 값을 따옴표로 감싸지 말고 그대로 붙여 넣으세요(`.env.local`에서는 `\$`로 이스케이프하거나 따옴표 사용).
5. 세션 비밀값 생성 (`ADMIN_SESSION_SECRET`, 32자 이상 필수):
   ```bash
   node -e "console.log(require('crypto').randomBytes(48).toString('base64url'))"
   ```
6. Supabase SQL Editor에서 DB 상태에 맞는 SQL을 실행합니다.
   - **신규 빈 DB**: `schema.sql`
   - **기존 DB(데이터 보존)**: `migration.sql` — 파일 상단의 적용 전제조건과 0단계 확인 쿼리를 먼저 확인하세요. 기존 `memos.password_hash`는 `memo_credentials`로 이전·검증된 뒤 제거됩니다.
7. `npm run dev` → http://localhost:3000

환경 변수가 누락되거나 형식이 잘못되면 서버 로그에 변수 **이름**만 표시됩니다.

## 환경 변수 (5개)

| 이름 | 용도 |
| --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` | 프로젝트 URL |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | 브라우저 공개 조회용 |
| `SUPABASE_SECRET_KEY` | 서버 전용(작성·삭제·RPC) |
| `ADMIN_PASSWORD_HASH` | 관리자 암호 bcrypt 해시 |
| `ADMIN_SESSION_SECRET` | 관리자 세션 HMAC 키(32자 이상) |

레거시 `NEXT_PUBLIC_SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`는 사용하지 않습니다.

## Vercel 배포

1. GitHub 저장소를 Vercel 프로젝트로 가져옵니다.
2. Project Settings → Environment Variables에 위 5개를 Production/Preview에 등록합니다. 비밀 3개에는 `NEXT_PUBLIC_`을 붙이지 않습니다.
3. 배포 후 메모 작성 → 삭제 → 관리자 로그인/삭제를 확인합니다.

## 보안 구조

- 브라우저: Publishable key로 공개 컬럼(`id,title,content,color,position,created_at,updated_at`)만 조회.
- 서버(Secret key, `server-only`): 작성·암호 검증·삭제·관리자 기능·요청 제한.
- RLS 활성화 + 명시적 GRANT/REVOKE. `memo_credentials`, `admin_sessions`, `rate_limits`와 서버 전용 RPC는 일반 사용자 접근 불가.
- 메모+해시는 `create_memo_with_credentials` RPC로 원자적 저장(SECURITY INVOKER, `service_role`만 실행).
- 요청 제한(Supabase 테이블 + 원자적 RPC, bcrypt 실행 전 확인, 저장소 오류 시 거부): 작성 IP당 10분 20회 / 삭제 요청 IP당 10분 30회 / 메모+IP별 삭제 실패 10분 5회 / 관리자 로그인 실패 IP당 15분 5회. 고정 윈도우 방식이라 경계 시점에 짧게 최대 2배 버스트가 가능합니다.
- 클라이언트 IP: Vercel에서는 Vercel이 직접 설정하는 `x-vercel-forwarded-for`를 사용합니다([문서](https://vercel.com/docs/headers/request-headers)). Vercel 밖에서는 헤더를 신뢰하지 않고 단일 식별자를 사용합니다.
- 상태 변경 API는 `Origin` 헤더와 실제 요청 URL의 Origin을 비교하며, 없거나 다르면 403.
- 관리자 세션: 무작위 토큰(쿠키) → HMAC 검증값+만료(8시간)만 DB 저장, 요청마다 검증, 로그아웃 시 폐기. 쿠키는 `HttpOnly; SameSite=Strict; Path=/`(+프로덕션 `Secure`).

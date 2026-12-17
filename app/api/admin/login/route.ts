import { NextResponse } from "next/server";
import {
  ADMIN_COOKIE,
  ADMIN_SESSION_SECONDS,
  adminCookieOptions,
  createAdminSession,
} from "@/lib/adminSession";
import { verifyPassword } from "@/lib/password";
import {
  LIMITS,
  checkOrigin,
  errorResponse,
  getClientIp,
  hitLimit,
  isBlocked,
  rateLimited,
  readJson,
} from "@/lib/security";

export const runtime = "nodejs";

export async function POST(request: Request) {
  const originError = checkOrigin(request);
  if (originError) return originError;

  try {
    const ip = getClientIp(request);
    if (!ip) return errorResponse("허용되지 않은 요청입니다.", 403);

    const failLimit = LIMITS.adminFail(ip);
    if (await isBlocked(failLimit)) return rateLimited();

    const body = await readJson(request);
    if (!body || typeof body.password !== "string" || body.password.length > 200) {
      return errorResponse("잘못된 요청입니다.", 400);
    }

    const adminHash = process.env.ADMIN_PASSWORD_HASH;
    if (!adminHash) {
      console.error("ADMIN_PASSWORD_HASH 환경 변수가 설정되지 않았습니다.");
      return errorResponse("관리자 설정을 확인해 주세요.", 500);
    }

    if (!(await verifyPassword(body.password, adminHash))) {
      await hitLimit(failLimit);
      return errorResponse("관리자 비밀번호가 일치하지 않습니다.", 401);
    }

    const token = await createAdminSession();
    const response = NextResponse.json({ ok: true });
    response.cookies.set(ADMIN_COOKIE, token, adminCookieOptions(ADMIN_SESSION_SECONDS));
    return response;
  } catch (error) {
    console.error("POST /api/admin/login", error);
    return errorResponse("관리자 로그인에 실패했습니다.", 500);
  }
}

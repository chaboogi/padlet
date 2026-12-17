import { NextResponse } from "next/server";
import { ADMIN_COOKIE, adminCookieOptions, revokeAdminSession } from "@/lib/adminSession";
import { checkOrigin } from "@/lib/security";

export const runtime = "nodejs";

export async function POST(request: Request) {
  const originError = checkOrigin(request);
  if (originError) return originError;

  let failed = false;
  try {
    await revokeAdminSession();
  } catch (error) {
    console.error("POST /api/admin/logout", error);
    failed = true;
  }

  const response = failed
    ? NextResponse.json({ error: "로그아웃 처리 중 오류가 발생했습니다." }, { status: 500 })
    : NextResponse.json({ ok: true });
  response.cookies.set(ADMIN_COOKIE, "", adminCookieOptions(0));
  return response;
}

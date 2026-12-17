import "server-only";

import { createHmac } from "node:crypto";
import { NextResponse } from "next/server";
import { getSupabaseAdmin } from "@/lib/supabaseAdmin";

export const MEMO_COLORS = [
  "#fef3c7",
  "#dbeafe",
  "#dcfce7",
  "#fce7f3",
  "#f3e8ff",
  "#fed7aa",
  "#e0f2fe",
  "#fae8ff",
] as const;

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_RE.test(value);
}

export function errorResponse(
  message: string,
  status: number,
  headers?: Record<string, string>,
) {
  return NextResponse.json({ error: message }, { status, headers });
}

export const GENERIC_ERROR = "요청을 처리하지 못했습니다. 잠시 후 다시 시도해 주세요.";

export const rateLimited = () =>
  errorResponse("요청이 너무 많습니다. 잠시 후 다시 시도해 주세요.", 429, {
    "Retry-After": "600",
  });

/**
 * 상태 변경 요청의 Origin을 실제 요청 URL의 Origin과 비교한다.
 * Origin 헤더가 없거나 다르면 거부한다. 별도 환경 변수는 사용하지 않는다.
 */
export function isSameOrigin(request: Request) {
  const origin = request.headers.get("origin");
  if (!origin || origin === "null") return false;
  try {
    return new URL(origin).origin === new URL(request.url).origin;
  } catch {
    return false;
  }
}

export function checkOrigin(request: Request) {
  return isSameOrigin(request)
    ? null
    : errorResponse("허용되지 않은 요청입니다.", 403);
}

export async function readJson(request: Request): Promise<Record<string, unknown> | null> {
  try {
    const body: unknown = await request.json();
    if (body && typeof body === "object" && !Array.isArray(body)) {
      return body as Record<string, unknown>;
    }
    return null;
  } catch {
    return null;
  }
}

/**
 * Vercel은 x-vercel-forwarded-for를 직접 설정하고 외부에서 들어온 값을 전달하지 않는다
 * (https://vercel.com/docs/headers/request-headers). Vercel 밖에서는 클라이언트가
 * 헤더를 위조할 수 있으므로 신뢰하지 않고 고정 식별자를 사용한다.
 */
export function getClientIp(request: Request): string | null {
  if (!process.env.VERCEL) return "local";
  const raw =
    request.headers.get("x-vercel-forwarded-for") ??
    request.headers.get("x-real-ip") ??
    request.headers.get("x-forwarded-for");
  const ip = raw?.split(",")[0]?.trim();
  return ip ? ip : null;
}

export function sessionSecret() {
  const secret = process.env.ADMIN_SESSION_SECRET;
  if (!secret || secret.length < 32) {
    throw new Error("ADMIN_SESSION_SECRET 환경 변수를 32자 이상으로 설정해 주세요.");
  }
  return secret;
}

export function hmac(value: string) {
  return createHmac("sha256", sessionSecret()).update(value).digest("hex");
}

export type Limit = { key: string; limit: number; windowSeconds: number };

export const LIMITS = {
  create: (ip: string): Limit => ({
    key: `memo-create:${hmac(ip)}`,
    limit: 20,
    windowSeconds: 600,
  }),
  delete: (ip: string): Limit => ({
    key: `memo-delete:${hmac(ip)}`,
    limit: 30,
    windowSeconds: 600,
  }),
  deleteFail: (memoId: string, ip: string): Limit => ({
    key: `memo-delete-fail:${memoId}:${hmac(ip)}`,
    limit: 5,
    windowSeconds: 600,
  }),
  adminFail: (ip: string): Limit => ({
    key: `admin-login-fail:${hmac(ip)}`,
    limit: 5,
    windowSeconds: 900,
  }),
};

/** 호출 1회를 기록하고 허용 여부를 반환한다. 저장소 오류는 예외로 전파한다(fail closed). */
export async function hitLimit({ key, limit, windowSeconds }: Limit) {
  const { data, error } = await getSupabaseAdmin().rpc("rate_limit_hit", {
    p_key: key,
    p_limit: limit,
    p_window_seconds: windowSeconds,
  });
  if (error) throw error;
  return data === true;
}

/** 기록하지 않고 이미 한도에 도달했는지만 확인한다. */
export async function isBlocked({ key, limit, windowSeconds }: Limit) {
  const { data, error } = await getSupabaseAdmin().rpc("rate_limit_blocked", {
    p_key: key,
    p_limit: limit,
    p_window_seconds: windowSeconds,
  });
  if (error) throw error;
  return data === true;
}

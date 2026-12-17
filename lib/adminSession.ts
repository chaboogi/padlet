import "server-only";

import { randomBytes } from "node:crypto";
import { cookies } from "next/headers";
import { getSupabaseAdmin } from "@/lib/supabaseAdmin";
import { hmac } from "@/lib/security";

export const ADMIN_COOKIE = "mindlet_admin";
export const ADMIN_SESSION_SECONDS = 60 * 60 * 8;

export function adminCookieOptions(maxAge: number) {
  return {
    httpOnly: true,
    secure: process.env.NODE_ENV === "production",
    sameSite: "strict" as const,
    path: "/",
    maxAge,
  };
}

/** 무작위 토큰을 만들고, DB에는 HMAC 검증값과 만료시간만 저장한다. */
export async function createAdminSession() {
  const token = randomBytes(32).toString("base64url");
  const supabase = getSupabaseAdmin();

  await supabase
    .from("admin_sessions")
    .delete()
    .lt("expires_at", new Date().toISOString());

  const { error } = await supabase.from("admin_sessions").insert({
    token_hash: hmac(token),
    expires_at: new Date(Date.now() + ADMIN_SESSION_SECONDS * 1000).toISOString(),
  });
  if (error) throw error;
  return token;
}

export async function isAdminRequest() {
  try {
    const token = (await cookies()).get(ADMIN_COOKIE)?.value;
    if (!token || token.length > 128) return false;

    const { data, error } = await getSupabaseAdmin()
      .from("admin_sessions")
      .select("token_hash")
      .eq("token_hash", hmac(token))
      .gt("expires_at", new Date().toISOString())
      .maybeSingle();
    if (error) throw error;
    return Boolean(data);
  } catch (error) {
    console.error("admin session check failed", error);
    return false;
  }
}

export async function revokeAdminSession() {
  const token = (await cookies()).get(ADMIN_COOKIE)?.value;
  if (!token || token.length > 128) return;
  const { error } = await getSupabaseAdmin()
    .from("admin_sessions")
    .delete()
    .eq("token_hash", hmac(token));
  if (error) throw error;
}

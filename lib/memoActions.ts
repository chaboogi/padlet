import "server-only";

import { NextResponse } from "next/server";
import { isAdminRequest } from "@/lib/adminSession";
import { hashPassword, isFourDigitPassword, verifyPassword } from "@/lib/password";
import {
  GENERIC_ERROR,
  LIMITS,
  MEMO_COLORS,
  checkOrigin,
  errorResponse,
  getClientIp,
  hitLimit,
  isBlocked,
  isUuid,
  rateLimited,
  readJson,
} from "@/lib/security";
import { getSupabaseAdmin } from "@/lib/supabaseAdmin";

const TITLE_MAX = 80;
const CONTENT_MAX = 2000;

export async function createMemo(request: Request) {
  const originError = checkOrigin(request);
  if (originError) return originError;

  try {
    const ip = getClientIp(request);
    if (!ip) return errorResponse("허용되지 않은 요청입니다.", 403);
    if (!(await hitLimit(LIMITS.create(ip)))) return rateLimited();

    const body = await readJson(request);
    if (!body) return errorResponse("잘못된 요청입니다.", 400);

    const title = typeof body.title === "string" ? body.title.trim() : "";
    const content = typeof body.content === "string" ? body.content.trim() : "";

    if (!title || !content) {
      return errorResponse("제목과 내용을 모두 입력해 주세요.", 400);
    }
    if (title.length > TITLE_MAX || content.length > CONTENT_MAX) {
      return errorResponse("메모가 허용된 길이를 초과했습니다.", 400);
    }
    if (!isFourDigitPassword(body.password)) {
      return errorResponse("삭제 비밀번호는 숫자 4자리여야 합니다.", 400);
    }

    let color: string;
    if (body.color === undefined || body.color === null || body.color === "") {
      color = MEMO_COLORS[Math.floor(Math.random() * MEMO_COLORS.length)];
    } else if (
      typeof body.color === "string" &&
      (MEMO_COLORS as readonly string[]).includes(body.color)
    ) {
      color = body.color;
    } else {
      return errorResponse("허용되지 않은 색상입니다.", 400);
    }

    const passwordHash = await hashPassword(body.password);
    const { data, error } = await getSupabaseAdmin().rpc(
      "create_memo_with_credentials",
      {
        p_title: title,
        p_content: content,
        p_color: color,
        p_password_hash: passwordHash,
      },
    );
    if (error) throw error;

    return NextResponse.json({ memo: data }, { status: 201 });
  } catch (error) {
    console.error("createMemo", error);
    return errorResponse("메모를 저장하지 못했습니다.", 500);
  }
}

export async function deleteMemoWithPassword(request: Request, id: unknown) {
  const originError = checkOrigin(request);
  if (originError) return originError;

  try {
    const ip = getClientIp(request);
    if (!ip) return errorResponse("허용되지 않은 요청입니다.", 403);
    if (!(await hitLimit(LIMITS.delete(ip)))) return rateLimited();

    const body = await readJson(request);
    const password = body?.password;
    const memoId = id ?? body?.id;
    if (!body || !isUuid(memoId) || !isFourDigitPassword(password)) {
      return errorResponse("메모와 숫자 4자리 비밀번호를 확인해 주세요.", 400);
    }

    const failLimit = LIMITS.deleteFail(memoId, ip);
    if (await isBlocked(failLimit)) return rateLimited();

    const supabase = getSupabaseAdmin();
    const { data: credential, error: readError } = await supabase
      .from("memo_credentials")
      .select("password_hash")
      .eq("memo_id", memoId)
      .maybeSingle();
    if (readError) throw readError;

    const matches = credential
      ? await verifyPassword(password, credential.password_hash)
      : false;

    if (!matches) {
      await hitLimit(failLimit);
      return credential
        ? errorResponse("삭제 비밀번호가 일치하지 않습니다.", 403)
        : errorResponse("메모를 찾을 수 없습니다.", 404);
    }

    const { error: deleteError } = await supabase
      .from("memos")
      .delete()
      .eq("id", memoId);
    if (deleteError) throw deleteError;

    return NextResponse.json({ ok: true });
  } catch (error) {
    console.error("deleteMemoWithPassword", error);
    return errorResponse("메모를 삭제하지 못했습니다.", 500);
  }
}

export async function adminListMemos() {
  if (!(await isAdminRequest())) {
    return errorResponse("관리자 인증이 필요합니다.", 401);
  }
  try {
    const { data, error } = await getSupabaseAdmin()
      .from("memos")
      .select("id,title,content,color,position,created_at,updated_at")
      .order("created_at", { ascending: false });
    if (error) throw error;
    return NextResponse.json({ memos: data ?? [] });
  } catch (error) {
    console.error("adminListMemos", error);
    return errorResponse(GENERIC_ERROR, 500);
  }
}

export async function adminDeleteMemo(request: Request, id: unknown) {
  const originError = checkOrigin(request);
  if (originError) return originError;
  if (!(await isAdminRequest())) {
    return errorResponse("관리자 인증이 필요합니다.", 401);
  }

  let memoId = id;
  if (memoId === undefined) {
    const body = await readJson(request);
    memoId = body?.id;
  }
  if (!isUuid(memoId)) return errorResponse("잘못된 요청입니다.", 400);

  try {
    const { error } = await getSupabaseAdmin().from("memos").delete().eq("id", memoId);
    if (error) throw error;
    return NextResponse.json({ ok: true });
  } catch (error) {
    console.error("adminDeleteMemo", error);
    return errorResponse("메모를 강제 삭제하지 못했습니다.", 500);
  }
}

export async function adminDeleteAll(request: Request) {
  const originError = checkOrigin(request);
  if (originError) return originError;
  if (!(await isAdminRequest())) {
    return errorResponse("관리자 인증이 필요합니다.", 401);
  }

  try {
    const { error } = await getSupabaseAdmin()
      .from("memos")
      .delete()
      .not("id", "is", null);
    if (error) throw error;
    return NextResponse.json({ ok: true });
  } catch (error) {
    console.error("adminDeleteAll", error);
    return errorResponse("전체 메모를 삭제하지 못했습니다.", 500);
  }
}

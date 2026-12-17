import { adminDeleteMemo } from "@/lib/memoActions";

export const runtime = "nodejs";

export async function POST(request: Request) {
  return adminDeleteMemo(request, undefined);
}

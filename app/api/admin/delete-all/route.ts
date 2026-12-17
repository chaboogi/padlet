import { adminDeleteAll } from "@/lib/memoActions";

export const runtime = "nodejs";

export async function POST(request: Request) {
  return adminDeleteAll(request);
}

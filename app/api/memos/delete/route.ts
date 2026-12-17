import { deleteMemoWithPassword } from "@/lib/memoActions";

export const runtime = "nodejs";

export async function POST(request: Request) {
  return deleteMemoWithPassword(request, undefined);
}

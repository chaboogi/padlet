-- MINDLET 신규(빈) DB용 초기화 SQL
-- 기존 데이터가 있는 DB에는 migration.sql을 사용하세요.
-- Supabase SQL Editor에서 한 번에 실행합니다. 샘플 데이터는 넣지 않습니다.

create extension if not exists pgcrypto;

-- 1. 테이블 -------------------------------------------------------------

create table if not exists public.memos (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(title) between 1 and 80),
  content text not null check (char_length(content) between 1 and 2000),
  color text not null default '#fef3c7' check (char_length(color) > 0),
  position integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 작성자 암호 해시(bcrypt). 공개 테이블과 분리되어 서버 역할만 접근한다.
create table if not exists public.memo_credentials (
  memo_id uuid primary key references public.memos(id) on delete cascade,
  password_hash text not null
);

-- 관리자 세션: 원본 토큰 대신 HMAC 검증값과 만료시간만 저장한다.
create table if not exists public.admin_sessions (
  token_hash text primary key,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
create index if not exists admin_sessions_expires_at_idx
  on public.admin_sessions (expires_at);

-- 요청 제한 카운터(고정 윈도우).
create table if not exists public.rate_limits (
  key text not null,
  window_start timestamptz not null,
  count integer not null default 0,
  primary key (key, window_start)
);
create index if not exists rate_limits_window_start_idx
  on public.rate_limits (window_start);

create index if not exists memos_created_at_idx
  on public.memos (created_at desc);
create index if not exists memos_position_idx
  on public.memos (position asc, created_at desc);

-- 2. 트리거 / 함수 -------------------------------------------------------
-- 아래 함수는 모두 SECURITY INVOKER(기본값)이다. 호출자인 service_role이
-- 테이블 권한을 직접 가지므로 SECURITY DEFINER가 필요하지 않다.

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists memos_set_updated_at on public.memos;
create trigger memos_set_updated_at
before update on public.memos
for each row
execute function public.set_updated_at();

-- 메모와 암호 해시를 하나의 함수 호출(단일 트랜잭션)로 저장한다.
create or replace function public.create_memo_with_credentials(
  p_title text,
  p_content text,
  p_password_hash text,
  p_color text default '#fef3c7'
)
returns public.memos
language plpgsql
set search_path = public
as $$
declare
  inserted_memo public.memos;
begin
  if char_length(p_title) < 1 or char_length(p_title) > 80 then
    raise exception 'Invalid title length';
  end if;

  if char_length(p_content) < 1 or char_length(p_content) > 2000 then
    raise exception 'Invalid content length';
  end if;

  if p_password_hash is null or char_length(p_password_hash) < 50 then
    raise exception 'Invalid password hash';
  end if;

  insert into public.memos (title, content, color, position)
  values (p_title, p_content, coalesce(nullif(p_color, ''), '#fef3c7'), 0)
  returning * into inserted_memo;

  insert into public.memo_credentials (memo_id, password_hash)
  values (inserted_memo.id, p_password_hash);

  return inserted_memo;
end;
$$;

-- 요청 1회를 기록하고 한도 이내이면 true를 반환한다(원자적 upsert).
create or replace function public.rate_limit_hit(
  p_key text,
  p_limit integer,
  p_window_seconds integer
)
returns boolean
language plpgsql
set search_path = public
as $$
declare
  w timestamptz;
  c integer;
begin
  w := to_timestamp(
    floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds
  );

  insert into public.rate_limits as r (key, window_start, count)
  values (p_key, w, 1)
  on conflict (key, window_start) do update set count = r.count + 1
  returning r.count into c;

  if random() < 0.02 then
    delete from public.rate_limits where window_start < now() - interval '1 day';
  end if;

  return c <= p_limit;
end;
$$;

-- 기록 없이 현재 윈도우에서 한도에 도달했는지만 확인한다.
create or replace function public.rate_limit_blocked(
  p_key text,
  p_limit integer,
  p_window_seconds integer
)
returns boolean
language sql
stable
set search_path = public
as $$
  select coalesce(
    (
      select r.count >= p_limit
      from public.rate_limits r
      where r.key = p_key
        and r.window_start = to_timestamp(
          floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds
        )
    ),
    false
  );
$$;

-- 3. RLS / 권한 ----------------------------------------------------------
-- anon, authenticated, service_role은 API 키가 아니라 데이터베이스 역할 이름이다.

alter table public.memos enable row level security;
alter table public.memo_credentials enable row level security;
alter table public.admin_sessions enable row level security;
alter table public.rate_limits enable row level security;

-- 기존에 남아 있을 수 있는 정책을 모두 제거한 뒤 필요한 정책만 다시 만든다.
do $$
declare
  p record;
begin
  for p in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename in ('memos', 'memo_credentials', 'admin_sessions', 'rate_limits')
  loop
    execute format('drop policy %I on %I.%I', p.policyname, p.schemaname, p.tablename);
  end loop;
end;
$$;

-- 앱 테이블에 대한 기존 권한을 회수하고 필요한 권한만 부여한다.
revoke all on table public.memos,
                    public.memo_credentials,
                    public.admin_sessions,
                    public.rate_limits
from public, anon, authenticated;

grant select on table public.memos to anon, authenticated;
grant select, insert, update, delete on table public.memos,
                                              public.memo_credentials,
                                              public.admin_sessions,
                                              public.rate_limits
to service_role;

-- 공개 조회 정책만 존재한다. memo_credentials, admin_sessions, rate_limits에는
-- 일반 사용자용 정책이 없으므로 RLS와 GRANT 양쪽에서 접근이 차단된다.
create policy "Public memos are readable"
on public.memos
for select
to anon, authenticated
using (true);

-- 서버 전용 RPC: service_role만 실행할 수 있다.
revoke all on function public.create_memo_with_credentials(text, text, text, text),
                       public.rate_limit_hit(text, integer, integer),
                       public.rate_limit_blocked(text, integer, integer)
from public, anon, authenticated;

grant execute on function public.create_memo_with_credentials(text, text, text, text),
                          public.rate_limit_hit(text, integer, integer),
                          public.rate_limit_blocked(text, integer, integer)
to service_role;

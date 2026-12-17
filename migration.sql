-- MINDLET 기존 DB 마이그레이션 SQL (데이터 보존)
--
-- [적용 전제조건]
--  1. 먼저 DB 백업(또는 Supabase 백업/브랜치)을 만든다.
--  2. 아래 "0단계 확인 쿼리"를 먼저 단독으로 실행해 결과를 확인한다.
--     - public.memos.id가 uuid 타입이어야 한다.
--     - 기존 해시가 memos.password_hash에 있는지, memo_credentials에 있는지 확인한다.
--  3. 이 앱의 memos 테이블을 쓰는 다른 서비스가 없어야 한다(공개 해시 컬럼을 제거한다).
--  4. 1단계 이후는 하나의 트랜잭션이다. 검증에 실패하면 예외로 전체가 롤백된다.
--
-- 이 파일은 신규 빈 DB에도 다시 실행할 수 있다(idempotent).
-- 실제 구조를 확인하지 않고 실행하지 마세요.

-- 0단계: 확인 쿼리 (읽기 전용, 별도로 먼저 실행) -------------------------
-- select column_name, data_type, is_nullable, column_default
--   from information_schema.columns
--  where table_schema = 'public' and table_name in ('memos', 'memo_credentials')
--  order by table_name, ordinal_position;
-- select count(*) as memos_total from public.memos;
-- select policyname, tablename, cmd, roles from pg_policies where schemaname = 'public';
-- select grantee, table_name, privilege_type from information_schema.role_table_grants
--  where table_schema = 'public' and table_name in ('memos', 'memo_credentials');
-- -- memos.password_hash가 있다면:
-- select count(*) filter (where password_hash is null) as missing_hash,
--        count(*) as total from public.memos;

begin;

create extension if not exists pgcrypto;

-- 1단계: 필요한 컬럼과 비공개 테이블 ---------------------------------------
do $$
begin
  if (select data_type from information_schema.columns
       where table_schema = 'public' and table_name = 'memos' and column_name = 'id') <> 'uuid' then
    raise exception 'public.memos.id must be uuid; aborting migration';
  end if;
end;
$$;

alter table public.memos add column if not exists title text;
alter table public.memos add column if not exists content text;
alter table public.memos add column if not exists color text not null default '#fef3c7';
alter table public.memos add column if not exists position integer not null default 0;
alter table public.memos add column if not exists created_at timestamptz not null default now();
alter table public.memos add column if not exists updated_at timestamptz not null default now();
alter table public.memos alter column color set default '#fef3c7';

create table if not exists public.memo_credentials (
  memo_id uuid primary key references public.memos(id) on delete cascade,
  password_hash text not null
);

create table if not exists public.admin_sessions (
  token_hash text primary key,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
create index if not exists admin_sessions_expires_at_idx
  on public.admin_sessions (expires_at);

create table if not exists public.rate_limits (
  key text not null,
  window_start timestamptz not null,
  count integer not null default 0,
  primary key (key, window_start)
);
create index if not exists rate_limits_window_start_idx
  on public.rate_limits (window_start);

create index if not exists memos_created_at_idx on public.memos (created_at desc);
create index if not exists memos_position_idx on public.memos (position asc, created_at desc);

-- 2단계: 기존 공개 해시를 memo_credentials로 이전하고 검증한 뒤 제거 -----------
do $$
declare
  missing bigint;
  mismatched bigint;
  without_hash bigint;
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'memos' and column_name = 'password_hash'
  ) then
    execute $q$
      insert into public.memo_credentials (memo_id, password_hash)
      select id, password_hash from public.memos where password_hash is not null
      on conflict (memo_id) do nothing
    $q$;

    -- 누락 검증: 해시가 있는데 credentials에 없는 메모
    execute $q$
      select count(*) from public.memos m
      where m.password_hash is not null
        and not exists (select 1 from public.memo_credentials c where c.memo_id = m.id)
    $q$ into missing;

    -- 불일치 검증: 이미 credentials가 있었지만 해시가 다른 메모(덮어쓰지 않음)
    execute $q$
      select count(*) from public.memos m
      join public.memo_credentials c on c.memo_id = m.id
      where m.password_hash is not null and c.password_hash <> m.password_hash
    $q$ into mismatched;

    if missing > 0 or mismatched > 0 then
      raise exception 'Hash migration verification failed: missing=%, mismatched=%', missing, mismatched;
    end if;

    execute 'select count(*) from public.memos where password_hash is null' into without_hash;
    if without_hash > 0 then
      raise notice '% memo(s) had no password hash; only admins can delete them.', without_hash;
    end if;

    -- 컬럼 삭제로 NOT NULL/CHECK 등 기존 제약 충돌도 함께 해소된다.
    alter table public.memos drop column password_hash;
  end if;
end;
$$;

-- 중복 검증: memo_id는 기본키이므로 중복될 수 없다. 고아 행이 없는지도 확인한다.
do $$
begin
  if exists (
    select 1 from public.memo_credentials c
    where not exists (select 1 from public.memos m where m.id = c.memo_id)
  ) then
    raise exception 'Orphan rows found in memo_credentials';
  end if;
end;
$$;

-- 3단계: 함수 / RLS / 권한 (schema.sql과 동일)
-- 트리거 / 함수 -------------------------------------------------------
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

commit;

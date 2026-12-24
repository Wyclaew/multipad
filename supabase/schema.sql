-- MultiPad Zero-Knowledge Vault Schema (Production Hardened)
-- Run this script in the Supabase SQL Editor (Dashboard -> SQL Editor -> New Query)

-- 1. Extensions
create extension if not exists "uuid-ossp";
create extension if not exists "pgcrypto";

-- 1b. Internal secret store (zero RLS policies => inaccessible to anon/authenticated)
create table if not exists public.app_internal_secrets (
  secret_name text primary key,
  secret_value bytea not null,
  created_at timestamp with time zone default timezone('utc'::text, now()) not null
);

alter table public.app_internal_secrets enable row level security;
revoke all on table public.app_internal_secrets from anon, authenticated, public;

insert into public.app_internal_secrets (secret_name, secret_value)
values ('salt_enumeration_pepper', gen_random_bytes(32))
on conflict (secret_name) do nothing;

-- 1c. AAL2 MFA Enforcement Helper
-- Requires aal2 whenever auth.uid() has at least one verified MFA factor enrolled.
create or replace function public.is_aal_satisfied()
returns boolean
language sql
stable
security definer
set search_path = public, auth
as $$
  select (
    auth.uid() is not null
    and (
      coalesce(auth.jwt()->>'aal', 'aal1') = 'aal2'
      or not exists (
        select 1
        from auth.mfa_factors
        where user_id = auth.uid()
          and status = 'verified'
      )
    )
  );
$$;

grant execute on function public.is_aal_satisfied() to authenticated;

-- 2. User Profiles Table (Stores user public salt for PBKDF2/Argon2 key derivation)
create table if not exists public.user_profiles (
  id uuid references auth.users on delete cascade primary key,
  email text not null unique,
  master_salt text not null,
  created_at timestamp with time zone default timezone('utc'::text, now()) not null
);

-- Indices for fast user lookups
create index if not exists idx_user_profiles_email on public.user_profiles(lower(email));

-- Enable RLS for user_profiles
alter table public.user_profiles enable row level security;

create policy "Users can read own profile"
  on public.user_profiles for select
  using (auth.uid() = id and public.is_aal_satisfied());

create policy "Users can insert own profile"
  on public.user_profiles for insert
  with check (auth.uid() = id and public.is_aal_satisfied());

create policy "Users can update own profile"
  on public.user_profiles for update
  using (auth.uid() = id and public.is_aal_satisfied())
  with check (auth.uid() = id and public.is_aal_satisfied());

-- 3. Security Definer RPC Function to retrieve public salt by email before authentication.
-- Hardened with explicit search_path and constant-shape synthetic Argon2id salt fallback
-- so unauthenticated callers cannot enumerate registered email addresses.
create or replace function public.get_user_salt(lookup_email text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_clean_email text := lower(trim(coalesce(lookup_email, '')));
  found_salt text;
  v_pepper bytea;
  v_fake_bytes bytea;
begin
  if length(v_clean_email) = 0 then
    return null;
  end if;

  select master_salt into found_salt
  from public.user_profiles
  where lower(email) = v_clean_email
  limit 1;

  if found_salt is not null then
    return found_salt;
  end if;

  -- Anti-enumeration: derive a deterministic synthetic Argon2id salt indistinguishable
  -- from a real user's master_salt so login timing and response shape do not leak existence.
  select secret_value into v_pepper
  from public.app_internal_secrets
  where secret_name = 'salt_enumeration_pepper'
  limit 1;

  if v_pepper is null then
    v_pepper := gen_random_bytes(32);
    insert into public.app_internal_secrets (secret_name, secret_value)
    values ('salt_enumeration_pepper', v_pepper)
    on conflict (secret_name) do nothing;
    select secret_value into v_pepper
    from public.app_internal_secrets
    where secret_name = 'salt_enumeration_pepper'
    limit 1;
  end if;

  v_fake_bytes := hmac(convert_to(v_clean_email, 'utf8'), v_pepper, 'sha256');
  return 'v2:argon2id:m19456:t2:p1:' || replace(encode(v_fake_bytes, 'base64'), E'\n', '');
end;
$$;

grant execute on function public.get_user_salt(text) to anon, authenticated;

-- 4. Vault Items Table (Stores ONLY zero-knowledge encrypted blobs)
-- The server NEVER sees note titles, plaintexts, or passwords.
create table if not exists public.vault_items (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users on delete cascade not null,
  item_type text not null default 'note', -- 'note', 'credential', 'card', 'secret'
  encrypted_payload text not null,       -- AES-256-GCM ciphertext (Base64)
  iv text not null,                      -- AES-GCM Initialization Vector (Base64)
  mac text not null,                     -- AES-GCM Authentication Tag (Base64)
  is_deleted boolean default false,      -- Soft delete tombstone for sync
  client_updated_at timestamp with time zone not null,
  created_at timestamp with time zone default timezone('utc'::text, now()) not null,
  updated_at timestamp with time zone default timezone('utc'::text, now()) not null
);

-- Indices for performance
create index if not exists idx_vault_items_user on public.vault_items(user_id);
create index if not exists idx_vault_items_updated on public.vault_items(user_id, updated_at desc);

-- Enable RLS for vault_items
alter table public.vault_items enable row level security;

create policy "Users can read own vault items"
  on public.vault_items for select
  using (auth.uid() = user_id and public.is_aal_satisfied());

create policy "Users can insert own vault items"
  on public.vault_items for insert
  with check (auth.uid() = user_id and public.is_aal_satisfied());

create policy "Users can update own vault items"
  on public.vault_items for update
  using (auth.uid() = user_id and public.is_aal_satisfied())
  with check (auth.uid() = user_id and public.is_aal_satisfied());

create policy "Users can delete own vault items"
  on public.vault_items for delete
  using (auth.uid() = user_id and public.is_aal_satisfied());

-- 5. Enable Supabase Realtime for instant synchronization across devices
alter publication supabase_realtime add table public.vault_items;

-- 6. Vault Attachments Table (Zero-Knowledge Encrypted File Blobs)
-- Plaintext attachment bytes and master keys NEVER leave the client.
create table if not exists public.vault_attachments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users on delete cascade not null,
  item_id uuid references public.vault_items(id) on delete cascade not null,
  file_name text not null,
  mime_type text not null,
  size_bytes bigint not null default 0,
  sha256 text not null,
  ciphertext text not null,
  iv text not null,
  mac text not null,
  is_deleted boolean not null default false,
  created_at timestamp with time zone not null,
  updated_at timestamp with time zone default timezone('utc'::text, now()) not null
);

create index if not exists idx_vault_attachments_user on public.vault_attachments(user_id);
create index if not exists idx_vault_attachments_item on public.vault_attachments(user_id, item_id);

alter table public.vault_attachments enable row level security;

create policy "Users can read own vault attachments"
  on public.vault_attachments for select
  using (auth.uid() = user_id and public.is_aal_satisfied());

create policy "Users can insert own vault attachments"
  on public.vault_attachments for insert
  with check (auth.uid() = user_id and public.is_aal_satisfied());

create policy "Users can update own vault attachments"
  on public.vault_attachments for update
  using (auth.uid() = user_id and public.is_aal_satisfied())
  with check (auth.uid() = user_id and public.is_aal_satisfied());

create policy "Users can delete own vault attachments"
  on public.vault_attachments for delete
  using (auth.uid() = user_id and public.is_aal_satisfied());

alter publication supabase_realtime add table public.vault_attachments;

-- 7. Connected Devices & Per-Device Session Management
create table if not exists public.user_devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users on delete cascade not null,
  device_id text not null,
  session_id uuid,
  device_name text not null,
  platform text not null,
  app_version text not null default '',
  is_revoked boolean not null default false,
  revoked_at timestamp with time zone,
  last_seen_at timestamp with time zone default timezone('utc'::text, now()) not null,
  created_at timestamp with time zone default timezone('utc'::text, now()) not null,
  unique (user_id, device_id)
);

create index if not exists idx_user_devices_user on public.user_devices(user_id, last_seen_at desc);

alter table public.user_devices enable row level security;

-- Direct INSERT/UPDATE/DELETE policies are intentionally omitted so a revoked device
-- with a still-valid short-lived JWT cannot un-revoke or delete its own row.
-- All mutations MUST go through hardened SECURITY DEFINER RPCs below.
drop policy if exists "Users can insert own devices" on public.user_devices;
drop policy if exists "Users can update own devices" on public.user_devices;
drop policy if exists "Users can delete own devices" on public.user_devices;

create policy "Users can read own devices"
  on public.user_devices for select
  using (auth.uid() = user_id and public.is_aal_satisfied());

-- Hardened SECURITY DEFINER RPC: registers/updates current device and binds server-derived JWT session_id.
create or replace function public.register_user_device(
  p_device_id text,
  p_device_name text,
  p_platform text,
  p_app_version text default ''
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_session_id uuid;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;
  if not public.is_aal_satisfied() then
    raise exception 'MFA (aal2) required';
  end if;
  if p_device_id is null or length(trim(p_device_id)) = 0 then
    raise exception 'Invalid device_id';
  end if;

  begin
    v_session_id := nullif(auth.jwt()->>'session_id', '')::uuid;
  exception when others then
    v_session_id := null;
  end;

  -- Reject registration if the caller's own session_id is already revoked
  if v_session_id is not null and exists (
    select 1 from public.user_devices
    where user_id = v_uid
      and session_id = v_session_id
      and is_revoked = true
  ) then
    raise exception 'Session has been revoked';
  end if;

  insert into public.user_devices (
    user_id, device_id, session_id, device_name, platform, app_version,
    is_revoked, revoked_at, last_seen_at
  )
  values (
    v_uid,
    trim(p_device_id),
    v_session_id,
    coalesce(nullif(trim(p_device_name), ''), 'MultiPad Device'),
    coalesce(nullif(trim(p_platform), ''), 'unknown'),
    coalesce(trim(p_app_version), ''),
    false,
    null,
    timezone('utc'::text, now())
  )
  on conflict (user_id, device_id) do update
    set session_id = excluded.session_id,
        device_name = excluded.device_name,
        platform = excluded.platform,
        app_version = excluded.app_version,
        is_revoked = false,
        revoked_at = null,
        last_seen_at = timezone('utc'::text, now())
    where not public.user_devices.is_revoked
       or (
         excluded.session_id is not null
         and public.user_devices.session_id is not null
         and public.user_devices.session_id is distinct from excluded.session_id
       );
end;
$$;

grant execute on function public.register_user_device(text, text, text, text) to authenticated;

-- Hardened SECURITY DEFINER RPC: revokes a specific device owned by auth.uid() and best-effort removes its auth.sessions row.
create or replace function public.revoke_user_session(target_device_id text)
returns boolean
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_caller_session_id uuid;
  v_target_session_id uuid;
  v_updated integer := 0;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;
  if not public.is_aal_satisfied() then
    raise exception 'MFA (aal2) required';
  end if;
  if target_device_id is null or length(trim(target_device_id)) = 0 then
    return false;
  end if;

  begin
    v_caller_session_id := nullif(auth.jwt()->>'session_id', '')::uuid;
  exception when others then
    v_caller_session_id := null;
  end;

  if v_caller_session_id is not null and exists (
    select 1 from public.user_devices
    where user_id = v_uid
      and session_id = v_caller_session_id
      and is_revoked = true
  ) then
    raise exception 'Caller session has been revoked';
  end if;

  select session_id into v_target_session_id
  from public.user_devices
  where user_id = v_uid
    and device_id = trim(target_device_id)
  limit 1;

  update public.user_devices
  set is_revoked = true,
      revoked_at = timezone('utc'::text, now())
  where user_id = v_uid
    and device_id = trim(target_device_id);

  get diagnostics v_updated = row_count;

  if v_target_session_id is not null then
    begin
      delete from auth.sessions
      where id = v_target_session_id
        and user_id = v_uid;
    exception when others then
      -- Best-effort: is_revoked = true guarantees client-side revocation even if auth.sessions delete is restricted.
      null;
    end;
  end if;

  return v_updated > 0;
end;
$$;

grant execute on function public.revoke_user_session(text) to authenticated;

-- Hardened SECURITY DEFINER RPC: marks all other devices for auth.uid() as revoked.
create or replace function public.revoke_other_user_sessions(p_current_device_id text)
returns integer
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_caller_session_id uuid;
  v_updated integer := 0;
  v_rec record;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;
  if not public.is_aal_satisfied() then
    raise exception 'MFA (aal2) required';
  end if;
  if p_current_device_id is null or length(trim(p_current_device_id)) = 0 then
    raise exception 'Invalid current_device_id';
  end if;

  begin
    v_caller_session_id := nullif(auth.jwt()->>'session_id', '')::uuid;
  exception when others then
    v_caller_session_id := null;
  end;

  if v_caller_session_id is not null and exists (
    select 1 from public.user_devices
    where user_id = v_uid
      and session_id = v_caller_session_id
      and is_revoked = true
  ) then
    raise exception 'Caller session has been revoked';
  end if;

  for v_rec in
    select session_id from public.user_devices
    where user_id = v_uid
      and device_id <> trim(p_current_device_id)
      and session_id is not null
  loop
    begin
      delete from auth.sessions
      where id = v_rec.session_id
        and user_id = v_uid;
    exception when others then
      null;
    end;
  end loop;

  update public.user_devices
  set is_revoked = true,
      revoked_at = timezone('utc'::text, now())
  where user_id = v_uid
    and device_id <> trim(p_current_device_id);

  get diagnostics v_updated = row_count;
  return v_updated;
end;
$$;

grant execute on function public.revoke_other_user_sessions(text) to authenticated;

alter publication supabase_realtime add table public.user_devices;

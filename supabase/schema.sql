-- MultiPad Zero-Knowledge Vault Schema (Production Hardened)
-- Run this script in the Supabase SQL Editor (Dashboard -> SQL Editor -> New Query)

-- 1. UUID Extension
create extension if not exists "uuid-ossp";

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
  using (auth.uid() = id);

create policy "Users can insert own profile"
  on public.user_profiles for insert
  with check (auth.uid() = id);

create policy "Users can update own profile"
  on public.user_profiles for update
  using (auth.uid() = id);

-- 3. Security Definer RPC Function to retrieve public salt by email before authentication
-- Since master_salt is cryptographically public (non-secret), this allows
-- deriving the zero-knowledge auth key without exposing any other profile data.
create or replace function public.get_user_salt(lookup_email text)
returns text
language plpgsql
security definer
as $$
declare
  found_salt text;
begin
  select master_salt into found_salt
  from public.user_profiles
  where lower(email) = lower(trim(lookup_email))
  limit 1;
  return found_salt;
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
  using (auth.uid() = user_id);

create policy "Users can insert own vault items"
  on public.vault_items for insert
  with check (auth.uid() = user_id);

create policy "Users can update own vault items"
  on public.vault_items for update
  using (auth.uid() = user_id);

create policy "Users can delete own vault items"
  on public.vault_items for delete
  using (auth.uid() = user_id);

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
  using (auth.uid() = user_id);

create policy "Users can insert own vault attachments"
  on public.vault_attachments for insert
  with check (auth.uid() = user_id);

create policy "Users can update own vault attachments"
  on public.vault_attachments for update
  using (auth.uid() = user_id);

create policy "Users can delete own vault attachments"
  on public.vault_attachments for delete
  using (auth.uid() = user_id);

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

create policy "Users can read own devices"
  on public.user_devices for select
  using (auth.uid() = user_id);

create policy "Users can insert own devices"
  on public.user_devices for insert
  with check (auth.uid() = user_id);

create policy "Users can update own devices"
  on public.user_devices for update
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

create policy "Users can delete own devices"
  on public.user_devices for delete
  using (auth.uid() = user_id);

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
  if p_device_id is null or length(trim(p_device_id)) = 0 then
    raise exception 'Invalid device_id';
  end if;

  begin
    v_session_id := nullif(auth.jwt()->>'session_id', '')::uuid;
  exception when others then
    v_session_id := null;
  end;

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
  v_target_session_id uuid;
  v_updated integer := 0;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;
  if target_device_id is null or length(trim(target_device_id)) = 0 then
    return false;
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

alter publication supabase_realtime add table public.user_devices;

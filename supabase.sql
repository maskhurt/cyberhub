-- Run once in Supabase → SQL Editor
create table public.members (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('expert','company')),
  name text not null check (length(name) between 1 and 80),
  whatsapp text not null unique check (whatsapp ~ '^[0-9]{10,15}$'),
  email text check (email is null or length(email) <= 120),
  country text check (length(country) <= 60),
  specialty text check (length(specialty) <= 60),
  detail text check (length(detail) <= 60),
  about text check (length(about) <= 500),
  consent boolean not null check (consent),
  status text not null default 'new' check (status in ('new','added')),
  created_at timestamptz not null default now());
alter table public.members enable row level security;

create table public.admins (user_id uuid primary key references auth.users on delete cascade);
alter table public.admins enable row level security;
create policy "see own admin row" on public.admins for select to authenticated using (user_id = auth.uid());

create function public.is_admin() returns boolean language sql security definer set search_path = public stable as
$$ select exists (select 1 from public.admins where user_id = auth.uid()) $$;

-- Anyone can register (insert only). Only admins can read, edit or delete.
create policy "anyone can register" on public.members for insert to anon, authenticated with check (status = 'new');
create policy "admin read"   on public.members for select to authenticated using (public.is_admin());
create policy "admin update" on public.members for update to authenticated using (public.is_admin());
create policy "admin delete" on public.members for delete to authenticated using (public.is_admin());

-- After creating YOUR user in Authentication → Users, make it the admin:
-- insert into public.admins select id from auth.users where email = 'you@example.com';

-- Flood guard: at most 20 sign-ups per minute site-wide (stops bots hammering the form)
create function public.throttle_members() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.members where created_at > now() - interval '1 minute') >= 20 then
    raise exception 'Too many registrations, try again shortly' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger members_throttle before insert on public.members for each row execute function public.throttle_members();

-- First-admin self-setup: the first signed-in account to call this becomes admin; it does nothing once an admin exists.
create function public.claim_first_admin() returns boolean language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return false; end if;
  if exists (select 1 from public.admins) then return false; end if;
  insert into public.admins (user_id) values (auth.uid());
  return true;
end $$;
revoke execute on function public.claim_first_admin() from public, anon;
grant execute on function public.claim_first_admin() to authenticated;

-- ===== Members page + private owner contact =====
-- Members opt in to the public Members page
alter table public.members add column show_public boolean not null default false;

-- Site settings (the owner's WhatsApp number lives here, never in the web pages)
create table public.settings (key text primary key, value text not null);
alter table public.settings enable row level security;
create policy "admin manages settings" on public.settings for all to authenticated using (public.is_admin()) with check (public.is_admin());
insert into public.settings (key, value) values ('contact_whatsapp', '254757805692');  -- change with: update public.settings set value='2547XXXXXXXX' where key='contact_whatsapp';

-- Fetched only when someone taps a "Chat" button
create function public.get_contact() returns text language sql security definer set search_path = public stable as
$$ select value from public.settings where key = 'contact_whatsapp' $$;

-- Public list: opted-in experts only; no WhatsApp numbers, no emails
create function public.public_members() returns table (name text, country text, specialty text, about text, joined timestamptz)
language sql security definer set search_path = public stable as
$$ select name, country, specialty, left(about, 160), created_at from public.members where kind = 'expert' and show_public order by created_at desc limit 500 $$;

revoke execute on function public.get_contact() from public;
revoke execute on function public.public_members() from public;
grant execute on function public.get_contact() to anon, authenticated;
grant execute on function public.public_members() to anon, authenticated;

-- =====================================================================
-- UPDATE 2: member dashboards (WhatsApp number + password, no email), admin uploads, posts
-- (already applied to the cyberhub-inc project; included so a fresh project can be rebuilt)
-- =====================================================================
create extension if not exists pgcrypto with schema extensions;

alter table public.members
  add column pw_hash text,
  add column failed_attempts int not null default 0,
  add column locked_until timestamptz,
  add column last_login timestamptz,
  add column skills text check (skills is null or length(skills) <= 200),
  add column link text check (link is null or (length(link) <= 200 and link ~* '^https?://')),
  add column member_no int generated always as identity;

drop policy "anyone can register" on public.members;
drop function public.claim_first_admin();

create table public.posts (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(title) between 1 and 120),
  body text check (body is null or length(body) <= 1000),
  kind text not null default 'announcement' check (kind in ('poster','announcement','event','resource')),
  audience text not null default 'members' check (audience in ('public','members')),
  file_path text, file_name text, event_date date,
  pinned boolean not null default false,
  created_at timestamptz not null default now());
alter table public.posts enable row level security;
create policy "public posts are readable" on public.posts for select to anon, authenticated using (audience = 'public');
create policy "admin manages posts" on public.posts for all to authenticated using (public.is_admin()) with check (public.is_admin());

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
 ('media','media',true,10485760, array['image/png','image/jpeg','image/webp','image/gif','application/pdf',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'])
on conflict (id) do nothing;
create policy "admin uploads media" on storage.objects for insert to authenticated with check (bucket_id = 'media' and public.is_admin());
create policy "admin updates media" on storage.objects for update to authenticated using (bucket_id = 'media' and public.is_admin());
create policy "admin deletes media" on storage.objects for delete to authenticated using (bucket_id = 'media' and public.is_admin());
create policy "admin lists media"   on storage.objects for select to authenticated using (bucket_id = 'media' and public.is_admin());

create function public.register_member(p_kind text, p_name text, p_whatsapp text, p_password text, p_email text, p_country text,
  p_specialty text, p_detail text, p_about text, p_show_public boolean) returns text
language plpgsql security definer set search_path = public, extensions as $$
begin
  if length(coalesce(p_password,'')) < 6 or length(p_password) > 72 then
    raise exception 'Password must be 6 to 72 characters' using errcode = 'P0003';
  end if;
  insert into public.members (kind, name, whatsapp, email, country, specialty, detail, about, consent, show_public, pw_hash)
  values (p_kind, trim(p_name), p_whatsapp, nullif(trim(p_email),''), nullif(trim(p_country),''), nullif(trim(p_specialty),''),
          nullif(trim(p_detail),''), nullif(trim(p_about),''), true, coalesce(p_show_public,false) and p_kind = 'expert',
          crypt(p_password, gen_salt('bf')));
  return coalesce((select value from public.settings where key = 'group_link'), '');
end $$;

create function public._verify_member(p_whatsapp text, p_password text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare m public.members;
begin
  select * into m from public.members where whatsapp = p_whatsapp;
  if not found or m.pw_hash is null then perform crypt('x', gen_salt('bf')); return null; end if;
  if m.locked_until is not null and m.locked_until > now() then raise exception 'Too many attempts' using errcode = 'P0004'; end if;
  if m.pw_hash = crypt(p_password, m.pw_hash) then
    update public.members set failed_attempts = 0, locked_until = null where id = m.id; return m.id;
  end if;
  update public.members set
    locked_until = case when failed_attempts + 1 >= 5 then now() + interval '15 minutes' else locked_until end,
    failed_attempts = case when failed_attempts + 1 >= 5 then 0 else failed_attempts + 1 end
  where id = m.id;
  return null;
end $$;

create function public.member_login(p_whatsapp text, p_password text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid; m public.members;
begin
  v_id := public._verify_member(p_whatsapp, p_password);
  if v_id is null then return json_build_object('ok', false, 'error', 'invalid'); end if;
  update public.members set last_login = now() where id = v_id;
  select * into m from public.members where id = v_id;
  return json_build_object('ok', true,
    'me', json_build_object('member_no', m.member_no, 'kind', m.kind, 'name', m.name, 'whatsapp', m.whatsapp, 'email', m.email,
          'country', m.country, 'specialty', m.specialty, 'detail', m.detail, 'about', m.about, 'skills', m.skills,
          'link', m.link, 'show_public', m.show_public, 'status', m.status, 'joined', m.created_at),
    'stats', json_build_object('total', (select count(*) from public.members),
          'experts', (select count(*) from public.members where kind = 'expert'),
          'same_specialty', (select count(*) from public.members where kind = 'expert' and specialty = m.specialty and id <> m.id),
          'same_country', (select count(*) from public.members where m.country is not null and country = m.country and id <> m.id),
          'listed', (select count(*) from public.members where show_public)),
    'posts', coalesce((select json_agg(p) from (select id, title, body, kind, audience, file_path, file_name, event_date, pinned, created_at
          from public.posts order by pinned desc, created_at desc limit 30) p), '[]'::json),
    'group_link', coalesce((select value from public.settings where key = 'group_link'), ''));
end $$;

create function public.member_update(p_whatsapp text, p_password text, p jsonb) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid;
begin
  v_id := public._verify_member(p_whatsapp, p_password);
  if v_id is null then return json_build_object('ok', false, 'error', 'invalid'); end if;
  update public.members set
    name = coalesce(nullif(trim(p->>'name'), ''), name), country = nullif(trim(p->>'country'), ''),
    specialty = coalesce(nullif(trim(p->>'specialty'), ''), specialty), detail = nullif(trim(p->>'detail'), ''),
    about = nullif(trim(p->>'about'), ''), email = nullif(trim(p->>'email'), ''),
    skills = nullif(trim(p->>'skills'), ''), link = nullif(trim(p->>'link'), ''),
    show_public = (kind = 'expert' and coalesce((p->>'show_public')::boolean, false))
  where id = v_id;
  return json_build_object('ok', true);
end $$;

create function public.member_change_password(p_whatsapp text, p_old text, p_new text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid;
begin
  if length(coalesce(p_new,'')) < 6 or length(p_new) > 72 then return json_build_object('ok', false, 'error', 'weak'); end if;
  v_id := public._verify_member(p_whatsapp, p_old);
  if v_id is null then return json_build_object('ok', false, 'error', 'invalid'); end if;
  update public.members set pw_hash = crypt(p_new, gen_salt('bf')) where id = v_id;
  return json_build_object('ok', true);
end $$;

create function public.admin_reset_member_password(p_id uuid, p_new text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  if length(coalesce(p_new,'')) < 6 or length(p_new) > 72 then raise exception 'Password must be 6 to 72 characters'; end if;
  update public.members set pw_hash = crypt(p_new, gen_salt('bf')), failed_attempts = 0, locked_until = null where id = p_id;
end $$;

drop function public.public_members();
create function public.public_members() returns table (name text, country text, specialty text, about text, skills text, joined timestamptz)
language sql security definer set search_path = public stable as
$$ select name, country, specialty, left(about, 160), skills, created_at from public.members where kind = 'expert' and show_public order by created_at desc limit 500 $$;

revoke execute on function public._verify_member(text, text) from public, anon, authenticated;
revoke execute on function public.register_member(text,text,text,text,text,text,text,text,text,boolean) from public;
revoke execute on function public.member_login(text,text) from public;
revoke execute on function public.member_update(text,text,jsonb) from public;
revoke execute on function public.member_change_password(text,text,text) from public;
revoke execute on function public.admin_reset_member_password(uuid,text) from public, anon;
revoke execute on function public.public_members() from public;
grant execute on function public.register_member(text,text,text,text,text,text,text,text,text,boolean) to anon, authenticated;
grant execute on function public.member_login(text,text) to anon, authenticated;
grant execute on function public.member_update(text,text,jsonb) to anon, authenticated;
grant execute on function public.member_change_password(text,text,text) to anon, authenticated;
grant execute on function public.admin_reset_member_password(uuid,text) to authenticated;
grant execute on function public.public_members() to anon, authenticated;

-- =====================================================================
-- UPDATE 3: log in with email OR WhatsApp number; forgot-password requests
-- (already applied to the cyberhub-inc project)
-- =====================================================================
create unique index members_email_unique on public.members (lower(email)) where email is not null;

create or replace function public._verify_member(p_whatsapp text, p_password text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare m public.members; ident text := trim(coalesce(p_whatsapp, ''));
begin
  if position('@' in ident) > 0 then select * into m from public.members where lower(email) = lower(ident);
  else select * into m from public.members where whatsapp = regexp_replace(ident, '\D', '', 'g'); end if;
  if not found or m.pw_hash is null then perform crypt('x', gen_salt('bf')); return null; end if;
  if m.locked_until is not null and m.locked_until > now() then raise exception 'Too many attempts' using errcode = 'P0004'; end if;
  if m.pw_hash = crypt(p_password, m.pw_hash) then
    update public.members set failed_attempts = 0, locked_until = null where id = m.id; return m.id;
  end if;
  update public.members set
    locked_until = case when failed_attempts + 1 >= 5 then now() + interval '15 minutes' else locked_until end,
    failed_attempts = case when failed_attempts + 1 >= 5 then 0 else failed_attempts + 1 end
  where id = m.id;
  return null;
end $$;

create or replace function public.register_member(p_kind text, p_name text, p_whatsapp text, p_password text, p_email text, p_country text,
  p_specialty text, p_detail text, p_about text, p_show_public boolean) returns text
language plpgsql security definer set search_path = public, extensions as $$
begin
  if length(coalesce(p_password,'')) < 6 or length(p_password) > 72 then raise exception 'Password must be 6 to 72 characters' using errcode = 'P0003'; end if;
  if coalesce(trim(p_email),'') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'A valid email is required' using errcode = 'P0005'; end if;
  insert into public.members (kind, name, whatsapp, email, country, specialty, detail, about, consent, show_public, pw_hash)
  values (p_kind, trim(p_name), p_whatsapp, lower(trim(p_email)), nullif(trim(p_country),''), nullif(trim(p_specialty),''),
          nullif(trim(p_detail),''), nullif(trim(p_about),''), true, coalesce(p_show_public,false) and p_kind = 'expert', crypt(p_password, gen_salt('bf')));
  return coalesce((select value from public.settings where key = 'group_link'), '');
end $$;

create or replace function public.member_update(p_whatsapp text, p_password text, p jsonb) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid;
begin
  v_id := public._verify_member(p_whatsapp, p_password);
  if v_id is null then return json_build_object('ok', false, 'error', 'invalid'); end if;
  update public.members set
    name = coalesce(nullif(trim(p->>'name'), ''), name), country = nullif(trim(p->>'country'), ''),
    specialty = coalesce(nullif(trim(p->>'specialty'), ''), specialty), detail = nullif(trim(p->>'detail'), ''),
    about = nullif(trim(p->>'about'), ''), email = coalesce(lower(nullif(trim(p->>'email'), '')), email),
    skills = nullif(trim(p->>'skills'), ''), link = nullif(trim(p->>'link'), ''),
    show_public = (kind = 'expert' and coalesce((p->>'show_public')::boolean, false))
  where id = v_id;
  return json_build_object('ok', true);
end $$;

create table public.reset_requests (
  id uuid primary key default gen_random_uuid(),
  member_id uuid not null references public.members(id) on delete cascade,
  handled boolean not null default false,
  created_at timestamptz not null default now());
alter table public.reset_requests enable row level security;
create policy "admin manages reset requests" on public.reset_requests for all to authenticated using (public.is_admin()) with check (public.is_admin());

create function public.request_password_reset(p_identifier text) returns void
language plpgsql security definer set search_path = public as $$
declare m_id uuid; ident text := trim(coalesce(p_identifier, ''));
begin
  if position('@' in ident) > 0 then select id into m_id from public.members where lower(email) = lower(ident);
  else select id into m_id from public.members where whatsapp = regexp_replace(ident, '\D', '', 'g'); end if;
  if m_id is null then return; end if;
  if exists (select 1 from public.reset_requests where member_id = m_id and not handled and created_at > now() - interval '10 minutes') then return; end if;
  insert into public.reset_requests (member_id) values (m_id);
end $$;

create or replace function public.admin_reset_member_password(p_id uuid, p_new text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  if length(coalesce(p_new,'')) < 6 or length(p_new) > 72 then raise exception 'Password must be 6 to 72 characters'; end if;
  update public.members set pw_hash = crypt(p_new, gen_salt('bf')), failed_attempts = 0, locked_until = null where id = p_id;
  update public.reset_requests set handled = true where member_id = p_id and not handled;
end $$;

revoke execute on function public.request_password_reset(text) from public;
grant execute on function public.request_password_reset(text) to anon, authenticated;

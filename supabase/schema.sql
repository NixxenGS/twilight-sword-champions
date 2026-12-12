-- =====================================================================
-- Twilight Sword Champions: proposed Supabase schema with Row Level Security
-- Status: PROPOSAL ONLY. Not applied, not deployed.
--
-- Model
--   profiles          one row per auth user (display name)
--   campaigns         one row per campaign; full campaign JSON in `data`
--   campaign_members  who is in a campaign, as 'gm' or 'player'
--   characters        one row per Champion; full Champion JSON in `data`
--   rolls             append-only party feed of structured roll/log entries
--
-- Rules of thumb
--   * Every table has RLS on. No policy = no access.
--   * Players own their Champions. Only the owner writes a Champion row.
--   * The GM (campaign owner) writes the campaign row (Hope, regions,
--     Despair, developments, tracks). Players change shared values only
--     through narrow RPCs (party_last_hope).
--   * Party members can read each other's Champions and the campaign.
--   * The client re-validates everything it reads with normalize() /
--     normCampaign(), so a bad row can't break or script the app.
--   * Last write wins on `updated_at`; stale writes are ignored.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- tables ----------
create table if not exists public.profiles (
  id           uuid primary key references auth.users on delete cascade,
  display_name text check (char_length(display_name) <= 60),
  created_at   timestamptz not null default now()
);

create table if not exists public.campaigns (
  id          text primary key check (id ~ '^[A-Za-z0-9_-]{4,40}$'),
  owner_id    uuid not null default auth.uid() references auth.users on delete cascade,
  name        text not null check (char_length(name) between 1 and 80),
  data        jsonb not null check (octet_length(data::text) < 200000),
  invite_code text not null unique default encode(gen_random_bytes(6), 'hex'),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.campaign_members (
  campaign_id text not null references public.campaigns on delete cascade,
  user_id     uuid not null references auth.users on delete cascade,
  role        text not null check (role in ('gm', 'player')),
  joined_at   timestamptz not null default now(),
  primary key (campaign_id, user_id)
);

create table if not exists public.characters (
  id          text primary key check (id ~ '^[A-Za-z0-9_-]{4,40}$'),
  owner_id    uuid not null default auth.uid() references auth.users on delete cascade,
  campaign_id text references public.campaigns on delete set null,
  name        text check (char_length(name) <= 80),
  data        jsonb not null check (octet_length(data::text) < 300000),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.rolls (
  id           bigint generated always as identity primary key,
  campaign_id  text not null references public.campaigns on delete cascade,
  character_id text references public.characters on delete set null,
  user_id      uuid not null default auth.uid() references auth.users on delete cascade,
  entry        jsonb not null check (octet_length(entry::text) < 4000),
  rolled_at    timestamptz not null default now()
);

create index if not exists rolls_campaign_time on public.rolls (campaign_id, rolled_at desc);
create index if not exists characters_campaign on public.characters (campaign_id);
create index if not exists characters_owner on public.characters (owner_id);
create index if not exists members_user on public.campaign_members (user_id);

-- ---------- helpers (security definer avoids RLS recursion) ----------
create or replace function public.is_member(cid text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from campaign_members where campaign_id = cid and user_id = auth.uid());
$$;

create or replace function public.is_gm(cid text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from campaign_members where campaign_id = cid and user_id = auth.uid() and role = 'gm');
$$;

create or replace function public.shares_campaign(other uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from campaign_members a join campaign_members b using (campaign_id)
                 where a.user_id = auth.uid() and b.user_id = other);
$$;

-- ---------- triggers ----------
-- profile on sign-up (Google, Discord or email)
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, display_name)
  values (new.id, left(coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', split_part(new.email, '@', 1)), 60))
  on conflict do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

-- the campaign owner is its GM
create or replace function public.campaign_owner_is_gm() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into campaign_members (campaign_id, user_id, role) values (new.id, new.owner_id, 'gm')
  on conflict (campaign_id, user_id) do update set role = 'gm';
  return new;
end $$;
drop trigger if exists campaign_owner_is_gm on public.campaigns;
create trigger campaign_owner_is_gm after insert on public.campaigns for each row execute function public.campaign_owner_is_gm();

-- last write wins; ownership can't be changed by an update
create or replace function public.keep_newer() returns trigger
language plpgsql as $$
begin
  if new.updated_at < old.updated_at then return null; end if;
  new.owner_id := old.owner_id;
  return new;
end $$;
drop trigger if exists characters_keep_newer on public.characters;
create trigger characters_keep_newer before update on public.characters for each row execute function public.keep_newer();
drop trigger if exists campaigns_keep_newer on public.campaigns;
create trigger campaigns_keep_newer before update on public.campaigns for each row execute function public.keep_newer();

-- ---------- row level security ----------
alter table public.profiles         enable row level security;
alter table public.campaigns        enable row level security;
alter table public.campaign_members enable row level security;
alter table public.characters       enable row level security;
alter table public.rolls            enable row level security;

-- profiles: see yourself and people you play with; edit only yourself
create policy profiles_select on public.profiles for select using (id = auth.uid() or public.shares_campaign(id));
create policy profiles_update on public.profiles for update using (id = auth.uid()) with check (id = auth.uid());

-- campaigns: members read; anyone signed in can create their own; only the GM edits; only the owner deletes
create policy campaigns_select on public.campaigns for select using (public.is_member(id) or owner_id = auth.uid());
create policy campaigns_insert on public.campaigns for insert with check (owner_id = auth.uid());
create policy campaigns_update on public.campaigns for update using (owner_id = auth.uid() or public.is_gm(id)) with check (owner_id = auth.uid() or public.is_gm(id)); -- owner clause: upsert of a new campaign checks update policy before GM trigger runs
create policy campaigns_delete on public.campaigns for delete using (owner_id = auth.uid());

-- members: see your own memberships and your party; join only through join_campaign();
-- leave yourself, or the GM removes someone; the GM can promote/demote
create policy members_select on public.campaign_members for select using (user_id = auth.uid() or public.is_member(campaign_id));
create policy members_delete on public.campaign_members for delete using (user_id = auth.uid() or public.is_gm(campaign_id));
create policy members_update on public.campaign_members for update using (public.is_gm(campaign_id)) with check (public.is_gm(campaign_id));

-- characters: owners do everything; party members read; a Champion can only be placed in a campaign you belong to
create policy characters_select on public.characters for select
  using (owner_id = auth.uid() or (campaign_id is not null and public.is_member(campaign_id)));
create policy characters_insert on public.characters for insert
  with check (owner_id = auth.uid() and (campaign_id is null or public.is_member(campaign_id)));
create policy characters_update on public.characters for update
  using (owner_id = auth.uid())
  with check (owner_id = auth.uid() and (campaign_id is null or public.is_member(campaign_id)));
create policy characters_delete on public.characters for delete using (owner_id = auth.uid());

-- rolls: append-only party feed. Members read; you post only as yourself, for your own Champion; the GM can clean up
create policy rolls_select on public.rolls for select using (public.is_member(campaign_id));
create policy rolls_insert on public.rolls for insert with check (
  user_id = auth.uid() and public.is_member(campaign_id)
  and (character_id is null or exists (select 1 from public.characters ch where ch.id = character_id and ch.owner_id = auth.uid()))
);
create policy rolls_delete on public.rolls for delete using (public.is_gm(campaign_id));

-- ---------- RPCs ----------
-- join with an invite code from the GM
create or replace function public.join_campaign(p_code text) returns text
language plpgsql security definer set search_path = public as $$
declare cid text;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select id into cid from campaigns where invite_code = p_code;
  if cid is null then raise exception 'unknown invite code'; end if;
  insert into campaign_members (campaign_id, user_id, role) values (cid, auth.uid(), 'player') on conflict do nothing;
  return cid;
end $$;

-- the GM rotates the invite code (e.g. after someone leaves)
create or replace function public.rotate_invite(p_campaign text) returns text
language plpgsql security definer set search_path = public as $$
declare code text := encode(gen_random_bytes(6), 'hex');
begin
  if not is_gm(p_campaign) then raise exception 'only the GM can do that'; end if;
  update campaigns set invite_code = code where id = p_campaign;
  return code;
end $$;

-- Last Hope: any member, once per session for the whole party, 1D4 Hope.
-- The row lock makes two simultaneous calls safe: the second one fails.
create or replace function public.party_last_hope(p_campaign text, p_session int, p_amount int) returns int
language plpgsql security definer set search_path = public as $$
declare d jsonb; h int;
begin
  if not is_member(p_campaign) then raise exception 'not in this campaign'; end if;
  if p_amount not between 1 and 4 then raise exception 'Last Hope is 1D4'; end if;
  select data into d from campaigns where id = p_campaign for update;
  if (d->>'session')::int <> p_session then raise exception 'session changed'; end if;
  if (d->>'lastHopeSession') is not null and (d->>'lastHopeSession')::int = p_session then raise exception 'Last Hope already used this session'; end if;
  h := coalesce((d->>'hope')::int, 0) - p_amount;
  update campaigns
     set data = jsonb_set(jsonb_set(d, '{hope}', to_jsonb(h)), '{lastHopeSession}', to_jsonb(p_session)),
         updated_at = now()
   where id = p_campaign;
  return h;
end $$;

revoke all on function public.join_campaign(text), public.rotate_invite(text), public.party_last_hope(text, int, int) from public, anon;
grant execute on function public.join_campaign(text), public.rotate_invite(text), public.party_last_hope(text, int, int) to authenticated;

-- ---------- realtime ----------
alter publication supabase_realtime add table public.rolls, public.campaigns, public.characters;

-- table privileges for the API role (RLS above still gates every row);
-- without these, PostgREST returns 42501 permission denied
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.profiles, public.campaigns, public.campaign_members, public.characters, public.rolls to authenticated;

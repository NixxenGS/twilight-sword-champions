-- Twilight Sword: realtime + GM-only campaign writes (idempotent)
alter table public.campaigns replica identity full;
alter table public.characters replica identity full;
alter table public.campaign_members replica identity full;
alter table public.rolls replica identity full;
do $$
declare t text;
begin
  foreach t in array array['campaigns','characters','campaign_members','rolls'] loop
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename=t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;
-- GM-only campaign edits (players read only; Last Hope via RPC)
drop policy if exists campaigns_update on public.campaigns;
create policy campaigns_update on public.campaigns for update
  using (owner_id = auth.uid() or public.is_gm(id))
  with check (owner_id = auth.uid() or public.is_gm(id));
drop policy if exists campaigns_delete on public.campaigns;
create policy campaigns_delete on public.campaigns for delete using (owner_id = auth.uid());
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.profiles, public.campaigns, public.campaign_members, public.characters, public.rolls to authenticated;

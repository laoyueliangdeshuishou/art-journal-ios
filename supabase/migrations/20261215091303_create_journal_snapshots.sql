create table if not exists public.journal_snapshots (
  user_id uuid primary key references auth.users(id) on delete cascade,
  payload jsonb not null,
  version bigint not null default 1,
  device_id text,
  updated_at timestamptz not null default now()
);

alter table public.journal_snapshots enable row level security;

drop policy if exists journal_snapshots_select_own on public.journal_snapshots;
create policy journal_snapshots_select_own on public.journal_snapshots
  for select to authenticated using ((select auth.uid()) = user_id);

drop policy if exists journal_snapshots_insert_own on public.journal_snapshots;
create policy journal_snapshots_insert_own on public.journal_snapshots
  for insert to authenticated with check ((select auth.uid()) = user_id);

drop policy if exists journal_snapshots_update_own on public.journal_snapshots;
create policy journal_snapshots_update_own on public.journal_snapshots
  for update to authenticated using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create or replace function public.artjournal_touch_snapshot()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  if tg_op = 'UPDATE' then
    new.version = old.version + 1;
  end if;
  return new;
end;
$$;

drop trigger if exists artjournal_touch_snapshot on public.journal_snapshots;
create trigger artjournal_touch_snapshot
before insert or update on public.journal_snapshots
for each row execute function public.artjournal_touch_snapshot();

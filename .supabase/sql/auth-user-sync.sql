-- 1) Drop any existing trigger to avoid duplicates
drop trigger if exists on_auth_user_created on auth.users;
drop function if exists public.handle_new_auth_user cascade;

-- 2) Create the trigger function
create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  provider text := new.raw_app_meta_data->>'provider';
  full_name text := new.raw_user_meta_data->>'name';
  first_word text := null;
begin
  -- Extract first name if from Google and full_name exists
  if provider = 'google' and full_name is not null then
    -- Split on spaces, take first element
    first_word := split_part(full_name, ' ', 1);
  end if;

  insert into public.users (
    user_id,
    email,
    first_name,
    last_name,
    created_at,
    updated_at
  )
  values (
    new.id,
    new.email,
    coalesce(first_word, nullif(new.raw_user_meta_data->>'first_name','')),
    nullif(new.raw_user_meta_data->>'last_name',''),
    now(),
    now()
  )
  on conflict (user_id) do nothing;

  return new;
end;
$$;

-- 3) Attach trigger to auth.users
create trigger on_auth_user_created
after insert on auth.users
for each row execute function public.handle_new_auth_user();


create or replace function public.sync_auth_email_to_public()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.users
     set email = new.email,
         updated_at = now()
   where user_id = new.id;
  return new;
end;
$$;

drop trigger if exists on_auth_user_updated on auth.users;

create trigger on_auth_user_updated
after update of email on auth.users
for each row execute function public.sync_auth_email_to_public();


alter table public.users enable row level security;

-- Each user can read/update only their own row
do $$ begin
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='users' and policyname='users_self_read') then
    create policy users_self_read
    on public.users for select
    using (auth.uid() = user_id);
  end if;

  if not exists (select 1 from pg_policies where schemaname='public' and tablename='users' and policyname='users_self_update') then
    create policy users_self_update
    on public.users for update
    using (auth.uid() = user_id)
    with check (auth.uid() = user_id);
  end if;
end $$;

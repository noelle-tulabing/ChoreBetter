-- ChoreBetter app layer on top of Tyler's tables (public.users / public.tasks and his functions).
-- Additive: his tables, columns, and functions stay as they are. Applied via the SQL editor.
--
-- Model: a "household" is a manager (users.belongs_to = 0) plus the users linked to them with
-- his link_child (users.belongs_to = manager id). The app's chore list == the household.
-- Chore = tasks row: name, reward_value (points), belongs_to (assignee), due_date (start day, days
-- since 1970-01-01), completion_status. Identity = Supabase Auth, bridged by users.auth_id.
-- His plaintext users.password column is never exposed to the app.

-- 0. Remove an earlier parallel schema that this replaces (all tables were empty).
drop trigger if exists on_auth_user_created on auth.users;
drop function if exists public.handle_new_user();
drop table if exists public.redemptions, public.completions, public.rewards, public.chores,
  public.list_members, public.chore_lists, public.profiles cascade;
drop function if exists public.balance_of(uuid), public.complete_chore(uuid, date),
  public.uncomplete_chore(uuid, date), public.redeem_reward(uuid), public.is_member(uuid),
  public.is_owner(uuid), public.add_owner_as_member();

-- 1. Columns his schema lacks. users.reward_points is what his complete_task already writes to.
alter table public.users add column if not exists reward_points bigint not null default 0;
alter table public.users add column if not exists auth_id uuid unique;
alter table public.tasks add column if not exists uid uuid not null default gen_random_uuid() unique;
alter table public.tasks add column if not exists frequency text not null default 'none'
  check (frequency in ('none', 'daily', 'weekly'));
alter table public.tasks add column if not exists household_id int references public.users(id) on delete cascade;
-- His add_task(..., date) overload inserts into a column that doesn't exist, and collides with the
-- integer overload over the REST API.
drop function if exists public.add_task(text, bigint, bigint, date);

-- 2. Tables for what he has no equivalent of.
create table public.task_completions (
  task_uid uuid not null,
  day date not null,
  person_id int not null references public.users(id),
  household_id int not null,
  points int not null,
  primary key (task_uid, day)
);
create table public.rewards (
  id uuid primary key default gen_random_uuid(),
  household_id int not null references public.users(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 80),
  cost int not null check (cost between 1 and 10000),
  screen_minutes int not null default 0 check (screen_minutes between 0 and 1440)
);
create table public.redemptions (
  id uuid primary key default gen_random_uuid(),
  person_id int not null references public.users(id),
  title text not null,
  cost int not null,
  created_at timestamptz not null default now()
);

-- 3. Identity helpers.
create function public.cur_user() returns int language sql stable security definer set search_path = public as $$
  select id from users where auth_id = auth.uid() $$;
create function public.household_of(u int) returns int language sql stable security definer set search_path = public as $$
  select case when belongs_to = 0 then id else belongs_to::int end from users where id = u $$;
create function public.my_household() returns int language sql stable security definer set search_path = public as $$
  select public.household_of(public.cur_user()) $$;

-- First call after sign-in creates the caller's users row.
create function public.my_user_id() returns int language plpgsql security definer set search_path = public as $$
declare u int;
begin
  if auth.uid() is null then raise exception 'Not signed in.'; end if;
  insert into users(name, auth_id)
  values (coalesce(nullif(split_part((select email from auth.users where id = auth.uid()), '@', 1), ''), 'Me'), auth.uid())
  on conflict (auth_id) do nothing;
  select id into u from users where auth_id = auth.uid();
  return u;
end $$;

update public.tasks set household_id = public.household_of(belongs_to::int) where household_id is null;

-- 4. Row-level security. Everyone signed in can read names (to share a household); nobody can read passwords.
alter table public.task_completions enable row level security;
alter table public.rewards enable row level security;
alter table public.redemptions enable row level security;

revoke all on public.users from anon;
revoke all on public.tasks from anon;
revoke select, insert, update, delete, truncate, references, trigger on public.users from authenticated;
grant select (id, name, belongs_to, reward_points, auth_id) on public.users to authenticated;
revoke truncate, references, trigger on public.tasks from authenticated;

create policy users_read on public.users for select to authenticated using (true);
create policy tasks_read on public.tasks for select to authenticated using (household_id = public.my_household());
create policy tasks_write on public.tasks for all to authenticated
  using (household_id = public.my_household() and public.my_household() = public.cur_user())
  with check (household_id = public.my_household() and public.my_household() = public.cur_user()
    and (belongs_to is null or public.household_of(belongs_to::int) = household_id));
create policy rewards_read on public.rewards for select to authenticated using (household_id = public.my_household());
create policy rewards_write on public.rewards for all to authenticated
  using (household_id = public.my_household() and public.my_household() = public.cur_user())
  with check (household_id = public.my_household() and public.my_household() = public.cur_user());
create policy completions_read on public.task_completions for select to authenticated using (household_id = public.my_household());
create policy redemptions_read on public.redemptions for select to authenticated using (person_id = public.cur_user());

-- 5. Server-side point logic. reward_points = chore points + 5 per day following another active day - redemptions.
create function public.recompute_points(p int) returns void language sql security definer set search_path = public as $$
  update users set reward_points =
    coalesce((select sum(points) from task_completions where person_id = p), 0)
    + 5 * coalesce((select count(*) from (select distinct day from task_completions where person_id = p) d
                    where exists (select 1 from task_completions c where c.person_id = p and c.day = d.day - 1)), 0)
    - coalesce((select sum(cost) from redemptions where person_id = p), 0)
  where id = p $$;

create function public.complete_task_on(p_task uuid, p_day date) returns void
language plpgsql security definer set search_path = public as $$
declare t tasks; me int := cur_user();
begin
  select * into t from tasks where uid = p_task;
  if not found or t.household_id is distinct from my_household() then raise exception 'This list isn''t shared with you.'; end if;
  if abs(p_day - (now() at time zone 'utc')::date) > 1 then raise exception 'Choose Today to complete a chore.'; end if;
  if t.belongs_to is distinct from me then raise exception 'You can only complete your own chores.'; end if;
  if t.frequency = 'none' or p_day < date '1970-01-01' + t.due_date
     or (t.frequency = 'weekly' and (p_day - (date '1970-01-01' + t.due_date)) % 7 <> 0) then
    raise exception 'This chore isn''t scheduled today.';
  end if;
  insert into task_completions(task_uid, day, person_id, household_id, points)
  values (t.uid, p_day, me, t.household_id, coalesce(t.reward_value, 0)) on conflict do nothing;
  update tasks set completion_status = true where uid = t.uid;
  perform recompute_points(me);
end $$;

create function public.uncomplete_task_on(p_task uuid, p_day date) returns void
language plpgsql security definer set search_path = public as $$
declare me int := cur_user();
begin
  if abs(p_day - (now() at time zone 'utc')::date) > 1 then raise exception 'Choose Today to uncheck a chore.'; end if;
  delete from task_completions where task_uid = p_task and day = p_day and person_id = me;
  update tasks set completion_status = exists (select 1 from task_completions where task_uid = p_task) where uid = p_task;
  perform recompute_points(me);
  if (select reward_points from users where id = me) < 0 then
    raise exception 'Can''t uncheck: these points have already been spent.';
  end if;
end $$;

create function public.redeem_reward(p_reward uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r rewards; me int := cur_user();
begin
  select * into r from rewards where id = p_reward;
  if not found or r.household_id is distinct from my_household() then raise exception 'This reward isn''t shared with you.'; end if;
  if r.screen_minutes > 0 then raise exception 'Screen-time rewards aren''t connected. No points were spent.'; end if;
  if (select reward_points from users where id = me) < r.cost then raise exception 'You don''t have enough points yet.'; end if;
  insert into redemptions(person_id, title, cost) values (me, r.title, r.cost);
  perform recompute_points(me);
end $$;

-- Share: uses his link_child, guarded so only a household manager can pull in someone with no household.
create function public.link_member(p_child int) returns void
language plpgsql security definer set search_path = public as $$
declare me int := cur_user();
begin
  if (select belongs_to from users where id = me) <> 0 then raise exception 'Only the household manager can share.'; end if;
  if p_child = me then raise exception 'You are already in this household.'; end if;
  if not exists (select 1 from users where id = p_child and belongs_to = 0) then raise exception 'That member is already in a household.'; end if;
  if exists (select 1 from users where belongs_to = p_child) then raise exception 'That member already manages a household.'; end if;
  perform link_child(p_child, me);
end $$;

revoke all on function public.cur_user(), public.household_of(int), public.my_household(), public.my_user_id(),
  public.recompute_points(int), public.complete_task_on(uuid, date), public.uncomplete_task_on(uuid, date),
  public.redeem_reward(uuid), public.link_member(int) from public, anon;
grant execute on function public.cur_user(), public.household_of(int), public.my_household(), public.my_user_id(),
  public.complete_task_on(uuid, date), public.uncomplete_task_on(uuid, date),
  public.redeem_reward(uuid), public.link_member(int) to authenticated;
revoke execute on function public.recompute_points(int) from authenticated;

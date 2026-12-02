-- ONE-TIME setup for the end-to-end tests (ios/E2E). Replace E2E_PASSWORD_HERE, run this in the
-- Supabase SQL editor, and put the same password in ios/E2E/.e2e_password. Safe to re-run (it also
-- resets the password). Accounts are created confirmed because sign-up needs email confirmation.
do $$
declare e text; uid uuid; pw text := 'E2E_PASSWORD_HERE';
begin
  foreach e in array array['e2e-manager@chorebetter.test', 'e2e-member@chorebetter.test', 'e2e-outsider@chorebetter.test'] loop
    select id into uid from auth.users where email = e;
    if uid is null then
      uid := gen_random_uuid();
      insert into auth.users(instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
        raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
        confirmation_token, recovery_token, email_change, email_change_token_new)
      values ('00000000-0000-0000-0000-000000000000', uid, 'authenticated', 'authenticated', e,
        extensions.crypt(pw, extensions.gen_salt('bf')), now(),
        '{"provider":"email","providers":["email"]}', '{}', now(), now(), '', '', '', '');
      insert into auth.identities(id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
      values (gen_random_uuid(), uid, uid::text, jsonb_build_object('sub', uid::text, 'email', e), 'email', now(), now(), now());
    else
      update auth.users set encrypted_password = extensions.crypt(pw, extensions.gen_salt('bf')) where id = uid;
    end if;
  end loop;
end $$;

-- Lets the tests wipe their own data at the start of every run. Callable only by the e2e accounts.
create or replace function public.e2e_reset() returns void language plpgsql security definer set search_path = public as $$
declare ids int[];
begin
  if coalesce(auth.jwt() ->> 'email', '') not like 'e2e-%@chorebetter.test' then
    raise exception 'Only the e2e test accounts can reset test data.';
  end if;
  select coalesce(array_agg(id), '{}') into ids from users
   where auth_id in (select id from auth.users where email like 'e2e-%@chorebetter.test');
  delete from task_completions where person_id = any(ids) or household_id = any(ids);
  delete from tasks where household_id = any(ids) or belongs_to = any(ids);
  delete from rewards where household_id = any(ids);
  delete from redemptions where person_id = any(ids);
  update users set belongs_to = 0, reward_points = 0 where id = any(ids);
end $$;
revoke all on function public.e2e_reset() from public, anon;
grant execute on function public.e2e_reset() to authenticated;

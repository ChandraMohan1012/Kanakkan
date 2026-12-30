-- Run the entire file in a disposable staging project with Kanakkan's schema.
-- Replace the two placeholders with fresh test Auth user IDs, never real users.
begin;
do $test$
declare
  a uuid := 'USER_A_UUID';
  b uuid := 'USER_B_UUID';
  actor uuid;
  other_user uuid;
  prefix text := 'test-' || gen_random_uuid()::text;
  item record;
  n bigint;
  insert_sql text;
begin
  if a = b or (select count(*) from auth.users where id in (a,b)) <> 2 then
    raise exception 'Choose two distinct test users';
  end if;

  -- Scope every operation to the two fresh users. Never use populated accounts.
  for item in select * from (values
    ('accounts', 'id,name', '$2,''Test wallet'''),
    ('salary_cycles', 'id,salary_amount_paise,start_date,expected_end_date',
      '$2,100,now(),now()+interval ''1 month'''),
    ('categories', 'id,name,bucket', '$2,''Test'',''need'''),
    ('payee_rules', 'id,payee_pattern,display_name,bucket', '$2,''test'',''Test'',''need'''),
    ('transactions', 'id,account_id,type,amount_paise,payee,source,timestamp',
      '$2,$2,''debit'',100,''Test'',''manual'',now()'),
    ('recurring_bills', 'id,title,expected_amount_paise,cadence,next_due_date',
      '$2,''Test'',100,''monthly'',now()'),
    ('user_settings', 'user_name', '''Test'''),
    ('friend_loans', 'id,person_name,direction,amount_paise', '$2,''Test'',''lent'',100'),
    ('feature_usage_daily', 'id,local_date,feature_name', '$2,current_date::text,''test'''),
    ('capture_health', 'parsed_count', '0')
  ) as fixtures(tbl,cols,vals)
  loop
    execute format('select count(*) from public.%I where user_id in ($1,$2)',item.tbl)
      into n using a,b;
    if n <> 0 then raise exception 'Use fresh test users. Existing rows in %',item.tbl; end if;
    insert_sql := format('insert into public.%I (user_id,%s) values ($1,%s)',
                         item.tbl,item.cols,item.vals);

    execute 'set local role authenticated';
    -- Try the wrong owner before either row exists to avoid duplicate-key errors.
    foreach actor in array array[a,b] loop
      other_user := case when actor = a then b else a end;
      perform set_config('request.jwt.claim.sub',actor::text,true);
      perform set_config('request.jwt.claims',json_build_object('sub',actor,'role','authenticated')::text,true);
      if auth.uid() is distinct from actor then raise exception 'Unexpected identity'; end if;
      begin
        execute insert_sql using other_user,prefix || other_user::text;
        raise exception 'Cross-user insert allowed on %',item.tbl;
      exception when insufficient_privilege then null;
      end;
    end loop;

    foreach actor in array array[a,b] loop
      perform set_config('request.jwt.claim.sub',actor::text,true);
      perform set_config('request.jwt.claims',json_build_object('sub',actor,'role','authenticated')::text,true);
      execute insert_sql using actor,prefix || actor::text;
      get diagnostics n = row_count;
      if n <> 1 then raise exception 'Own insert failed on %',item.tbl; end if;
    end loop;

    foreach actor in array array[a,b] loop
      other_user := case when actor = a then b else a end;
      perform set_config('request.jwt.claim.sub',actor::text,true);
      perform set_config('request.jwt.claims',json_build_object('sub',actor,'role','authenticated')::text,true);
      execute format('select count(*) from public.%I where user_id=$1',item.tbl) into n using actor;
      if n <> 1 then raise exception 'Own read failed on %',item.tbl; end if;
      execute format('update public.%I set updated_at=now() where user_id=$1',item.tbl) using actor;
      get diagnostics n = row_count;
      if n <> 1 then raise exception 'Own update failed on %',item.tbl; end if;
      execute format('select count(*) from public.%I where user_id=$1',item.tbl) into n using other_user;
      if n <> 0 then raise exception 'Cross-user read allowed on %',item.tbl; end if;
      execute format('update public.%I set updated_at=now() where user_id=$1',item.tbl) using other_user;
      get diagnostics n = row_count;
      if n <> 0 then raise exception 'Cross-user update allowed on %',item.tbl; end if;
      begin
        execute format('delete from public.%I where user_id=$1',item.tbl) using other_user;
        get diagnostics n = row_count;
        if n <> 0 then raise exception 'Cross-user delete allowed on %',item.tbl; end if;
      exception when insufficient_privilege then null;
      end;
    end loop;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub','',true);
    perform set_config('request.jwt.claims','{"role":"anon"}',true);
    execute 'set local role anon';
    if auth.uid() is not null then raise exception 'Unexpected anonymous identity'; end if;
    begin
      execute format('select count(*) from public.%I where user_id in ($1,$2)',item.tbl) into n using a,b;
      if n <> 0 then raise exception 'Anonymous read allowed on %',item.tbl; end if;
    exception when insufficient_privilege then null;
    end;
    execute 'reset role';
  end loop;
  raise notice 'All 10 tables passed';

  -- Cross-user foreign key check: User A cannot reference User B's account
  execute 'set local role authenticated';
  perform set_config('request.jwt.claim.sub',a::text,true);
  perform set_config('request.jwt.claims',json_build_object('sub',a,'role','authenticated')::text,true);
  begin
    insert into public.transactions(user_id,id,account_id,type,amount_paise,payee,source,timestamp)
    values (a,prefix || '-fk-bad',prefix || b::text,'debit',100,'CrossUser','manual',now());
    raise exception 'Cross-user account_id FK allowed';
  exception when foreign_key_violation then null;
  end;
  execute 'reset role';
end;
$test$;
rollback;

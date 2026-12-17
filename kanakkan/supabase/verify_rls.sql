-- Read-only catalog check. NO TABLE means no ordinary or partitioned public table.
-- REVIEW includes equivalent policies written differently. Inspect before changing.
with expected(name) as (
  values ('accounts'), ('salary_cycles'), ('categories'), ('payee_rules'),
         ('transactions'), ('recurring_bills'), ('user_settings'),
         ('friend_loans'), ('feature_usage_daily'), ('capture_health')
), checks as (
  select e.name, c.relrowsecurity, p.*,
         regexp_replace(p.qual, '[[:space:]()]', '', 'g') as read_rule,
         regexp_replace(p.with_check, '[[:space:]()]', '', 'g') as write_rule,
         count(p.policyname) over (partition by e.name) as policy_count
  from expected e
  left join pg_class c on c.relnamespace = 'public'::regnamespace
    and c.relname = e.name and c.relkind in ('r','p')
  left join pg_policies p on p.schemaname = 'public' and p.tablename = e.name
)
select name, case when relrowsecurity is null then 'NO TABLE'
    when not relrowsecurity then 'RLS OFF'
    when relrowsecurity and policy_count = 1
    and cmd = 'ALL' and permissive = 'PERMISSIVE'
    and roles = array['authenticated']::name[]
    and read_rule in ('SELECTauth.uidASuid=user_id','SELECTauth.uid=user_id')
    and write_rule = read_rule
  then 'PASS' else 'REVIEW' end as result,
  relrowsecurity, policyname, roles, cmd, qual, with_check
from checks order by name;

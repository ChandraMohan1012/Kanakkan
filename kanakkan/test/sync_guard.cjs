// npm install --prefix build/sync-check --ignore-scripts @electric-sql/pglite
const { PGlite } = require('../build/sync-check/node_modules/@electric-sql/pglite');
const fs = require('node:fs');
const assert = require('node:assert/strict');
async function check() {
  const db = new PGlite();
  try {
    await db.exec(`create schema auth;
      create role authenticated;
      create role anon;
      create table auth.users(id uuid primary key);
      create function auth.uid() returns uuid language sql as $$select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid$$;
      create function public.rls_auto_enable() returns void language sql as 'select null';`);
    await db.exec(fs.readFileSync('supabase/schema.sql', 'utf8'));
    await db.exec(fs.readFileSync('supabase/migrations/202612170001_ledger_revisions.sql', 'utf8'));
    await db.exec(fs.readFileSync('supabase/migrations/202612180001_person_aliases.sql', 'utf8'));
    await db.exec(fs.readFileSync('supabase/restrict_rls_helper_and_index_foreign_keys.sql', 'utf8'));

    const migration = fs.readFileSync('supabase/guard_sync_versions.sql','utf8');
    await db.exec(migration);
    await db.exec(migration);
    const triggers = await db.query("select count(*) n from pg_trigger where tgname='kanakkan_guard_version'");
    assert.equal(Number(triggers.rows[0].n),8);

    const userA = '11111111-1111-4111-8111-111111111111';
    const userB = '22222222-2222-4222-8222-222222222222';
    await db.exec(`insert into auth.users values ('${userA}'), ('${userB}')`);

    const upsert = (name,time) => db.query(`insert into public.accounts(id,user_id,name,updated_at)
        values ('test',$1,$2,$3) on conflict (user_id,id) do update
        set name=excluded.name, updated_at=excluded.updated_at`,[userA,name,time]);
    await upsert('first','2026-01-02');
    await assert.rejects(upsert('stale','2026-01-01'),{code:'K0001'});
    const read = async () => (await db.query('select name from public.accounts')).rows[0].name;
    assert.equal(await read(),'first');
    // Conflicting equal-timestamp write must be rejected with K0001
    await assert.rejects(upsert('tie','2026-01-02'),{code:'K0001'});
    assert.equal(await read(),'first');
    // Idempotent retry at equal timestamp succeeds
    await upsert('first','2026-01-02');
    assert.equal(await read(),'first');
    // Newer timestamp succeeds
    await upsert('fresh','2026-01-03T00:00:00.850Z');
    assert.equal(await read(),'fresh');
    // Drift-truncated whole-second idempotent retry against sub-second server timestamp succeeds
    await upsert('fresh','2026-01-03T00:00:00.000Z');
    assert.equal(await read(),'fresh');
    // Conflicting edit at truncated equal second still rejected with K0001
    await assert.rejects(upsert('conflict','2026-01-03T00:00:00.000Z'),{code:'K0001'});
    assert.equal(await read(),'fresh');

    // Same-owner FK check: User A cannot reference User B's account
    await db.query(`insert into public.accounts(id,user_id,name) values ('acc_b',$1,'Bank B')`, [userB]);
    await assert.rejects(
      db.query(`insert into public.transactions(id,user_id,account_id,type,amount_paise,payee,source,timestamp)
        values ('tx_bad',$1,'acc_b','debit',100,'Test','manual',now())`, [userA]),
      {code: '23503'}
    );

    // CHECK constraint enforcement: non-positive amount rejected
    await assert.rejects(
      db.query(`insert into public.transactions(id,user_id,account_id,type,amount_paise,payee,source,timestamp)
        values ('tx_zero',$1,'test','debit',0,'Test','manual',now())`, [userA]),
      {code: '23514'}
    );

    // Person aliases RPC verification
    await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [userA]);
    await db.query(`select public.change_person_link('name:retheesh k d','name:retheesh','Retheesh',null,false)`);
    const linksRes = await db.query(`select public.read_person_links() as links`);
    assert.equal(linksRes.rows[0].links.length, 2);

    // Cross-user isolation: User B sees 0 links
    await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [userB]);
    const linksB = await db.query(`select public.read_person_links() as links`);
    assert.equal(linksB.rows[0].links.length, 0);

    console.log('Sync guard, schema, FKs, constraints, and person aliases passed');
  } finally {
    await db.close();
  }
}
check().catch(error => { console.error(error.message); process.exitCode=1; });

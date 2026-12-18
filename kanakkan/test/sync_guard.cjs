// npm install --prefix build/sync-check --ignore-scripts @electric-sql/pglite
const { PGlite } = require('../build/sync-check/node_modules/@electric-sql/pglite');
const fs = require('node:fs');
const assert = require('node:assert/strict');
async function check() {
  const db = new PGlite();
  try {
    await db.exec(`create schema auth;
      create role authenticated;
      create table auth.users(id uuid primary key);
      create function auth.uid() returns uuid language sql as 'select null::uuid';`);
    await db.exec(fs.readFileSync('supabase/schema.sql', 'utf8'));
    const migration = fs.readFileSync('supabase/guard_sync_versions.sql','utf8');
    await db.exec(migration);
    await db.exec(migration);
    const triggers = await db.query("select count(*) n from pg_trigger where tgname='kanakkan_guard_version'");
    assert.equal(Number(triggers.rows[0].n),8);
    const user = '11111111-1111-4111-8111-111111111111';
    await db.exec("insert into auth.users values ('" + user + "')");
    const upsert = (name,time) => db.query(`insert into public.accounts(id,user_id,name,updated_at)
        values ('test',$1,$2,$3) on conflict (user_id,id) do update
        set name=excluded.name, updated_at=excluded.updated_at`,[user,name,time]);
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
    await upsert('fresh','2026-01-03');
    assert.equal(await read(),'fresh');
    console.log('Sync guard passed');
  } finally {
    await db.close();
  }
}
check().catch(error => { console.error(error.message); process.exitCode=1; });

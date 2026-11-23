// Offline, disposable tests: this file cannot connect to a hosted database.
import assert from 'node:assert/strict';
import {readFileSync,mkdtempSync,mkdirSync,cpSync,writeFileSync,rmSync} from 'node:fs';
import {resolve,dirname,basename} from 'node:path';
import {tmpdir} from 'node:os';
import {PGlite} from '@electric-sql/pglite';
import {buildFreshBaseline,verifyRetirement} from '../lib/fresh-baseline.mjs';
import {sqlStatements,leadingSql,withoutTransactions} from '../lib/sql-statements.mjs';

const root=resolve(import.meta.dirname,'../..');
const baseline=buildFreshBaseline(root);
assert.equal(baseline.sql,readFileSync(resolve(root,'supabase/setup.sql'),'utf8').replace(/\r/g,''),'Regenerate setup.sql after migration changes');
assert.ok(baseline.migrations.length>=43,'Required historical schema must remain present');
assert.equal((baseline.sql.match(/insert into supabase_migrations.schema_migrations\(version/g)||[]).length,baseline.migrations.length);
const sql="begin; /* outer /* nested */ comment */ create function t() returns text language sql as $body$ select 'begin; commit;'; $body$; select 'it''s;safe'; commit;";
assert.equal(sqlStatements(sql).length,4);
assert.ok(withoutTransactions(sql).includes("select 'begin; commit;';"));
assert.ok(!/^begin;/i.test(withoutTransactions(sql)));
assert.throws(()=>sqlStatements("select 'unfinished"),/Unterminated/);
assert.equal(sqlStatements(String.raw`select E'escaped\';semicolon'; select 2;`).length,2);
assert.equal(leadingSql('/* outer /* nested */ comment */ update x;'),'update x;');
assert.throws(()=>withoutTransactions('commit and chain;'),/Unsupported transaction/);
assert.equal(withoutTransactions('start transaction; select 1; commit work;').trim(),'select 1;');
const tampered=structuredClone(baseline.migrations);
tampered.find(x=>x.version==='202611100021').source+='\nupdate public.profiles set rating=0;';
assert.throws(()=>verifyRetirement(tampered,baseline.manifest),/Retired top-level/);
const changed=structuredClone(baseline.migrations);
changed.find(x=>x.version==='202611100021').sha256='unreviewed';
assert.throws(()=>verifyRetirement(changed,baseline.manifest),/changed without review/);

// Exercise the exact generated guard against initialized objects, auth users,
// and history. No migration statements can run before this guard.
const statements=sqlStatements(baseline.sql);
const guard=statements.find(x=>/^do \$fresh_guard\$/i.test(leadingSql(x)));
assert.ok(guard);
for(const fixture of [
  'create table public.existing(id int);',
  'create schema sj_private;',
  'insert into auth.users values(1);',
  "create schema supabase_migrations; create table supabase_migrations.schema_migrations(version text); insert into supabase_migrations.schema_migrations values('old');",
]) {
  const db=new PGlite();
  try {
    await db.exec('create schema auth; create table auth.users(id int);'+fixture);
    await assert.rejects(()=>db.exec(guard),/FRESH_BASELINE_ONLY/);
    assert.equal((await db.query("select count(*)::int n from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relname='profiles'")).rows[0].n,0);
  } finally {await db.close();}
}
const temp=mkdtempSync(resolve(tmpdir(),'sj-baseline-generator-'));
try {
  mkdirSync(resolve(temp,'supabase'));
  cpSync(resolve(root,'supabase/migrations'),resolve(temp,'supabase/migrations'),{recursive:true});
  cpSync(resolve(root,'supabase/baseline'),resolve(temp,'supabase/baseline'),{recursive:true});
  cpSync(resolve(root,'supabase/seed.sql'),resolve(temp,'supabase/seed.sql'));
  writeFileSync(resolve(temp,'supabase/migrations/29991231000000_test_future.sql'),'begin; create table public.future_probe(id int); commit;');
  const future=buildFreshBaseline(temp);
  assert.equal(future.migrations.length,baseline.migrations.length+1);
  assert.ok(future.sql.includes("values('29991231000000','test_future',"));
  writeFileSync(resolve(temp,'supabase/migrations/29991231000000_duplicate.sql'),'select 1;');
  assert.throws(()=>buildFreshBaseline(temp),/Duplicate migration/);
} finally {
  assert.equal(dirname(resolve(temp)),resolve(tmpdir()));
  assert.ok(basename(temp).startsWith('sj-baseline-generator-'));
  rmSync(temp,{recursive:true,force:true});
}
console.log('Baseline safety checks passed: source integrity, SQL parsing, initialized-database guards, atomic history and future migration inclusion.');

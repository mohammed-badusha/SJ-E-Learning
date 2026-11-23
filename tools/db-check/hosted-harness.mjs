// Real PostgreSQL regression harness, exclusively for an explicitly-created
// disposable Supabase test project. Production is denied independently of env.
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import assert from 'node:assert/strict';
import pg from 'pg';
import {loadMigrations} from '../lib/fresh-baseline.mjs';

export const productionRef='ptlrqrppximlfjbhrghs';

export async function openHostedHarness(configPath,{observeBroadcasts=false}={}) {
  const path=resolve(configPath);
  const config=JSON.parse(await readFile(path,'utf8'));
  assert.equal(config.confirmedDisposable,true,'Disposable target must be explicit');
  assert.match(config.projectName,/^SJ-baseline-disposable-/);
  assert.match(config.projectRef,/^[a-z]{20}$/);
  assert.notEqual(config.projectRef,productionRef,'PRODUCTION TARGET DENIED');
  const pooler=new URL((await readFile(resolve(path,'../cli-checkout/supabase/.temp/pooler-url'),'utf8')).trim());
  assert.equal(pooler.username,'postgres.'+config.projectRef,'Pooler project mismatch');
  assert.ok(pooler.hostname.endsWith('.pooler.supabase.com'));
  const secret=JSON.parse((await readFile(config.credentialFile,'utf8')).replace(/^\uFEFF/,''));
  assert.equal(secret.purpose,'Disposable fresh-baseline test only');
  const client=new pg.Client({host:pooler.hostname,port:Number(pooler.port||5432),user:pooler.username,
    password:secret.password,database:'postgres',ssl:{rejectUnauthorized:true,
      ca:await readFile(resolve(path,'../supabase-ca.crt'),'utf8')},connectionTimeoutMillis:20000});
  await client.connect();
  let originalJobs=[];
  try {
  const identity=(await client.query(`select (select count(*)::int from supabase_migrations.schema_migrations) history_count,
    (select count(*)::int from public.questions) question_count`)).rows[0];
  const expected=loadMigrations(resolve(import.meta.dirname,'../..')).map(x=>x.version);
  const recorded=(await client.query('select version from supabase_migrations.schema_migrations order by version')).rows.map(x=>x.version);
  assert.deepEqual(recorded,expected,'Expected installed baseline history');
  if(observeBroadcasts) {
    assert.equal(identity.question_count,0,'Regression fixture setup requires an empty test bank');
    assert.ok((await client.query("select count(*)::int n from pg_inherits where inhparent='realtime.messages'::regclass")).rows[0].n>0,
      'Initialize Realtime with a real authenticated channel before observing broadcasts');
    // Pause only this disposable project's jobs while tests manipulate clocks.
    // The live Auth/Realtime/Cron smoke run resumes the original schedules.
    originalJobs=(await client.query("select jobid,active from cron.job where jobname like 'sj-%'")).rows;
    await client.query("select cron.alter_job(jobid,active:=false) from cron.job where jobname like 'sj-%'");
    await client.query(`create schema sj_test;
      create table sj_test.sent(topic text,event text,payload jsonb);
      create function sj_test.observe_broadcast() returns trigger language plpgsql as $$ begin
        insert into sj_test.sent values(new.topic,new.event,
          (case when new.payload ? 'payload' then new.payload->'payload' else new.payload end)-'id');
        return new;
      end $$;
      create trigger baseline_test_broadcast after insert on realtime.messages
        for each row execute function sj_test.observe_broadcast();
      insert into public.admin_users(email,role) values('baseline-admin@example.invalid','super_admin') on conflict(email) do nothing;`);
    // This suite tests the last-super-admin safeguard with its synthetic admin.
    await client.query("update public.admin_users set is_active=false where email<>'baseline-admin@example.invalid'");
  }
  const sanitizeSql=sql=>sql.replaceAll('realtime.sent','sj_test.sent').replaceAll('badushamc312@gmail.com','baseline-admin@example.invalid');
  const sanitizeParam=value=>typeof value==='string'?value.replaceAll('badushamc312@gmail.com','baseline-admin@example.invalid'):value;
  return {
    config,client,
    exec:sql=>client.query(sanitizeSql(sql)),
    query:(sql,params=[])=>client.query(sanitizeSql(sql),params.map(sanitizeParam)),
    close:async()=>{
      await client.query('reset role').catch(()=>{});
      try {for(const job of originalJobs) await client.query('select cron.alter_job($1,active:=$2)',[job.jobid,job.active]);}
      finally {await client.end();}
    },
  };
  } catch(error) {
    await client.query('rollback; reset role').catch(()=>{});
    try {for(const job of originalJobs) await client.query('select cron.alter_job($1,active:=$2)',[job.jobid,job.active]);}
    finally {await client.end();}
    throw error;
  }
}

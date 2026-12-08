// Run once on a fresh pre-044 disposable database populated by concurrency.mjs.
// Set LOAD_BASELINE_DAILY_LIMIT=1 when creating those pre-upgrade fixtures.
import {resolve} from 'node:path';import pg from 'pg';import fs from 'node:fs';import assert from 'node:assert/strict';import {withoutTransactions} from '../lib/sql-statements.mjs';
assert.equal(process.env.DAILY_QUOTA_DISPOSABLE,'1','Disposable localhost test only');
const cfg={host:'127.0.0.1',port:Number(process.env.PGPORT??55439),user:process.env.PGUSER??'quota_test',database:process.env.PGDATABASE??'quota_cutover'};
assert.ok(cfg.port!==5432&&cfg.port!==54322);
const a=new pg.Client(cfg),b=new pg.Client(cfg),observer=new pg.Client(cfg);
await Promise.all([a.connect(),b.connect(),observer.connect()]);
let inflight;
try {
 const uid=(await observer.query("insert into auth.users(id,email,email_confirmed_at) values(gen_random_uuid(),'cutover@example.invalid',now()) returning id")).rows[0].id;
 await observer.query("update public.profiles set full_name='Cutover Test',phone='+919400009999',profile_completed=true where id=$1",[uid]);
 const bot=(await observer.query('select id from public.profiles where is_bot limit 1')).rows[0].id;
 const pid=(await a.query('select pg_backend_pid() pid')).rows[0].pid;
 await b.query('begin');await b.query('lock table public.matches in share row exclusive mode');
 inflight=a.query("select sj_private.new_match($1,$2,null,null,'bot') id",[uid,bot]);
 let blocked=false;
 for(let i=0;i<100;i++){blocked=(await observer.query('select cardinality(pg_blocking_pids($1))>0 blocked',[pid])).rows[0].blocked;if(blocked)break;await new Promise(r=>setTimeout(r,20));}
 assert.equal(blocked,true,'Old match call must already be blocked inside its INSERT before upgrade');
 const source=fs.readFileSync(resolve(import.meta.dirname,'../../supabase/migrations/202612040044_daily_match_limit.sql'),'utf8');
 await b.query(withoutTransactions(source));await b.query('commit');
 const mid=(await inflight).rows[0].id;
 const counted=(await observer.query('select used from sj_private.daily_match_counts where user_id=$1',[uid])).rows[0].used;
 const ledger=(await observer.query('select count(*)::int n from sj_private.daily_match_chances where user_id=$1 and match_id=$2',[uid,mid])).rows[0].n;
 assert.equal(counted,1);assert.equal(ledger,1);
 console.log('PASS old pre-migration match-start call resumed after deployment and was charged exactly once by the countdown trigger.');
}finally{await b.query('rollback').catch(()=>{});if(inflight)await inflight.catch(()=>{});await Promise.all([a.end(),b.end(),observer.end()]);}

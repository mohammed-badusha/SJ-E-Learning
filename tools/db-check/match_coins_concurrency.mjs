// Run after concurrency.mjs on a dedicated disposable localhost cluster only.
import pg from 'pg';
import assert from 'node:assert/strict';
assert.equal(process.env.MATCH_COINS_DISPOSABLE,'1');
const port=Number(process.env.PGPORT??55439);
assert.ok(port!==5432&&port!==54322,'Never use the normal development database');
const config={host:'127.0.0.1',port,user:process.env.PGUSER??'quota_test',database:process.env.PGDATABASE??'postgres'};
const db=new pg.Client(config);await db.connect();
const clients=[];
try {
 assert.equal((await db.query("select to_regclass('sj_private.coin_wallets') is not null ok")).rows[0].ok,true);
 const bot=(await db.query('select id from public.profiles where is_bot limit 1')).rows[0].id;
 let n=0;
 const player=async()=>{
  const i=++n;
  const uid=(await db.query("insert into auth.users(id,email,email_confirmed_at) values(gen_random_uuid(),$1,now()) returning id",[`parallel-coins-${Date.now()}-${i}@example.invalid`])).rows[0].id;
  await db.query('update public.profiles set full_name=$2,phone=$3,profile_completed=true where id=$1',[uid,'Parallel Coins '+i,'+91920000'+String(i).padStart(4,'0')]);return uid;
 };
 const coins=async uid=>(await db.query('select sj_private.coin_balance($1) n',[uid])).rows[0].n;
 const stakes=async uid=>(await db.query('select count(*)::int n from sj_private.coin_stakes where user_id=$1',[uid])).rows[0].n;
 const run=async(fn)=>Promise.all(Array.from({length:12},async(_,i)=>{
  const client=new pg.Client(config);clients.push(client);await client.connect();
  try{return {ok:true,value:await fn(client,i)};}catch(error){return {ok:false,code:error.code,message:error.message};}finally{await client.end();}
 }));
 const uid=await player();
 const burst=await run(c=>c.query("select sj_private.new_match($1,$2,null,null,'bot') id",[uid,bot]));
 assert.equal(burst.filter(r=>r.ok).length,5);
 assert.ok(burst.filter(r=>!r.ok).every(r=>r.message.includes('DAILY_MATCH_LIMIT_REACHED')));
 assert.equal(await coins(uid),0);assert.equal(await stakes(uid),5);
 console.log('PASS 12 simultaneous match starts: exactly five commit, seven rejected, 100 coins never overspent.');

 const last=await player();
 for(let i=0;i<4;i++){
  const mid=(await db.query("select sj_private.new_match($1,$2,null,null,'bot') id",[last,bot])).rows[0].id;
  await db.query('select sj_private.finalize_match($1,$2)',[mid,bot]);
 }
 await db.query("insert into public.matchmaking_queue(user_id,rating,joined_at) values($1,0,now()-interval '20 seconds')",[last]);
 const devices=await run(async c=>{
  await c.query('set role authenticated');await c.query("select set_config('request.jwt.claim.sub',$1,false)",[last]);
  return (await c.query('select public.start_bot_match() data')).rows[0].data.match_id;
 });
 assert.ok(devices.every(r=>r.ok));assert.equal(new Set(devices.map(r=>r.value)).size,1);
 assert.equal(await coins(last),0);assert.equal(await stakes(last),5);
 console.log('PASS 12 devices racing for the last 20 coins: one match ID, one charge, existing match resumes.');

 const payouts=await run(c=>c.query('select sj_private.finalize_match($1,$2)',[devices[0].value,last]));
 assert.ok(payouts.every(r=>r.ok));assert.equal(await coins(last),20);
 console.log('PASS 12 simultaneous finishes of one match: the winner gets the stake back exactly once.');

 const repeatable=await player();
 const snapshots=await run(async c=>{
  await c.query('begin isolation level repeatable read');
  try{const result=await c.query("select sj_private.new_match($1,$2,null,null,'bot') id",[repeatable,bot]);await c.query('commit');return result.rows[0].id;}
  catch(error){await c.query('rollback');throw error;}
 });
 assert.ok(snapshots.filter(r=>!r.ok).every(r=>r.code==='40001'||r.message.includes('DAILY_MATCH_LIMIT_REACHED')));
 const used=await stakes(repeatable);
 assert.ok(used>=1&&used<=5);assert.equal(await coins(repeatable),100-20*used);
 console.log(`PASS repeatable-read races: ${used} committed, remaining transactions safely rejected; no stale-snapshot bypass.`);
}finally{await db.end();}

// Compare a read-only catalog export with the accepted schema-only contract.
import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';
import assert from 'node:assert/strict';
import {loadMigrations} from '../lib/fresh-baseline.mjs';
const root=resolve(import.meta.dirname,'../..');
const contract=JSON.parse(readFileSync(resolve(root,'supabase/baseline/schema-contract.json')));
const response=JSON.parse(readFileSync(process.argv[2],'utf8').replace(/^\uFEFF/,''));
const actual=response.rows[0].audit_catalog;
const key=(kind,row)=>kind==='functions'?row.name+'('+row.argument_types+')':row.table?row.table+'.'+row.name:row.name;
let checks=0;
for(const kind of ['tables','columns','constraints','indexes','triggers','policies','functions','cron']) {
  const rows=actual[kind==='tables'?'relations':kind];
  for(const expected of contract[kind]) {
    const found=rows.find(row=>key(kind,row)===key(kind,expected));
    assert.ok(found,`Missing ${kind}: ${key(kind,expected)}`);
    for(const [field,value] of Object.entries(expected)) {
      if(field==='key') continue;
      assert.deepEqual(found[field],value,`${kind} ${key(kind,expected)}: ${field}`);
    }
    checks++;
  }
}
const expectedVersions=loadMigrations(root).map(x=>x.version);
assert.deepEqual(actual.history.map(x=>x.version),expectedVersions);
console.log(`${checks} schema contract objects matched; all ${expectedVersions.length} migrations recorded.`);

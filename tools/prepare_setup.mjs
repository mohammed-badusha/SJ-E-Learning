import {writeFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {buildFreshBaseline} from './lib/fresh-baseline.mjs';

const root=resolve(import.meta.dirname,'..');
const baseline=buildFreshBaseline(root);
writeFileSync(resolve(root,'supabase/setup.sql'),baseline.sql,'utf8');
console.log(`Prepared guarded setup.sql with ${baseline.migrations.length} history entries; retired data operations excluded.`);

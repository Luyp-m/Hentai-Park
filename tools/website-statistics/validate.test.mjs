import test from 'node:test';
import assert from 'node:assert/strict';
import {validateSnapshot} from './validate.mjs';
const sample = () => ({schemaVersion:1,provider:'fixture',category:'science',region:'global',period:'2026-11',rows:[{rank:1,domain:'example.org'}]});
test('valid snapshot',()=>assert.deepEqual(validateSnapshot(sample()),sample()));
test('duplicate normalized',()=>{const s=sample();s.rows.push({rank:1,domain:'EXAMPLE.ORG'});assert.equal(validateSnapshot(s).rows.length,1)});
test('conflicting duplicate',()=>{const s=sample();s.rows.push({rank:2,domain:'example.org'});assert.throws(()=>validateSnapshot(s))});
for(const [name,patch] of Object.entries({empty:{rows:[]},category:{category:'unknown'},version:{schemaVersion:2},period:{period:'2026-13'},rank:{rows:[{rank:0,domain:'example.org'}]},domain:{rows:[{rank:1,domain:'https://example.org'}]},extra:{token:'fixture'}})){
  test(name,()=>assert.throws(()=>validateSnapshot({...sample(),...patch})));
}

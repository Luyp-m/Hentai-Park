import test from 'node:test';
import assert from 'node:assert/strict';
import {validateSnapshot,parseDirectory} from './validate.mjs';
const sample = () => ({schemaVersion:1,provider:'fixture',category:'science',region:'global',period:'2026-11',rows:[{rank:1,domain:'example.org'}]});
test('valid snapshot',()=>assert.deepEqual(validateSnapshot(sample()),sample()));
test('duplicate normalized',()=>{const s=sample();s.rows.push({rank:1,domain:'EXAMPLE.ORG'});assert.equal(validateSnapshot(s).rows.length,1)});
test('conflicting duplicate',()=>{const s=sample();s.rows.push({rank:2,domain:'example.org'});assert.throws(()=>validateSnapshot(s))});
for(const [name,patch] of Object.entries({empty:{rows:[]},category:{category:'unknown'},version:{schemaVersion:2},period:{period:'2026-13'},rank:{rows:[{rank:0,domain:'example.org'}]},domain:{rows:[{rank:1,domain:'https://example.org'}]},extra:{token:'fixture'}})){
  test(name,()=>assert.throws(()=>validateSnapshot({...sample(),...patch})));
}

const html = '<table data-version="1" data-provider="fixture" data-category="science" data-region="global" data-period="2026-11"><tr><td>1</td><td>Example.ORG.</td></tr></table>';
test('authorized table and JSON agree', () => {
  assert.deepEqual(parseDirectory(html), parseDirectory(JSON.stringify(sample())));
  assert.equal(parseDirectory(html.replace('</tr>', '<td>+5</td></tr>')).rows[0].change, 5);
});
test('adult requires explicit scope and matching version', () => {
  const adult = {...sample(), schemaVersion:2, category:'adult_video'};
  assert.throws(() => validateSnapshot(adult));
  assert.throws(() => validateSnapshot(sample(), {adult:true}));
  assert.deepEqual(validateSnapshot(adult, {adult:true}), adult);
  assert.throws(() => validateSnapshot({...adult,category:'science'}, {adult:true}));
});
test('reject changed or active markup and oversized input', () => {
  for (const text of [html.replace('tr>', 'th>'), html.replace('1</td>', '1</td><script></script>'),
    html + 'extra', html.replace('Example.ORG.', 'x.local'), ' '.repeat(4194305)]) {
    assert.throws(() => parseDirectory(text));
  }
});
test('unsafe numbers, non-ASCII and year zero', () => {
  for (const patch of [{change:2 ** 53}, {change:null}, {domain:'a.Kom'}, {domain:'a.org..'}]) {
    assert.throws(() => validateSnapshot({...sample(), rows:[{...sample().rows[0], ...patch}]}));
  }
  assert.throws(() => validateSnapshot({...sample(),period:'0000-10'}));
});
test('ties survive, conflicting changes reject the entire snapshot', () => {
  const s = sample();
  s.rows.push({rank:1,domain:'b.example.org'});
  assert.equal(validateSnapshot(s).rows.length, 2);
  s.rows.push({rank:1,domain:'Example.org.',change:-1});
  assert.throws(() => validateSnapshot(s));
});

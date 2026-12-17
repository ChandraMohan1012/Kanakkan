// Run with node test/dashboard_security.cjs from the Flutter project.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(__dirname + '/../../kanakkan_model/app.py', 'utf8');
const script = source.split('<script>')[1].split('</script>')[0];
const cells = [];
const body = {
  replaceChildren() { cells.length = 0; },
  insertRow() { return { insertCell() { const cell = {}; cells.push(cell); return cell; } }; }
};
const summary = {};
const table = { querySelector: () => body, classList: { add() {}, remove() {} } };
const context = {
  __HAS_ENV_CREDS__: false,
  document: { getElementById: id => id === 'scoreTable' ? table : summary }
};
vm.runInNewContext(script, context);
const input = '<b title="A&B">Payee</b>';
context.renderScorecard({
  status: 'trained', evaluation_method: input,
  rows: [{ payee: input, amount_inr: 50, actual: input, predicted: input, match: true }]
});
assert.deepEqual(cells.map(c => c.textContent).slice(0, 4), [input, '₹50', input, input]);
assert.equal(cells[5].textContent, '✓');
assert.ok(summary.innerHTML.includes('&lt;b title=&quot;A&amp;B&quot;&gt;Payee&lt;/b&gt;'));
context.renderScorecard({status: 'empty', message: input});
assert.equal(cells.length, 0);
assert.equal(summary.textContent, input);
async function testRotation() {
  let rotations = 0;
  let requests = 0;
  context.fetch = async (url, opts) => {
    if (url === '/api/auth/login' || url === '/api/auth/refresh') {
      if (url.endsWith('refresh')) {
        assert.equal(JSON.parse(opts.body).refresh_token, 'refresh-' + rotations);
        rotations++;
      }
      return {ok:true, json:async () => ({
        user_id:'test', access_token:'token-' + rotations,
        refresh_token:'refresh-' + rotations, expires_in:3600
      })};
    }
    requests++;
    return {status: opts.headers.Authorization === 'Bearer token-1' ? 200 : 401};
  };
  context.document.getElementById = () => ({value:'test'});
  const responses = await Promise.all([context.authFetch('/first',{}), context.authFetch('/second',{})]);
  assert.ok(responses.every(r => r.status === 200));
  assert.equal(rotations,1);
  assert.equal(requests,4);
  vm.runInContext('session.until = 0', context);
  await context.ensureAuth();
  assert.equal(rotations,2);
  assert.equal((await context.authFetch('/denied',{})).status,401);
  assert.equal(requests,6);
  assert.equal(vm.runInContext('session',context), null);
}
testRotation().catch(error => { console.error(error); process.exitCode = 1; });
assert.doesNotMatch(script, /(?:\.innerHTML|\bhtml|uHtml|aHtml)\s*\+?=\s*`/);

// Run with node test/dashboard_security.cjs from the Flutter project.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const appPath = fs.existsSync(path.join(__dirname, '../kanakkan_model/app.py'))
  ? path.join(__dirname, '../kanakkan_model/app.py')
  : path.join(__dirname, '../../kanakkan_model/app.py');
const source = fs.readFileSync(appPath, 'utf8');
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
testRotation()
  .then(() => testPredictValidationAndErrors())
  .catch(error => { console.error(error); process.exitCode = 1; });

async function testPredictValidationAndErrors() {
  // Error formatter tests
  assert.equal(
    context.formatApiError({ detail: [{ loc: ['body', 'amount_inr'], msg: 'Input should be greater than 0' }] }),
    'Please enter an amount greater than zero.'
  );
  assert.equal(
    context.formatApiError({
      detail: [
        { loc: ['body', 'payee'], msg: 'String should have at least 1 character' },
        { loc: ['body', 'hour'], msg: 'Input should be less than or equal to 23' }
      ]
    }),
    'Please enter a payee name. Please enter an hour between 0 and 23.'
  );
  assert.equal(context.formatApiError({ detail: 'Model not trained yet.' }), 'Model not trained yet.');
  assert.equal(
    context.formatApiError({ unexpected: { nested: true } }, 'Safe fallback'),
    'Safe fallback'
  );
  const nonJsonMsg = await context.readErrorResponse(
    { text: async () => '<html><body>502 Bad Gateway Traceback</body></html>' },
    'Safe fallback'
  );
  assert.equal(nonJsonMsg, 'Safe fallback');
  assert.ok(!nonJsonMsg.includes('[object Object]') && !nonJsonMsg.includes('Traceback'));

  // Client validation + recovery tests
  const elements = {
    pPayee: { value: 'Kailash' },
    pAmt: { value: '-100' },
    pHour: { value: '16' },
    predResult: {
      textContent: 'stale',
      replaceChildren(...nodes) { this.textContent = nodes.map(n => n.textContent).join(''); }
    },
    predictBtn: { disabled: false }
  };
  context.document = {
    getElementById: id => elements[id] || summary,
    createElement: () => ({ className: '', textContent: '' })
  };
  let fetchCalls = 0;
  context.ensureAuth = async () => ({ access_token: 'tok' });
  context.authFetch = async () => {
    fetchCalls++;
    return {
      ok: true,
      json: async () => ({ predicted_bucket: 'want', confidence_pct: 83.1, probabilities: { want: 83.1, need: 16.9 } })
    };
  };

  // Negative amount
  await context.testPredict();
  assert.equal(fetchCalls, 0);
  assert.equal(elements.predResult.textContent, 'Please enter an amount greater than zero.');
  assert.equal(elements.predictBtn.disabled, false);

  // Empty amount (must not coerce to 0)
  elements.pAmt.value = '';
  await context.testPredict();
  assert.equal(fetchCalls, 0);
  assert.equal(elements.predResult.textContent, 'Please enter an amount greater than zero.');

  // Invalid hours: 25, -1, 12.5, empty
  for (const hr of ['25', '-1', '12.5', '']) {
    elements.pAmt.value = '100';
    elements.pHour.value = hr;
    await context.testPredict();
    assert.equal(fetchCalls, 0);
    assert.equal(elements.predResult.textContent, 'Please enter an hour between 0 and 23.');
  }

  // Empty and whitespace-only payee
  for (const p of ['', '   ']) {
    elements.pPayee.value = p;
    elements.pHour.value = '16';
    await context.testPredict();
    assert.equal(fetchCalls, 0);
    assert.equal(elements.predResult.textContent, 'Please enter a payee name.');
  }

  // Network failure restores controls and shows safe message
  elements.pPayee.value = 'Bus';
  elements.pAmt.value = '20';
  elements.pHour.value = '9';
  const origAuthFetch = context.authFetch;
  context.authFetch = async () => { throw new Error('Failed to fetch'); };
  await context.testPredict();
  assert.equal(elements.predictBtn.disabled, false);
  assert.equal(elements.predResult.textContent, 'Unable to reach prediction service. Please try again.');

  // Subsequent valid prediction succeeds without refresh
  context.authFetch = origAuthFetch;
  await context.testPredict();
  assert.equal(fetchCalls, 1);
  assert.equal(elements.predictBtn.disabled, false);
  assert.ok(elements.predResult.innerHTML.includes('Predicted: WANT (83.1%)'));
}

assert.doesNotMatch(script, /(?:\.innerHTML|\bhtml|uHtml|aHtml)\s*\+?=\s*`/);

{
  const elem = () => ({
    style: {}, children: [], value:'all', textContent:'',
    appendChild(el) { this.children.push(el); },
    replaceChildren() { this.children = []; }
  });
  const ui = {diagMeta:elem(),diagFilter:elem(),diagRows:elem()};
  const doc = {getElementById:id=>ui[id],createElement:elem};
  const sandbox = {document:doc,__HAS_ENV_CREDS__:false};
  vm.runInNewContext(script, sandbox);
  vm.runInNewContext("diagnosticRows = [{id:'sample', occurred_at:'2026-12-30T04:00:00Z', screen:'edit_transaction', operation:'save', error_class:'StateError', frames:['dao.dart:42'], actions:[{at:'2026-12-30T03:59:59Z',action:'change_account'}],resolved:false}]; renderDiagnostics()",sandbox);
  assert.equal(ui.diagRows.children.length,1);
  assert.match(JSON.stringify(ui.diagRows.children),/change_account/);
  assert.match(JSON.stringify(ui.diagRows.children),/dao.dart:42/);
  ui.diagFilter.value='closed';
  sandbox.renderDiagnostics();
  assert.equal(ui.diagRows.children.length,0);
}

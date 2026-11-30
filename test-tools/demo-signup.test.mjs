import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';

// Exercise the actual Edge Function with fake Auth and quota HTTP responses.
const source = await readFile(new URL('../supabase/functions/demo-signup/index.ts', import.meta.url), 'utf8');
let handler;
const created = [];
vm.runInNewContext(stripTypeScriptTypes(source), {
  Response, TextDecoder, TextEncoder,
  Deno: {
    serve: fn => { handler = fn; },
    env: { get: name => ({ SUPABASE_ANON_KEY: 'public-test-key', SUPABASE_SERVICE_ROLE_KEY: 'private-test-key', SUPABASE_URL: 'https://example.test' })[name] }
  },
  fetch: async (url, options) => {
    if (url.endsWith('/rpc/reserve_demo_signup')) return Response.json(true);
    assert.ok(url.endsWith('/auth/v1/admin/users'));
    created.push(JSON.parse(options.body));
    return Response.json({}, { status: 201 });
  }
});
for (const role of ['survivor', 'caregiver', 'clinician', 'physician']) {
  const response = await handler(new Request('https://example.test/signup', {
    method: 'POST', headers: { apikey: 'public-test-key' },
    body: JSON.stringify({ username: 'fictional-user', password: 'fictional-password', role })
  }));
  assert.equal(response.status, 201);
  assert.equal(created.at(-1).user_metadata.steady_role, role === 'physician' ? 'clinician' : role);
}
for (const role of ['unknown', null, 42]) {
  const response = await handler(new Request('https://example.test/signup', {
    method: 'POST', headers: { apikey: 'public-test-key' },
    body: JSON.stringify({ username: 'fictional-user', password: 'fictional-password', role })
  }));
  assert.equal(response.status, 400);
}
assert.equal(created.length, 4);
console.log('PASS: signup accepts the three roles, normalizes legacy physician, and rejects unknown roles');

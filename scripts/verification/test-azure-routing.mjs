// Run inside the isolated mock ingress container, on the same network as Web.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';

let created;
const mock = createServer(async (req, res) => {
  let body = '';
  for await (const chunk of req.setEncoding('utf8')) body += chunk;
  if (req.method === 'POST' && req.url === '/api/incidents') {
    created = { ...JSON.parse(body), id: 42 };
    res.writeHead(201, { 'Content-Type': 'application/json', Location: '/api/incidents/42' });
    return res.end(JSON.stringify(created));
  }
  if (req.method === 'GET' && req.url === '/api/incidents/42' && created) {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    return res.end(JSON.stringify(created));
  }
  const ready = req.url === '/health/ready';
  res.writeHead(ready ? 503 : 200, { 'Content-Type': 'application/json', 'Cache-Control': 'public' });
  res.end(JSON.stringify(ready ? { status: 'unhealthy' } : {
    host: req.headers.host, method: req.method, url: req.url, body,
    forwarded: req.headers.forwarded, forwardedHost: req.headers['x-forwarded-host'],
  }));
});

mock.listen(80);
await once(mock, 'listening');
try {
  const origin = 'http://web:8080';
  const deadline = AbortSignal.timeout(15000);
  for (;;) {
    const index = await fetch(origin, { signal: deadline }).catch(error => {
      if (error.cause?.code !== 'ECONNREFUSED') throw error;
    });
    if (index) {
      assert.equal(index.status, 200);
      await index.body.cancel();
      break;
    }
    await delay(150, undefined, { signal: deadline });
  }

  const body = JSON.stringify({ title: 'Routing check', status: 'inProgress' });
  const post = await fetch(origin + '/api/incidents', {
    method: 'POST', body, redirect: 'error', signal: deadline, headers: { 'Content-Type': 'application/json' },
  });
  assert.equal(post.status, 201);
  const incident = await post.json();
  assert.deepEqual(incident, { ...JSON.parse(body), id: 42 });
  const location = post.headers.get('location');
  assert.equal(location, '/api/incidents/42');
  const get = await fetch(new URL(location, post.url), { redirect: 'error', signal: deadline });
  assert.equal(get.status, 200);
  assert.deepEqual(await get.json(), incident);

  const url = '/api/incidents/42?key=a%2Fb&key=c+d';
  const response = await fetch(origin + url, {
    method: 'PUT', body, redirect: 'error', signal: deadline,
    headers: { 'Content-Type': 'application/json', Forwarded: 'host=invalid', 'X-Forwarded-Host': 'invalid' },
  });
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), { host: 'opsforge-api', method: 'PUT', url, body });

  const readiness = await fetch(origin + '/health/ready', { redirect: 'error', signal: deadline });
  assert.equal(readiness.status, 503);
  assert.equal(readiness.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await readiness.json(), { status: 'unhealthy' });
  console.log('Azure routing mock passed');
} finally {
  mock.close();
  mock.closeAllConnections();
}

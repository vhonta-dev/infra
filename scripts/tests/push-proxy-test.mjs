import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, rm, symlink } from 'node:fs/promises';
import { createServer, createConnection } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';
import { createProxy, resolveDestination } from '../../gitops/apps/uchiva/push-proxy.mjs';

const publicAddress = '8.8.8.8';

test('CONNECT is limited to the approved provider hosts and pinned public HTTPS addresses', async () => {
  for (const host of ['web.push.apple.com', 'fcm.googleapis.com', 'updates.push.services.mozilla.com', 'wns2-db5p.notify.windows.com']) {
    assert.equal(await resolveDestination(`${host}:443`, async received => {
      assert.equal(received, host);
      return [publicAddress, '1.1.1.1'];
    }), publicAddress);
  }
  for (const authority of ['web.push.apple.com:80', 'https://web.push.apple.com:443', 'web.push.apple.com.evil.example:443', 'user@fcm.googleapis.com:443', '127.0.0.1:443', '[::1]:443', 'metadata.google.internal:443']) {
    await assert.rejects(resolveDestination(authority, async () => assert.fail('denied hostname must not be resolved')), /Forbidden destination/);
  }
  for (const address of ['127.0.0.1', '169.254.169.254', '10.42.0.1', '10.43.0.1', '192.168.1.5', '100.64.1.2', '199.36.153.8', '::1', '224.0.0.1', '0.0.0.0', '240.0.0.1']) {
    await assert.rejects(resolveDestination('web.push.apple.com:443', async () => [publicAddress, address]), /Forbidden address/);
  }
});

const listen = async server => {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return server.address().port;
};

async function tunnel(port, authority) {
  const socket = createConnection({ port, host: '127.0.0.1' });
  await once(socket, 'connect');
  socket.write(`CONNECT ${authority} HTTP/1.1\r\nHost: ${authority}\r\n\r\n`);
  let response = '';
  for await (const chunk of socket.iterator({ destroyOnReturn: false })) {
    response += chunk.toString();
    if (response.includes('\r\n\r\n')) break;
  }
  return { socket, response };
}

test('CONNECT transports bytes to the pinned address, rejects foreign hosts, and bounds tunnels', async t => {
  const echo = createServer(socket => socket.pipe(socket));
  const echoPort = await listen(echo);
  const pinned = [];
  const proxy = createProxy({
    resolve: async () => [publicAddress],
    open(address) {
      pinned.push(address);
      return createConnection({ host: '127.0.0.1', port: echoPort });
    },
  });
  const port = await listen(proxy);
  t.after(() => { proxy.close(); echo.close(); });
  const unauthorised = await tunnel(port, 'attacker.example:443');
  assert.match(unauthorised.response, /403 Forbidden/);
  unauthorised.socket.destroy();
  assert.equal(pinned.length, 0);
  const ordinary = await fetch(`http://127.0.0.1:${port}/forward`);
  assert.equal(ordinary.status, 405);
  assert.equal((await fetch(`http://127.0.0.1:${port}/healthz`)).status, 200);
  const sockets = [];
  for (let index = 0; index < 12; index++) {
    const { socket, response } = await tunnel(port, 'web.push.apple.com:443');
    assert.match(response, /200 Connection Established/);
    sockets.push(socket);
  }
  assert.deepEqual(pinned, Array(12).fill(publicAddress));
  const excess = await tunnel(port, 'web.push.apple.com:443');
  assert.match(excess.response, /503 Service Unavailable/);
  excess.socket.destroy();
  try {
    const returned = once(sockets[0], 'data');
    sockets[0].write('synthetic encrypted bytes');
    assert.equal((await returned)[0].toString(), 'synthetic encrypted bytes');
  } finally {
    for (const socket of sockets) socket.destroy();
  }
});


test('The proxy starts through a ConfigMap-style symlink', { timeout: 10_000 }, async () => {
  const directory = await mkdtemp(join(tmpdir(), 'uchiva-proxy-'));
  const entrypoint = join(directory, 'push-proxy.mjs');
  const source = fileURLToPath(new URL('../../gitops/apps/uchiva/push-proxy.mjs', import.meta.url));
  await symlink(source, entrypoint);
  const child = spawn(process.execPath, ['--max-old-space-size=32', entrypoint], {
    stdio: ['ignore', 'ignore', 'inherit'],
  });
  const exited = once(child, 'exit');
  try {
    for (let attempt = 0; attempt < 50; attempt++) {
      assert.equal(child.exitCode, null, 'Proxy process exited before starting');
      try {
        const response = await fetch('http://127.0.0.1:3128/healthz', { signal: AbortSignal.timeout(100) });
        await response.body?.cancel();
        if (response.status === 200) {
          assert.equal(child.exitCode, null);
          return;
        }
      } catch (error) {
        if (!(error instanceof TypeError) && error.name !== 'TimeoutError') throw error;
      }
      await delay(50);
    }
    assert.fail('Proxy health endpoint did not become ready');
  } finally {
    if (child.exitCode === null && child.signalCode === null) child.kill();
    await exited;
    await rm(directory, { recursive: true, force: true });
  }
});

import { Resolver } from 'node:dns/promises';
import { realpathSync } from 'node:fs';
import { createServer } from 'node:http';
import { BlockList, connect as connectSocket, isIPv4 } from 'node:net';
import { pathToFileURL } from 'node:url';

const approvedHosts = /^(web\.push\.apple\.com|fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com):443$/;
const excluded = new BlockList();
const forbiddenNetworks = [
  ['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10],
  ['127.0.0.0', 8], ['169.254.0.0', 16], ['172.16.0.0', 12],
  ['192.0.0.0', 24], ['192.0.2.0', 24], ['192.88.99.0', 24],
  ['192.168.0.0', 16], ['198.18.0.0', 15], ['198.51.100.0', 24],
  ['199.36.153.4', 30], ['199.36.153.8', 30], ['203.0.113.0', 24],
  ['224.0.0.0', 4], ['240.0.0.0', 4],
];
for (const [network, prefix] of forbiddenNetworks) excluded.addSubnet(network, prefix, 'ipv4');

export async function resolveDestination(authority, resolve) {
  const match = approvedHosts.exec(authority);
  if (!match) throw new Error('Forbidden destination');
  const addresses = await resolve(match[1]);
  // Reject mixed answers and connect directly to an approved IPv4 address.
  // A second hostname resolution cannot change the destination.
  if (!addresses.length || addresses.some(address => !isIPv4(address) || excluded.check(address, 'ipv4'))) {
    throw new Error('Forbidden address');
  }
  return addresses[0];
}

const resolver = new Resolver({ timeout: 3000, tries: 1 });

export function createProxy({ resolve = hostname => resolver.resolve4(hostname), open = address => connectSocket({ host: address, port: 443, family: 4 }) } = {}) {
  const proxy = createServer({ maxHeaderSize: 4096, headersTimeout: 5000, requestTimeout: 5000, keepAliveTimeout: 1000, connectionsCheckingInterval: 1000 }, (request, response) => {
    const health = request.method === 'GET' && request.url === '/healthz';
    response.writeHead(health ? 200 : 405, { Connection: 'close' }).end(health ? 'ok' : '');
  });
  proxy.maxConnections = 16;
  let tunnels = 0;
  proxy.on('connect', async (request, downstream, head) => {
    if (tunnels >= 12) {
      downstream.end('HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n');
      return;
    }
    tunnels++;
    let upstream;
    let connected = false;
    let resolved = false;
    let closed = false;
    let released = false;
    const release = () => {
      if (!released && closed && resolved) {
        released = true;
        tunnels--;
      }
    };
    const close = () => {
      closed = true;
      clearTimeout(deadline);
      downstream.destroy();
      upstream?.destroy();
      release();
    };
    const deny = () => {
      if (!downstream.destroyed) downstream.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n');
      upstream?.destroy();
    };
    const deadline = setTimeout(close, 20_000);
    downstream.setTimeout(8000, close);
    downstream.on('error', close).on('close', close);
    try {
      const address = await resolveDestination(request.url, resolve);
      if (closed) return;
      upstream = open(address);
      upstream.setTimeout(8000, close);
      upstream.on('error', () => connected ? close() : deny()).on('close', close);
      upstream.once('connect', () => {
        if (closed) return;
        connected = true;
        downstream.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        if (head.length) upstream.write(head);
        downstream.pipe(upstream);
        upstream.pipe(downstream);
      });
    } catch {
      deny();
    } finally {
      resolved = true;
      release();
    }
  });
  return proxy;
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  createProxy().listen(3128, '0.0.0.0');
}

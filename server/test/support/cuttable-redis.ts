import { connect, createServer, type AddressInfo, type Socket } from 'node:net';

/**
 * A TCP proxy in front of a real Redis whose line can be cut and mended, so a test can say
 * what a client does during an outage AND what reaches the real Redis afterwards.
 * `frozen` keeps connections open and carries nothing (`docker pause`); `stopped` drops them
 * and every new one (`docker stop`).
 */
export async function cuttableRedis(target: string) {
  const { hostname, port, password } = new URL(target);
  let outage: 'frozen' | 'stopped' | null = null;
  const pairs = new Set<{ client: Socket; redis: Socket }>();
  const server = createServer((client) => {
    client.on('error', () => {});
    if (outage === 'stopped') return void client.destroy();
    const redis = connect(Number(port), hostname);
    redis.on('error', () => {});
    const pair = { client, redis };
    pairs.add(pair);
    client.on('close', () => { redis.destroy(); pairs.delete(pair); });
    redis.on('close', () => client.destroy());
    if (outage !== 'frozen') { client.pipe(redis); redis.pipe(client); }
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  return {
    url: `redis://:${password}@127.0.0.1:${(server.address() as AddressInfo).port}`,
    cut(how: 'frozen' | 'stopped') {
      outage = how;
      for (const { client, redis } of pairs) {
        if (how === 'stopped') client.destroy();
        else { client.unpipe(redis).pause(); redis.unpipe(client).pause(); }
      }
    },
    mend() {
      if (outage === 'frozen') {
        for (const { client, redis } of pairs) { client.pipe(redis); redis.pipe(client); }
      }
      outage = null;
    },
    async close() {
      for (const { client } of pairs) client.destroy();
      await new Promise<void>((resolve) => server.close(() => resolve()));
    },
  };
}

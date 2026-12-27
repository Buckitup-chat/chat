// The acceptance of the recovery services against a local stack (README.md
// beside this file): the SDK harness twice, over six Elixir nodes directly and
// with three of them reached through gateways, one of which stops mid-run; then
// read API parity for every secret the two runs created.
//
//   node scripts/recovery_acceptance/run.mjs [work directory]

import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

import { checkParity, printParity } from './parity.mjs';
import { CHAIN, RELAYER_URL, RPC_URL, checkout, makeCertificate, start, startChain, startInstance, startPostgres, startRelayer, stop, stopAll, waitFor } from './stack.mjs';

const work = process.argv[2] ? resolve(process.argv[2]) : mkdtempSync(join(tmpdir(), 'recovery-acceptance-'));
mkdirSync(work, { recursive: true });
// The checkouts stay in the work directory; the data and the logs are each run's own
const run = process.env.RECOVERY_RUN_DIR || mkdtempSync(join(work, 'run-'));
const NODES = 6;
// The first ones: every scenario uses them
const BEHIND_GATEWAYS = 3;
const DOMAIN = 'recovery.localhost';

const instance = (name, port, more) => ({ name, host: `${name}.${DOMAIN}`, port, base: `https://${name}.${DOMAIN}:${port}`, ...more });
const gateways = [instance('gw1', 14501), instance('gw2', 14502)];
const nodes = Array.from({ length: NODES }, (_, i) => instance(`n${i + 1}`, 14511 + i, { node: true }));
const indexer = nodes.at(-1);

async function startStack(tls) {
  await startPostgres(run);
  await Promise.all([startChain(run), checkout(work, 'backitup-secret-recovery-sdk')]);
  await startRelayer(run, work);
  await Promise.all(gateways.map((gw) => startInstance(run, { ...gw, tls, env: { RECOVERY_GATEWAY: 'open' } })));

  // Two at a time: each runs all migrations
  for (let i = 0; i < NODES; i += 2) {
    await Promise.all(nodes.slice(i, i + 2).map(async (node, j) => {
      const through = i + j < BEHIND_GATEWAYS ? gateways.map(({ host, port }) => `${host}:${port}`) : [];
      node.id = await startInstance(run, { ...node, tls, gateways: through, env: { INDEXER_ENABLED: String(node === indexer) } });
      node.gatewayUrls = through.map((gw) => `https://${gw}/recovery/via/${node.id}`);
      console.log(`${node.name} is ${node.id}`);
    }));
  }
  // A gateway comes up on the connectivity switch's first tick, a minute after its
  // server; by then a tunnel client waits up to a minute more
  await Promise.all(nodes.flatMap(({ gatewayUrls }) => gatewayUrls).map((url) =>
    waitFor(`the tunnel behind ${url}`, async () => (await fetch(`${url}/health`)).ok, 180)));
}

/** One full harness run, its log in `logs/<name>.log`. Resolves with whether every scenario passed. */
async function harness(name, tls, entries) {
  const child = start(run, name, 'node', ['harness/run.mjs'], {
    cwd: join(work, 'backitup-secret-recovery-sdk'),
    env: { ...process.env, ...CHAIN, RPC_URL, RELAYER_URL, NODES: entries.join(','), REPORT: join(run, `${name}.json`), NODE_EXTRA_CA_CERTS: tls.ca, ONLY: process.env.ONLY ?? '' },
  });
  // It ends by itself
  child.stopping = true;
  return (await child.exited) === 0;
}

const logOf = (name) => readFileSync(join(run, 'logs', `${name}.log`), 'utf8');

/** Once a quorum is reached, deposits went through the first gateway and no release has come. */
async function stopGatewayMidRun(name) {
  await waitFor('the first quorum', () => /quorum reached/.test(logOf(name)), 900);
  await stop(gateways[0].name);
  console.log(`${gateways[0].name} stopped mid-run`);
}

async function main(tls) {
  await startStack(tls);
  const direct = nodes.map(({ id, base }) => `${id}@${base}/recovery/node`);
  const mixed = nodes.map(({ id, gatewayUrls }, i) => (gatewayUrls.length ? `${id}@${gatewayUrls.join(' ')}` : direct[i]));

  const runs = ['harness-direct', 'harness-gateways'];
  console.log(`harness runs: about 18 minutes, the time locks are real time; ${join(run, 'logs')}`);
  const directRun = harness(runs[0], tls, direct);
  const gatewayRun = harness(runs[1], tls, mixed);
  // A run that fails early never has a quorum
  await Promise.race([stopGatewayMidRun(runs[1]), gatewayRun]);
  const passed = await Promise.all([directRun, gatewayRun]);

  for (const name of runs) console.log(`\n${name}:\n${logOf(name).split('================= SUMMARY =================').at(-1).trim()}`);
  const throughGateway = logOf(gateways[1].name).match(/Recovery gateway: POST/g)?.length ?? 0;
  const fallThroughs = logOf(runs[1]).match(/^fall-through .*$/gm) ?? [];
  console.log(`\n${gateways[1].name} forwarded ${throughGateway} requests; ${fallThroughs.length} fell through to it, e.g.\n${fallThroughs[0] ?? 'none'}\n`);

  const reports = runs.map((name) => join(run, `${name}.json`));
  const parity = printParity(await checkParity(`${indexer.base}/recovery/api`, `${RELAYER_URL}/api`, reports));
  return passed.every(Boolean) && fallThroughs.length > 0 && parity;
}

const tls = makeCertificate(run, [...gateways, ...nodes].map(({ host }) => host));
// Node reads this once, at its start, so that `fetch` here trusts the instances
if (process.env.NODE_EXTRA_CA_CERTS !== tls.ca) {
  // Ctrl+C reaches the child too, which stops the stack
  process.on('SIGINT', () => {});
  const { status } = spawnSync(process.execPath, [import.meta.filename, work], { stdio: 'inherit', env: { ...process.env, NODE_EXTRA_CA_CERTS: tls.ca, RECOVERY_RUN_DIR: run } });
  process.exit(status ?? 1);
}
console.log(`work directory: ${work}, this run's: ${run}`);

for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => stopAll().then(() => process.exit(130)));

let ok = false;
try {
  ok = await main(tls);
  console.log(ok ? '\nACCEPTED' : '\nFAILED');
} catch (e) {
  console.error(e);
} finally {
  await stopAll();
}
process.exit(ok ? 0 : 1);

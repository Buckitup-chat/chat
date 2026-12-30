// The acceptance of the recovery services against a local stack (README.md
// beside this file): the SDK harness twice, over six Elixir nodes directly and
// with three of them reached through gateways, one of which stops mid-run; then
// read API parity for every secret the two runs created.
//
//   node scripts/recovery_acceptance/run.mjs [work directory]

import { spawn } from 'node:child_process';
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

import { checkParity, printParity, secretIds } from './parity.mjs';
import {
  CHAIN, PORTS, RELAYER_URL, RPC_URL, checkout, crashed, makeCertificate, requirePortsFree, sleep, start,
  startChain, startInstance, startPostgres, startRelayer, stop, stopAll, waitFor,
} from './stack.mjs';

const work = process.argv[2] ? resolve(process.argv[2]) : mkdtempSync(join(tmpdir(), 'recovery-acceptance-'));
mkdirSync(work, { recursive: true });
// The checkouts stay in the work directory; the data and the logs are each run's own
const run = process.env.RECOVERY_RUN_DIR || mkdtempSync(join(work, 'run-'));
const SDK = 'backitup-secret-recovery-sdk';
const SCENARIOS = 10;
const only = process.env.ONLY?.split(',').map((n) => n.trim()).filter(Boolean) ?? [];
const NODES = 6;
// The first ones: every scenario uses them
const BEHIND_GATEWAYS = 3;
const DOMAIN = 'recovery.localhost';

const instance = (name, port, more) => ({ name, host: `${name}.${DOMAIN}`, port, base: `https://${name}.${DOMAIN}:${port}`, ...more });
const gateways = [instance('gw1', 14501), instance('gw2', 14502)];
const nodes = Array.from({ length: NODES }, (_, i) => instance(`n${i + 1}`, 14511 + i, { node: true }));
const indexer = nodes.at(-1);

async function startStack(tls) {
  await requirePortsFree([...Object.values(PORTS), ...[...gateways, ...nodes].map(({ port }) => port)]);
  await startPostgres(run);
  await Promise.all([startChain(run), checkout(work, SDK)]);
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
  // server; by then a tunnel client waits up to a minute more. Asked rarely: the
  // gateway counts these requests against the harness's address
  await Promise.all(nodes.flatMap(({ gatewayUrls }) => gatewayUrls).map((url) =>
    waitFor(`the tunnel behind ${url}`, async () => (await fetch(`${url}/health`)).ok, { seconds: 180, every: 10_000 })));
}

/**
 * One harness run, its log in `logs/<name>.log`, its report in `<name>.json`.
 * Resolves with whether every scenario asked for passed.
 */
async function harness(name, tls, entries) {
  // A copy each: the harness writes its report beside itself
  const dir = join(work, SDK, name);
  rmSync(dir, { recursive: true, force: true });
  cpSync(join(work, SDK, 'harness'), dir, { recursive: true });
  rmSync(join(dir, 'out'), { recursive: true, force: true });

  const child = start(run, name, 'node', ['--import', join(import.meta.dirname, 'fall_through.mjs'), join(name, 'run.mjs')], {
    cwd: join(work, SDK),
    env: { ...process.env, ...CHAIN, RPC_URL, RELAYER_URL, NODES: entries.join(','), NODE_EXTRA_CA_CERTS: tls.ca, ONLY: only.join(',') },
  });
  // It ends by itself
  child.stopping = true;
  const code = await child.exited;
  const [report] = existsSync(join(dir, 'out')) ? readdirSync(join(dir, 'out')) : [];
  if (!report) throw new Error(`${name} ended without a report (${code}), see logs/${name}.log`);
  cpSync(join(dir, 'out', report), reportOf(name));
  const passed = JSON.parse(readFileSync(reportOf(name), 'utf8')).filter(({ status }) => status === 'PASS').length;
  const expected = only.length || SCENARIOS;
  if (passed !== expected) console.error(`${name}: ${passed} of ${expected} scenarios passed`);
  return code === 0 && passed === expected;
}

const reportOf = (name) => join(run, `${name}.json`);
const logOf = (name) => readFileSync(join(run, 'logs', `${name}.log`), 'utf8');

/**
 * Once a quorum is reached, deposits went through the first gateway and no
 * release has come. Resolves with how long the run's log is then.
 */
async function firstQuorum(name) {
  await waitFor('the first quorum', () => /quorum reached/.test(logOf(name)), { seconds: 900 });
  return logOf(name).length;
}

async function stopFirstGateway() {
  if (!(await stop(gateways[0].name))) throw new Error(`${gateways[0].name} was down before its planned stop`);
  console.log(`${gateways[0].name} stopped mid-run`);
}

/** `GET /shares/:id` through the gateway left: a held share of each node behind it, and an unknown one. */
async function checkHoldings(ids) {
  const ask = async (base, id) => {
    const res = await fetch(`${base}/shares/${id}`);
    if (res.status === 429) {
      await sleep(Number(res.headers.get('retry-after') ?? 5) * 1000);
      return ask(base, id);
    }
    return { status: res.status, version: (await res.json()).version };
  };

  let ok = true;
  for (const node of nodes.slice(0, BEHIND_GATEWAYS)) {
    const through = node.gatewayUrls.at(-1);
    let held;
    for (const id of ids) {
      const { status, version } = await ask(`${node.base}/recovery/node`, id);
      if (status === 200) { held = { id, version }; break; }
    }
    const known = held && await ask(through, held.id);
    const unknown = await ask(through, `0x${'0'.repeat(63)}1`);
    const right = known?.status === 200 && known.version === held.version && unknown.status === 404;
    console.log(`holding check of ${node.name} through ${gateways.at(-1).name}: held ${known?.status ?? 'none'}, unknown ${unknown.status}${right ? '' : ' WRONG'}`);
    ok &&= right;
  }
  return ok;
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
  const stoppedAt = await Promise.race([firstQuorum(runs[1]), gatewayRun.then(() => null)]);
  if (stoppedAt !== null) await stopFirstGateway();
  const passed = await Promise.all([directRun, gatewayRun]);

  for (const name of runs) console.log(`\n${name}:\n${logOf(name).split('================= SUMMARY =================').at(-1).trim()}`);
  // Only what the planned stop caused
  const afterStop = stoppedAt === null ? '' : logOf(runs[1]).slice(stoppedAt);
  const fallThroughs = afterStop.match(/^fall-through .*$/gm) ?? [];
  const reused = logOf(runs[1]).match(/^reused-nonce .*$/gm) ?? [];
  console.log(`\n${fallThroughs.length} requests fell through to ${gateways[1].name} after the stop, e.g.\n${fallThroughs[0] ?? 'none'}\n`);
  if (reused.length > 0) console.error(`${reused.length} with the nonce of the failed request, e.g.\n${reused[0]}`);

  const holdings = await checkHoldings(secretIds([reportOf(runs[1])]));
  const parity = printParity(await checkParity(`${indexer.base}/recovery/api`, `${RELAYER_URL}/api`, runs.map(reportOf)));
  return passed.every(Boolean) && fallThroughs.length > 0 && reused.length === 0 && holdings && parity && crashed.length === 0;
}

const SIGNALS = ['SIGINT', 'SIGTERM', 'SIGHUP'];
const tls = makeCertificate(run, [...gateways, ...nodes].map(({ host }) => host));
// Node reads this once, at its start, so that `fetch` here trusts the instances
if (process.env.NODE_EXTRA_CA_CERTS !== tls.ca) {
  const child = spawn(process.execPath, [import.meta.filename, work], {
    stdio: ['inherit', 'inherit', 'inherit', 'ipc'],
    env: { ...process.env, NODE_EXTRA_CA_CERTS: tls.ca, RECOVERY_RUN_DIR: run },
  });
  // The child stops the stack, and this process waits for it
  for (const signal of SIGNALS) process.on(signal, () => child.kill(signal));
  const code = await new Promise((done) => child.once('exit', done));
  if (code === 0 && !process.argv[2]) rmSync(work, { recursive: true, force: true });
  else console.log(`kept: ${work}`);
  process.exit(code ?? 1);
}
console.log(`work directory: ${work}, this run's: ${run}`);

const interrupt = () => stopAll().then(() => process.exit(130));
for (const signal of SIGNALS) process.on(signal, interrupt);
// The parent was killed outright
process.on('disconnect', interrupt);

let ok = false;
try {
  ok = await main(tls);
  const accepted = only.length > 0 ? `PARTIAL: only scenarios ${only.join(', ')} ran, nothing is accepted` : 'ACCEPTED';
  console.log(`\n${ok ? accepted : 'FAILED'}`);
} catch (e) {
  console.error(e);
  console.log('\nFAILED');
} finally {
  await stopAll();
}
process.exit(ok ? 0 : 1);

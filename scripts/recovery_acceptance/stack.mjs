// The local stack of the recovery acceptance: Postgres, the chain, the
// TypeScript relayer and the chat instances (README.md beside this file).
// `work` holds the checkouts, `run` the data and logs of one run; `stopAll` stops it.

import { spawn, execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { join, resolve } from 'node:path';

const HERE = import.meta.dirname;
export const CHAT_DIR = resolve(HERE, '../..');

// The OP Mainnet test deployment (pq_recovery_services § Acceptance)
export const CHAIN = {
  CHAIN_ID: '10',
  SECRET_RECOVERY_ADDRESS: '0x45907bD5636CCECE1819fCd6433DEC71C78F3BB3',
  KEY_REGISTRY_ADDRESS: '0x8364c4550CA2171A9bB2277B74C8B73ae2eBF21c',
};
const SDK_REVISION = '3900a8fceb3c5e66a1ef3267f25f90dc148c3197';
const BACKEND_REVISION = '9ba2ab0ffb96381c476c1bb891effffa3c4d0871';
const OP_RPC_URL = process.env.OP_RPC_URL || 'https://mainnet.optimism.io';
const REPOS = resolve(process.env.RECOVERY_REPOS || join(CHAT_DIR, '../../community-secret-sharing'));

export const PORTS = { pg: 15432, anvil: 18545, mongo: 17017, relayer: 13001 };
export const RPC_URL = `http://127.0.0.1:${PORTS.anvil}`;
export const RELAYER_URL = `http://127.0.0.1:${PORTS.relayer}`;

const children = new Map();
/** What exited by itself: a run with any is not accepted, whatever its results. */
export const crashed = [];
export const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

export async function waitFor(what, check, { seconds = 60, every = 500 } = {}) {
  for (let i = 0; i < (seconds * 1000) / every; i++) {
    // Whatever answers in place of a process that is gone is not of this run
    if (crashed.length > 0) throw new Error(`${crashed.join(', ')} exited while waiting for ${what}`);
    try { if (await check()) return; } catch { /* not up yet */ }
    await sleep(every);
  }
  throw new Error(`gave up waiting for ${what}`);
}

/** Refuses to start beside the leftovers of another run: they would answer in place of this one's. */
export async function requirePortsFree(ports) {
  const taken = (port) => new Promise((done) => {
    const server = createServer();
    server.once('error', () => done(true));
    server.listen(port, '127.0.0.1', () => server.close(() => done(false)));
  });
  const busy = [];
  for (const port of ports) if (await taken(port)) busy.push(port);
  if (busy.length > 0) throw new Error(`ports in use: ${busy.join(', ')}; is another run, or what is left of one, still up?`);
}

let ending = false;

/** Starts `command`, its output in `<run>/logs/<name>.log`. */
export function start(run, name, command, args, options = {}) {
  // An interrupted run is still starting its stack while that is being stopped
  if (ending) throw new Error(`${name} not started: the stack is stopping`);
  mkdirSync(join(run, 'logs'), { recursive: true });
  const log = openSync(join(run, 'logs', `${name}.log`), 'w');
  const child = spawn(command, args, { stdio: ['ignore', log, log], ...options });
  child.exited = new Promise((done) => {
    child.once('exit', done);
    child.once('error', (e) => { console.error(`${name}: ${e.message}`); done(-1); });
  });
  child.exited.then((code) => {
    children.delete(name);
    if (child.stopping) return;
    crashed.push(name);
    console.error(`${name} exited by itself (${code}), see logs/${name}.log`);
  });
  children.set(name, child);
  return child;
}

/** Resolves with whether there was a live process to stop. */
export async function stop(name) {
  const child = children.get(name);
  // False too for one that exited a moment ago
  if (!child?.kill('SIGTERM')) return false;
  child.stopping = true;
  const killer = setTimeout(() => child.kill('SIGKILL'), 15_000);
  await child.exited;
  clearTimeout(killer);
  return true;
}

// Postgres last: the instances still write while they stop
export async function stopAll() {
  ending = true;
  await Promise.all([...children.keys()].filter((name) => name !== 'postgres').map(stop));
  await stop('postgres');
}

/**
 * A checkout of its own at the revision the spec names, installed and built.
 * One kept from an earlier run is used again only for the same commit and patch.
 */
export function checkout(work, name) {
  const dir = join(work, name);
  const [revision, patch] = name === 'backitup-secret-recovery-sdk'
    ? [process.env.SDK_REVISION || SDK_REVISION, join(HERE, 'sdk-v3-chat.patch')]
    : [process.env.BACKEND_REVISION || BACKEND_REVISION];
  const commit = execFileSync('git', ['rev-parse', '--verify', `${revision}^{commit}`], { cwd: join(REPOS, name) }).toString().trim();
  const ready = join(dir, '.ready');
  const built = `${commit} ${patch ? createHash('sha256').update(readFileSync(patch)).digest('hex') : 'unpatched'}\n`;
  console.log(`${name} at ${commit}`);
  if (existsSync(ready) && readFileSync(ready, 'utf8') === built) return dir;
  const run = (command, ...args) => execFileSync(command, args, { cwd: dir, stdio: ['ignore', 'ignore', 'inherit'] });

  rmSync(ready, { force: true });
  // `--shared`: a commit fetched into the source later is here too
  if (!existsSync(dir)) execFileSync('git', ['clone', '-q', '--shared', '--no-checkout', join(REPOS, name), dir]);
  run('git', 'checkout', '-q', '-f', commit);
  run('git', 'clean', '-fdxq');
  // An SDK that has several URLs needs no patch
  if (patch && !readFileSync(join(dir, 'src/node/protocol.ts'), 'utf8').includes('urls:')) run('git', 'apply', patch);
  run('npm', 'ci', '--no-audit', '--no-fund', '--loglevel=error');
  run('npm', 'run', 'build');
  writeFileSync(ready, built);
  return dir;
}

export async function startPostgres(run) {
  const data = join(run, 'pg');
  if (!existsSync(data)) execFileSync('initdb', ['-D', data, '-U', 'postgres', '-A', 'trust', '-E', 'UTF8', '--no-sync'], { stdio: ['ignore', 'ignore', 'inherit'] });
  const settings = { port: PORTS.pg, listen_addresses: '127.0.0.1', unix_socket_directories: '', wal_level: 'logical', fsync: 'off', shared_buffers: '64MB', max_connections: 120 };
  start(run, 'postgres', 'postgres', ['-D', data, ...Object.entries(settings).flatMap(([key, value]) => ['-c', `${key}=${value}`])]);
  await waitFor('Postgres', () => psql('SELECT 1'));
}

const psql = (sql) => execFileSync('psql', ['-h', '127.0.0.1', '-p', PORTS.pg, '-U', 'postgres', '-Atc', sql], { stdio: ['ignore', 'pipe', 'ignore'] }).toString().trim();

export async function rpc(url, method, params = []) {
  const res = await fetch(url, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }) });
  const { result, error } = await res.json();
  if (error) throw new Error(`${method}: ${error.message}`);
  return result;
}

/**
 * A local chain with OP Mainnet's id, and the test deployment's own bytecode at
 * its own addresses. The contracts keep no constructor state in storage, so
 * code alone makes a fresh deployment.
 */
export async function startChain(run) {
  start(run, 'anvil', process.env.ANVIL || 'anvil', ['--chain-id', CHAIN.CHAIN_ID, '--port', PORTS.anvil, '--block-time', '2', '--silent']);
  await waitFor('anvil', () => rpc(RPC_URL, 'eth_chainId'));
  for (const address of [CHAIN.SECRET_RECOVERY_ADDRESS, CHAIN.KEY_REGISTRY_ADDRESS]) {
    const code = await rpc(OP_RPC_URL, 'eth_getCode', [address, 'latest']);
    if (code.length < 100) throw new Error(`no contract at ${address} on ${OP_RPC_URL}`);
    await rpc(RPC_URL, 'anvil_setCode', [address, code]);
  }
}

/** The relayer with anvil's first, public, test key; its own read API is the parity's reference. */
export async function startRelayer(run, work) {
  const dir = checkout(work, 'backitup-recovery-backend');
  mkdirSync(join(run, 'mongo'), { recursive: true });
  start(run, 'mongod', process.env.MONGOD || 'mongod', ['--dbpath', join(run, 'mongo'), '--port', PORTS.mongo, '--bind_ip', '127.0.0.1', '--wiredTigerCacheSizeGB', '0.25', '--quiet']);
  start(run, 'relayer', 'node', ['dist/main.js'], {
    cwd: dir,
    env: {
      ...process.env, ...CHAIN, RPC_URL, PORT: PORTS.relayer, START_BLOCK: '1',
      MONGODB_URL: `mongodb://127.0.0.1:${PORTS.mongo}/recovery`,
      DISPATCHER_PK: '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80',
      // The developer's own would start a real bot, or turn the reference indexer off
      TM_TOKEN: '', INDEXER_ENABLED: 'true',
      INDEXER_POLL_MS: '2000', INDEXER_BLOCKS_BEHIND: '1',
      // Two full runs at once, from one address
      GAS_BUDGET_PER_HOUR: '3000000000', CALLS_PER_CALLER_PER_HOUR: '1000', CALLS_PER_HOUR: '10000',
    },
  });
  await waitFor('the relayer', async () => (await fetch(`${RELAYER_URL}/api/health`)).ok);
}

/** One certificate for every instance, by an authority of the stack's own. */
export function makeCertificate(run, hosts) {
  const [ca, caKey, cert, key] = ['ca.pem', 'ca-key.pem', 'cert.pem', 'key.pem'].map((file) => join(run, file));
  const issue = (subject, out, keyOut, ...more) => execFileSync('openssl', ['req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-nodes', '-days', '30',
    '-subj', `/CN=${subject}`, '-keyout', keyOut, '-out', out, ...more], { stdio: 'ignore' });
  if (!existsSync(ca)) {
    issue('recovery acceptance CA', ca, caKey);
    issue('recovery acceptance', cert, key, '-CA', ca, '-CAkey', caKey, '-addext', 'basicConstraints=critical,CA:FALSE',
      '-addext', `subjectAltName=${hosts.map((host) => `DNS:${host}`).join(',')}`);
  }
  return { ca, cert, key };
}

// asdf picks versions by the directory, and an instance runs in its own
const toolVersions = () => Object.fromEntries(readFileSync(join(CHAT_DIR, '.tool-versions'), 'utf8').trim().split('\n')
  .map((line) => line.split(/\s+/)).map(([tool, version]) => [`ASDF_${tool.toUpperCase()}_VERSION`, version]));

/** Boots a chat instance and resolves with its node's id, or '' without one. */
export async function startInstance(run, { name, host, port, tls, node = false, gateways = [], env = {} }) {
  const cwd = join(run, name);
  mkdirSync(cwd, { recursive: true });
  if (psql(`SELECT 1 FROM pg_database WHERE datname = '${name}'`) !== '1') psql(`CREATE DATABASE ${name}`);

  start(run, name, 'elixir', ['-pa', join(CHAT_DIR, '_build/dev/lib/*/ebin'), join(HERE, 'instance.exs')], {
    cwd,
    env: {
      ...process.env, ...toolVersions(), ...CHAIN, RPC_URL, START_BLOCK: '1', CHAT_DIR,
      INSTANCE_HOST: host, PORT: port, PG_PORT: PORTS.pg, PG_DATABASE: name,
      TLS_CERT: tls.cert, TLS_KEY: tls.key, TLS_CA: tls.ca,
      RUN_NODE: String(node), NODE_GATEWAYS: gateways.join(' '), NODE_ALLOWED: String(node),
      INDEXER_ENABLED: 'false', NOTIFICATIONS_ENABLED: 'false', TM_TOKEN: '',
      ...env,
    },
  });

  let ready;
  await waitFor(`${name} (logs/${name}.log)`, () => {
    ready = readFileSync(join(run, 'logs', `${name}.log`), 'utf8').match(/^READY ?(.*)$/m);
    return ready || !children.has(name);
  }, { seconds: 120 });
  if (!ready) throw new Error(`${name} stopped while starting, see logs/${name}.log`);
  return ready[1];
}

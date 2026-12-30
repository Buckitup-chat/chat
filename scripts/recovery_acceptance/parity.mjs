// Read API parity (pq_recovery_services § Acceptance): every read endpoint
// answers the same JSON from the Elixir and the TypeScript indexer, for every
// secret in the harness reports.
//
//   node parity.mjs <elixir base> <typescript base> <report.json>…
//   e.g. https://chat.example/recovery/api https://relay.example/api out/report.json

import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { isDeepStrictEqual } from 'node:util';

// What MongoDB adds to its documents
const MONGO_FIELDS = ['_id', '__v', 'createdAt', 'updatedAt'];
const STRANGER = '0x000000000000000000000000000000000000dEaD';

const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

const strip = (value) => {
  if (Array.isArray(value)) return value.map(strip);
  if (value === null || typeof value !== 'object') return value;
  return Object.fromEntries(Object.entries(value).filter(([key]) => !MONGO_FIELDS.includes(key)).map(([key, v]) => [key, strip(v)]));
};

// A failed request is an answer too: retried and reported as any other difference
async function get(base, path) {
  try {
    const res = await fetch(base + path, { signal: AbortSignal.timeout(15_000) });
    const text = await res.text();
    try {
      return { status: res.status, body: strip(JSON.parse(text)) };
    } catch {
      return { status: res.status, error: `not JSON: ${text.slice(0, 200)}` };
    }
  } catch (e) {
    return { status: 0, error: e.cause?.code ?? e.message };
  }
}

const listOf = (body) => (Array.isArray(body) ? body : []);

/** The ids of the secrets the scenarios of `reports` created. */
export function secretIds(reports) {
  const lines = reports.flatMap((file) => JSON.parse(readFileSync(file, 'utf8'))).flatMap((r) => r.events ?? []);
  return [...new Set(lines.map((line) => line.match(/\bid=(0x[0-9a-f]{64})/i)?.[1]).filter(Boolean))];
}

export async function checkParity(elixir, typescript, reports) {
  const ids = secretIds(reports);
  if (ids.length === 0) throw new Error('the reports name no secret: nothing to compare');
  const differences = [];
  let compared = 0;

  // Equal means that both know the answer: two equal errors compare nothing.
  // The TypeScript API promises no order of the guardians, so theirs is not compared
  const same = async (path, order = (body) => body) => {
    let pair;
    // An indexer may be a pass behind, and a round may turn between the two reads
    for (let i = 0; i < 10; i++) {
      pair = await Promise.all([get(elixir, path), get(typescript, path)]);
      if (pair.every(({ status, error }) => status === 200 && !error) && isDeepStrictEqual(...pair.map(({ body }) => order(body)))) { compared++; return pair[0].body; }
      await sleep(3000);
    }
    differences.push({ path, elixir: pair[0], typescript: pair[1] });
    return pair[1].body;
  };
  const notEmpty = (path, body) => {
    if (Array.isArray(body) && body.length === 0) differences.push({ path, expected: 'at least one' });
    return listOf(body);
  };
  const bySlot = (shares) => Array.isArray(shares) ? shares.toSorted((a, b) => a.version - b.version || a.stealthAddress.localeCompare(b.stealthAddress)) : shares;

  for (const id of ids) {
    const secret = await same(`/secrets/${id}`);
    // Reported already, and the rest is asked by its fields
    if (!secret?.owner) continue;
    await same(`/secrets?owner=${secret.owner}`);
    await same(`/secrets/${id}/round-state`);
    await same(`/events?id=${id}&limit=500`);
    for (const account of new Set([secret.owner, secret.recoveryRecipient, STRANGER])) {
      await same(`/secrets/${id}/can-decrypt?account=${account}`);
    }
    const guardians = `/secrets/${id}/guardians`;
    for (const { stealthAddress } of notEmpty(guardians, await same(guardians, bySlot))) {
      await same(`/secrets/${id}/shares/${stealthAddress}`);
    }
  }

  // The guardians' wallets are in no secret: they are those that registered keys
  const registrations = '/events?name=StealthMetaAddressSet&limit=500';
  const registered = notEmpty(registrations, await same(registrations));
  for (const { args } of registered) await same(`/meta-address?wallet=${args.registrant}&scheme=${args.scheme}`);

  return { secrets: ids.length, wallets: registered.length, compared, differences };
}

export function printParity({ secrets, wallets, compared, differences }) {
  for (const difference of differences) console.log(JSON.stringify(difference, null, 2));
  console.log(`parity: ${secrets} secrets, ${wallets} wallets, ${compared} answers equal, ${differences.length} different`);
  return differences.length === 0;
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [elixir, typescript, ...reports] = process.argv.slice(2);
  if (reports.length === 0) {
    console.error('usage: node parity.mjs <elixir base> <typescript base> <report.json>…');
    process.exit(2);
  }
  process.exit(printParity(await checkParity(elixir, typescript, reports)) ? 0 : 1);
}

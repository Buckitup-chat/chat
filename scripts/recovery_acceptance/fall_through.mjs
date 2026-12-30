// Preloaded into the harness (`node --import`): logs each request to a node that
// failed at one gateway and went on to the next, with both nonces. It watches
// `fetch`, so it needs nothing of the SDK but the node protocol.

const VIA = /\/recovery\/via\/([^/]+)(\/shares(?:\/[^/]+\/release)?)$/;
const failures = new Map();
const plainFetch = globalThis.fetch;

globalThis.fetch = async (input, init) => {
  const url = String(input?.url ?? input);
  const [, node, path] = (init?.method === 'POST' && url.match(VIA)) || [];
  if (!node) return plainFetch(input, init);

  const { id = '', nonce } = JSON.parse(init.body);
  const request = `${node} ${path} ${id}`;
  const failed = failures.get(request);
  failures.delete(request);
  if (failed && failed.url !== url) {
    const kind = failed.nonce === nonce ? 'reused-nonce' : 'fall-through';
    console.log(`${kind} ${node} ${path}: ${failed.url} ${failed.why}, nonce ${failed.nonce} -> ${url}, nonce ${nonce}`);
  }

  try {
    const res = await plainFetch(input, init);
    if (res.status === 503 || res.status === 504) failures.set(request, { url, nonce, why: `answers ${res.status}` });
    return res;
  } catch (e) {
    failures.set(request, { url, nonce, why: e.cause?.code ?? e.name });
    throw e;
  }
};

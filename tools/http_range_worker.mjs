import { parentPort, workerData } from 'node:worker_threads';

const { url, signal, transfer, extent } = workerData;
const state = new Int32Array(signal);
const bytes = new Uint8Array(transfer);
const size = new BigUint64Array(extent);
const encoder = new TextEncoder();
let validator;

async function fetchRange(start, length) {
  const end = start + BigInt(length) - 1n;
  const headers = { Range: `bytes=${start}-${end}`, 'Accept-Encoding': 'identity' };
  if (validator !== undefined) headers['If-Match'] = validator;
  const response = await fetch(url, { headers, redirect: 'error', signal: AbortSignal.timeout(12000) });
  let reader;
  try {
    if (response.status === 412) throw new Error('remote FITS snapshot changed (HTTP 412)');
    if (response.status !== 206) throw new Error(`expected HTTP 206, received ${response.status}`);
    const range = /^bytes (\d+)-(\d+)\/(\d+)$/.exec(response.headers.get('content-range') ?? '');
    if (!range || BigInt(range[1]) !== start || BigInt(range[2]) !== end) {
      throw new Error('remote returned a different Content-Range');
    }
    const total = BigInt(range[3]);
    if (total <= end || total > 0xffff_ffff_ffff_ffffn) throw new Error('invalid remote FITS length');
    const etag = response.headers.get('etag');
    if (!etag || !/^"[\x21\x23-\x7e\x80-\xff]*"$/.test(etag)) {
      throw new Error('remote byte ranges require a strong ETag');
    }
    if (validator !== undefined && (etag !== validator || total !== size[0])) {
      throw new Error('remote FITS snapshot changed between ranges');
    }
    const coding = response.headers.get('content-encoding');
    if (coding && coding.toLowerCase() !== 'identity') throw new Error('expected identity Content-Encoding');
    const wireLength = response.headers.get('content-length');
    if (wireLength !== null && (!/^\d+$/.test(wireLength) || BigInt(wireLength) !== BigInt(length))) {
      throw new Error('remote Content-Length differs from the requested range');
    }
    reader = response.body.getReader();
    let done = 0;
    while (true) {
      const { value, done: eof } = await reader.read();
      if (eof) break;
      if (value.length > length - done) throw new Error('oversized HTTP range body');
      bytes.set(value, done);
      done += value.length;
    }
    if (done !== length) throw new Error('short HTTP range body');
    validator = etag;
    size[0] = total;
    return done;
  } finally {
    if (reader) await reader.cancel().catch(() => {});
    else if (response.body) await response.body.cancel().catch(() => {});
  }
}

parentPort.on('message', async ({ start, length }) => {
  try {
    Atomics.store(state, 1, await fetchRange(start, length));
    Atomics.store(state, 0, 1);
  } catch (error) {
    const { written } = encoder.encodeInto(error.message, bytes);
    Atomics.store(state, 1, written);
    Atomics.store(state, 0, -1);
  }
  Atomics.notify(state, 0);
});

import { closeSync, constants, fstatSync, openSync, readSync } from 'node:fs';
import { Worker } from 'node:worker_threads';

const headerBlock = 2880;
const transferLimit = 8 * 1024 * 1024;
const httpRequestLimit = 4096;
const httpTimeLimitMs = 120000;

function fileState(fd) {
  const stat = fstatSync(fd, { bigint: true });
  if (!stat.isFile()) throw new Error('input must be a regular file');
  return { size: stat.size, signature: [stat.dev, stat.ino, stat.size, stat.mtimeNs, stat.ctimeNs].join(':') };
}

function checkRange(size, offset, count) {
  if (count < 1 || count > transferLimit || offset < 0n || offset + BigInt(count) > size) {
    throw new Error('file range exceeds source or host budget');
  }
}

function localSource(path) {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK);
  let snapshot;
  try {
    snapshot = fileState(fd);
  } catch (error) {
    closeSync(fd);
    throw error;
  }
  return {
    size: snapshot.size,
    read(offset, count) {
      checkRange(snapshot.size, offset, count);
      const result = Buffer.allocUnsafe(count);
      let done = 0;
      while (done < count) {
        const bytes = readSync(fd, result, { offset: done, length: count - done, position: offset + BigInt(done) });
        if (bytes === 0) throw new Error('file ended during a range read');
        done += bytes;
      }
      return result;
    },
    finish() {
      if (fileState(fd).signature !== snapshot.signature) throw new Error('input changed during the command');
    },
    close() { closeSync(fd); },
  };
}

async function httpSource(path, headerAhead) {
  const url = new URL(path);
  if (url.username || url.password) throw new Error('remote URL must omit credentials');
  const signal = new SharedArrayBuffer(8);
  const transfer = new SharedArrayBuffer(transferLimit);
  const extent = new SharedArrayBuffer(8);
  const state = new Int32Array(signal);
  const total = new BigUint64Array(extent);
  const workerPath = new URL('./http_range_worker.mjs', import.meta.url);
  const worker = new Worker(workerPath, { workerData: { url: url.href, signal, transfer, extent } });
  // A failed worker may exit without notifying the synchronous Wasm caller.
  // The wait below has a separate deadline, and the worker is always terminated.
  worker.on('error', () => {});
  let requests = 0;
  let transferred = 0n;
  const deadline = performance.now() + httpTimeLimitMs;

  function fetchRange(start, count) {
    const waitMs = Math.min(15000, deadline - performance.now());
    if (requests >= httpRequestLimit || waitMs <= 0) throw new Error('HTTP command range or time budget exceeded');
    Atomics.store(state, 0, 0);
    worker.postMessage({ start, length: count });
    if (Atomics.wait(state, 0, 0, waitMs) === 'timed-out') throw new Error('HTTP range worker timed out');
    const result = Atomics.load(state, 0);
    const length = Atomics.load(state, 1);
    if (result === -1) throw new Error(Buffer.from(transfer, 0, length).toString('utf8'));
    if (result !== 1 || length !== count) throw new Error('HTTP worker returned an incomplete range');
    requests++;
    transferred += BigInt(count);
    return Buffer.from(transfer, 0, count);
  }

  try {
    // Keep the probe bytes so the core's first header read needs no second GET.
    const first = Buffer.from(fetchRange(0n, headerBlock));
    const size = total[0];
    let cached = first;
    let cachedStart = 0n;
    return {
      size,
      read(offset, count) {
        checkRange(size, offset, count);
        const relative = offset - cachedStart;
        if (relative >= 0n && relative + BigInt(count) <= BigInt(cached.length)) {
          const cursor = Number(relative);
          return cached.subarray(cursor, cursor + count);
        }
        if (count === headerBlock && headerAhead > 1) {
          const limit = BigInt(headerAhead * headerBlock);
          const remaining = size - offset;
          const fetchBytes = Number(limit < remaining ? limit : remaining);
          cached = Buffer.from(fetchRange(offset, fetchBytes));
          cachedStart = offset;
          return cached.subarray(0, count);
        }
        return fetchRange(offset, count);
      },
      finish() { return { requests, bytes: transferred.toString() }; },
      close() { return worker.terminate(); },
    };
  } catch (error) {
    await worker.terminate();
    throw error;
  }
}

export function openSource(path, { headerAhead = 1 } = {}) {
  return /^https?:\/\//i.test(path) ? httpSource(path, headerAhead) : localSource(path);
}

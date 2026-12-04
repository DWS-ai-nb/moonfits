import { randomUUID } from 'node:crypto';
import { link, open, readFile, unlink } from 'node:fs/promises';
import { basename, dirname, resolve } from 'node:path';
import { openSource } from './range_source.mjs';

const wasmPath = new URL('../_build/wasm/release/build/cmd/mfits/mfits.wasm', import.meta.url);
const usage = `Usage:
  node tools/mfits.mjs info FILE
  node tools/mfits.mjs header FILE HDU
  node tools/mfits.mjs schema FILE HDU
  node tools/mfits.mjs pixels FILE HDU START COUNT [--raw]
  node tools/mfits.mjs window FILE HDU AXIS_ORIGINS AXIS_SIZES [--raw]
  node tools/mfits.mjs world FILE HDU X Y
  node tools/mfits.mjs sky FILE HDU LONGITUDE LATITUDE WIDTH HEIGHT [--raw]
  node tools/mfits.mjs export-sky FILE HDU LONGITUDE LATITUDE WIDTH HEIGHT NEW_FILE
  node tools/mfits.mjs column FILE HDU NAME|#INDEX ROW COUNT [--raw]
  node tools/mfits.mjs checksum FILE [HDU]

FILE can be a local path or an HTTP(S) URL served with byte ranges and a strong ETag.
Pass --preserve-malformed-cards after FILE to retain legacy malformed header values.
Pass --header-ahead=N after a URL to prefetch up to N FITS header blocks per GET (1–16).
HDU, linear pixel, row, and column indices are zero-based. Window lists use FITS axis order, e.g. 2,4 16,16.`;

function command(argv) {
  const [operation, path, ...args] = argv;
  if (!path || !operation) throw new Error(usage);
  let preserve = false;
  let headerAhead = 1;
  while (args[0] === '--preserve-malformed-cards' || args[0]?.startsWith('--header-ahead=')) {
    const option = args.shift();
    if (option === '--preserve-malformed-cards') {
      preserve = true;
    } else {
      const value = option.slice('--header-ahead='.length);
      if (!/^(?:[1-9]|1[0-6])$/.test(value) || !/^https?:\/\//i.test(path)) {
        throw new Error('--header-ahead requires a URL and a block count from 1 to 16');
      }
      headerAhead = Number(value);
    }
  }
  const request = (...params) => ({
    path, headerAhead, args: preserve ? ['--preserve-malformed-cards', operation, ...params] : [operation, ...params],
  });
  const expected = { info: 0, header: 1, schema: 1, pixels: 3, window: 3, column: 4, world: 3, sky: 5 };
  if (operation === 'checksum' && args.length <= 1) return request(...args);
  if (operation === 'export-sky' && args.length === 6) {
    return { ...request(...args.slice(0, 5)), target: args[5] };
  }
  if (['pixels', 'window', 'column', 'sky'].includes(operation)) {
    const raw = args.length === expected[operation] + 1 && args.at(-1) === '--raw';
    if (raw) args.pop();
    if (args.length === expected[operation]) return request(...args, raw ? 'raw' : 'scaled');
  } else if (Object.hasOwn(expected, operation) && args.length === expected[operation]) {
    return request(...args);
  }
  throw new Error(usage);
}

async function writeNewFile(target, data) {
  const absolute = resolve(target);
  const stage = resolve(dirname(absolute), `.${basename(absolute)}.${randomUUID()}.part`);
  const file = await open(stage, 'wx');
  try {
    try {
      await file.writeFile(data);
      await file.sync();
    } finally {
      await file.close();
    }
    await link(stage, absolute);
  } finally {
    await unlink(stage);
  }
}

async function run({ path, args, headerAhead, target }) {
  const module = await WebAssembly.compile(await readFile(wasmPath));
  let input = Buffer.from(JSON.stringify(args), 'utf8');
  let output;
  let failure;
  const source = await openSource(path, { headerAhead });
  try {
    const instance = await WebAssembly.instantiate(module, { mfits: {
      read_range(position, count) {
        try {
          input = source.read(BigInt.asUintN(64, position), count);
          return input.length;
        } catch (error) {
          failure = error;
          return -1;
        }
      },
      input_word(index) {
        if (index + 4 <= input.length) return input.readUInt32LE(index);
        let result = 0;
        for (let i = 0; index + i < input.length; i++) result |= input[index + i] << (8 * i);
        return result;
      },
      output_size(size) {
        if (size < 0 || size > 32 * 1024 * 1024) throw new Error('host response limit exceeded');
        output = Buffer.allocUnsafe(size);
      },
      output_word(index, value) {
        if (index + 4 <= output.length) output.writeUInt32LE(value >>> 0, index);
        else for (let i = 0; index + i < output.length; i++) output[index + i] = value >>> (8 * i);
      },
    } });
    instance.exports.run(source.size, input.length);
    if (failure) throw failure;
    const result = JSON.parse(output.toString('utf8'));
    const network = source.finish();
    if (network !== undefined) result.http = network;
    if (target !== undefined && result.status === 'ok') {
      const data = Buffer.from(result.data, 'base64');
      await writeNewFile(target, data);
      result.data = { file: target, bytes: data.length.toString() };
    }
    return result;
  } finally {
    await source.close();
  }
}

const argv = process.argv.slice(2);
if (argv.length === 1 && ['--help', '-h', 'help'].includes(argv[0])) {
  console.log(usage);
} else {
  try {
    const result = await run(command(argv));
    console.log(JSON.stringify(result, null, 2));
    process.exitCode = result.status === 'ok' ? 0 : result.status === 'mismatch' ? 4 : 1;
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}

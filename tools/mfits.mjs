import { closeSync, constants, fstatSync, openSync, readSync } from 'node:fs';
import { readFile } from 'node:fs/promises';

const wasmPath = new URL('../_build/wasm/release/build/cmd/mfits/mfits.wasm', import.meta.url);
const usage = `Usage:
  node tools/mfits.mjs info FILE
  node tools/mfits.mjs header FILE HDU
  node tools/mfits.mjs schema FILE HDU
  node tools/mfits.mjs pixels FILE HDU START COUNT [--raw]
  node tools/mfits.mjs window FILE HDU AXIS_ORIGINS AXIS_SIZES [--raw]
  node tools/mfits.mjs column FILE HDU NAME|#INDEX ROW COUNT [--raw]
  node tools/mfits.mjs checksum FILE [HDU]

HDU, linear pixel, row, and column indices are zero-based. Window lists use FITS axis order, e.g. 2,4 16,16.`;

function fileState(fd) {
  const stat = fstatSync(fd, { bigint: true });
  if (!stat.isFile()) throw new Error('input must be a regular file');
  return { size: stat.size, signature: [stat.dev, stat.ino, stat.size, stat.mtimeNs, stat.ctimeNs].join(':') };
}

function command(argv) {
  const [operation, path, ...args] = argv;
  if (!path || !operation) throw new Error(usage);
  const expected = { info: 0, header: 1, schema: 1, pixels: 3, window: 3, column: 4 };
  if (operation === 'checksum' && args.length <= 1) return { path, args: [operation, ...args] };
  if (['pixels', 'window', 'column'].includes(operation)) {
    const raw = args.length === expected[operation] + 1 && args.at(-1) === '--raw';
    if (raw) args.pop();
    if (args.length === expected[operation]) return { path, args: [operation, ...args, raw ? 'raw' : 'scaled'] };
  } else if (Object.hasOwn(expected, operation) && args.length === expected[operation]) {
    return { path, args: [operation, ...args] };
  }
  throw new Error(usage);
}

async function run({ path, args }) {
  const module = await WebAssembly.compile(await readFile(wasmPath));
  let input = Buffer.from(JSON.stringify(args), 'utf8');
  let output;
  let failure;
  const fd = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK);
  try {
    const snapshot = fileState(fd);
    const instance = await WebAssembly.instantiate(module, { mfits: {
      read_range(position, count) {
        try {
          const offset = BigInt.asUintN(64, position);
          if (count < 0 || count > 8 * 1024 * 1024 || offset + BigInt(count) > snapshot.size) {
            throw new Error('file range exceeds source or host budget');
          }
          input = Buffer.allocUnsafe(count);
          let done = 0;
          while (done < count) {
            const bytes = readSync(fd, input, { offset: done, length: count - done, position: offset + BigInt(done) });
            if (bytes === 0) throw new Error('file ended during a range read');
            done += bytes;
          }
          return done;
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
    instance.exports.run(snapshot.size, input.length);
    if (failure) throw failure;
    if (fileState(fd).signature !== snapshot.signature) throw new Error('input changed during the command');
    return JSON.parse(output.toString('utf8'));
  } finally {
    closeSync(fd);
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

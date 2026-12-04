"""Cross-check the MoonFITS Wasm executable with Astropy 7.2 and NASA sample data."""

import argparse
import hashlib
import json
import math
import struct
import subprocess
import tempfile
from pathlib import Path

import astropy
import numpy as np
from astropy.io import fits

ROOT = Path(__file__).resolve().parents[1]
IUE_SHA256 = 'a1b604f9055035d46c5b95ca8ce0dd45b733b22bd3d772242a1aabf1b8f6517c'
NICMOS_SHA256 = 'c1c1652945cc2bff4a912d7393e15d9afc0cd3ff1de097591405ad7c9e7895d2'


def run(operation, path, *params, expect=0):
    argv = ['node', str(ROOT / 'tools/mfits.mjs'), operation, str(path), *map(str, params)]
    result = subprocess.run(argv, cwd=ROOT, capture_output=True, text=True, encoding='utf-8')
    assert result.returncode == expect, (argv, result.returncode, result.stdout[:2000], result.stderr)
    return json.loads(result.stdout)


def encode(value):
    if isinstance(value, (np.ndarray, list)):
        return [encode(item) for item in value]
    if isinstance(value, (np.bool_, bool)):
        return bool(value)
    if isinstance(value, (np.integer, int)):
        return str(value)
    if isinstance(value, (np.floating, float)):
        if math.isnan(value):
            return 'NaN'
        if math.isinf(value):
            return '-Infinity' if value < 0 else 'Infinity'
        return float(value)
    if isinstance(value, (np.complexfloating, complex)):
        return [encode(value.real), encode(value.imag)]
    return value


def make_reference_file(path):
    raw = (np.arange(3 * 192 * 128, dtype=np.int32) % 30000).reshape((3, 128, 192)).astype(np.int16)
    raw[1, 6, 8] = -32768
    image = fits.PrimaryHDU(raw)
    image.header['BSCALE'] = 0.5
    image.header['BZERO'] = 12
    image.header['BLANK'] = -32768
    image.header['OBJECT'] = "Source's spectrum / calibrated stack"
    image.header['LONGSTR'] = 'A longer FITS value / with quotes and a continuation. ' * 4
    for index in range(65):
        image.header.add_history(f'calibration operation {index:02}')
    ieee = fits.ImageHDU(np.array([[1.0, -0.25, np.nan], [np.inf, -np.inf, 0.0]], dtype=np.float32), name='IEEE')
    unsigned = fits.ImageHDU(np.array([0, 2**63, 2**64 - 1], dtype=np.uint64), name='UNSIGNED')
    doubles = fits.ImageHDU(np.array([3.0, -0.125, 8.5], dtype=np.float64), name='DOUBLE')
    labels = fits.TableHDU.from_columns([
        fits.Column(name='LABEL', format='A8', start=2, array=['Alpha', 'Beta', 'Gamma']),
        fits.Column(name='COUNT', format='I7', start=12, array=[2, -3, 64]),
        fits.Column(name='VALUE', format='D18.8', start=24, array=[-4.0, 0.125, 120.0]),
    ], name='ASCII')
    table = fits.BinTableHDU.from_columns([
        fits.Column(name='ID', format='K', array=[2**53 + 1, -2**63, 2**63 - 1]),
        fits.Column(name='CODE', format='4A', array=['AB', '2', 'XYZ']),
        fits.Column(name='SIGNED', format='J', array=[-12345, 0, 123456789]),
        fits.Column(name='RAWBYTE', format='B', array=[0, 127, 255]),
        fits.Column(name='TRUE', format='L', array=[True, False, True]),
        fits.Column(name='MASK', format='3X', array=[[1, 0, 1], [0, 0, 1], [0, 1, 0]]),
        fits.Column(name='MATRIX', format='4E', dim='(2,2)', unit='Jy', array=np.arange(12, dtype=np.float32).reshape((3, 2, 2))),
        fits.Column(name='COMPLEX', format='C', array=[1 + 2j, 3 - 4j, 5j]),
        fits.Column(name='COMPLEX_D', format='M', array=[-1.5j, 3.5 - 4j, -3j]),
        fits.Column(name='P16', format='PI()', array=np.array([[1, -32768], [], [32767]], dtype=object)),
        fits.Column(name='Q64', format='QD()', array=np.array([[8.0], [9.0, -12.0], []], dtype=object)),
        fits.Column(name='NULL_INT', format='I', null=-32768, array=[3, -32768, 8]),
    ], name='BINARY')
    table.header['THEAP'] = table.header['NAXIS1'] * table.header['NAXIS2'] + 64
    fits.HDUList([image, ieee, unsigned, doubles, labels, table]).writeto(path, checksum=True)
    # Astropy 7.2 can compute the ASCII checksum before writing space-filled gaps.
    with fits.open(path, mode='update', memmap=False) as written:
        written[4].add_checksum()
    return raw


def compare_hdus(path, reference):
    report = run('info', path)
    assert len(report['data']) == len(reference)
    for index, hdu in enumerate(reference):
        metadata = report['data'][index]
        assert int(metadata['data_offset']) == hdu.fileinfo()['datLoc']
        assert int(metadata['bitpix']) == hdu.header['BITPIX']
        assert metadata['axes'] == [str(hdu.header[f'NAXIS{a + 1}']) for a in range(hdu.header['NAXIS'])]
    return report


def independent_fixture(directory):
    path = directory / 'astropy.fits'
    raw = make_reference_file(path)
    with fits.open(path, memmap=False, checksum=True) as reference:
        info = compare_hdus(path, reference)
        assert [item['type'] for item in info['data']] == ['PRIMARY', 'IMAGE', 'IMAGE', 'IMAGE', 'TABLE', 'BINTABLE']
        for report, ext in zip(run('checksum', path)['data'], reference):
            assert ext.verify_checksum() == ext.verify_datasum() == 1
            assert report['checksum'] == report['datasum'] == 'match'

        origin, shape = '7,5,1', '4,3,1'
        expected = reference[0].data[1:2, 5:8, 7:11].flatten().tolist()
        moon = run('window', path, 0, origin, shape)
        assert moon['data'] == [None if math.isnan(value) else value for value in expected]
        assert int(moon['io']['bytes']) == int(info['io']['bytes']) + 24
        assert int(moon['io']['bytes']) < path.stat().st_size // 5
        assert run('window', path, 0, origin, shape, '--raw')['data'] == encode(raw[1:2, 5:8, 7:11].flatten())
        assert run('window', path, 0, '191,0,0', '2,1,1', expect=1)['status'] == 'error'
        cards = run('header', path, 0)['data']
        assert any('CONTINUE' == card[:8] for card in cards)
        assert sum(card.startswith('HISTORY') for card in cards) == 65
        assert any("Source''s spectrum / calibrated stack" in card for card in cards)

        for image in (1, 2, 3):
            assert run('pixels', path, image, 0, reference[image].data.size)['data'] == encode(reference[image].data.flatten())
        for name in ('LABEL', 'COUNT', 'VALUE'):
            assert run('column', path, 4, name, 0, 3)['data'] == encode(reference[4].data[name])
        for name in ('ID', 'CODE', 'SIGNED', 'RAWBYTE', 'TRUE', 'MASK', 'MATRIX', 'COMPLEX', 'COMPLEX_D', 'P16', 'Q64'):
            column = reference[5].data[name]
            if name == 'MATRIX':
                column = column.reshape((3, 4))
            assert run('column', path, 5, name, 0, 3)['data'] == encode(column), name
        assert run('column', path, 5, 'NULL_INT', 0, 3)['data'] == ['3', None, '8']
        assert run('column', path, 5, 'NULL_INT', 0, 3, '--raw')['data'] == ['3', '-32768', '8']
        schema = run('schema', path, 5)['data']
        matrix = next(column for column in schema['columns'] if column['name'] == 'MATRIX')
        assert matrix['dimensions'] == ['2', '2'] and matrix['unit'] == 'Jy'
    print(f'Astropy {astropy.__version__}: 6 HDUs; window read {moon["io"]["bytes"]}/{path.stat().st_size} bytes, '
          'including all headers; all 6 checksum pairs matched')

    damaged = directory / 'damaged.fits'
    data = bytearray(path.read_bytes())
    primary = int(info['data'][0]['data_offset'])
    data[primary + 53] ^= 8
    damaged.write_bytes(data)
    assert run('checksum', damaged, 0, expect=4)['data'] == [{'index': 0, 'datasum': 'mismatch', 'checksum': 'mismatch'}]
    data = bytearray(path.read_bytes())
    pointer = next(column for column in schema['columns'] if column['name'] == 'P16')
    start = int(info['data'][5]['data_offset']) + int(pointer['offset']) + 4
    struct.pack_into('>i', data, start, 2**31 - 1)
    damaged.write_bytes(data)
    assert 'outside the table heap' in run('column', damaged, 5, 'P16', 0, 1, expect=1)['error']
    data = bytearray(path.read_bytes())
    struct.pack_into('>i', data, start - 4, 3)
    damaged.write_bytes(data)
    assert 'exceeds the TFORM maximum' in run('column', damaged, 5, 'P16', 0, 1, expect=1)['error']
    damaged.write_bytes(path.read_bytes()[:-2880])
    assert run('info', damaged, expect=1)['status'] == 'error'
    print('Malformed data: changed checksums, heap offset/count violations, and a truncated HDU detected')


def compressed_extension(directory):
    path = directory / 'compressed.fits'
    fits.HDUList([
        fits.PrimaryHDU(),
        fits.CompImageHDU(np.arange(32, dtype=np.int16).reshape((4, 8)), compression_type='RICE_1'),
        fits.ImageHDU(np.array([255, 16], dtype=np.uint8), name='LATER'),
    ]).writeto(path)
    assert [item['type'] for item in run('info', path)['data']] == ['PRIMARY', 'COMPRESSED_IMAGE', 'IMAGE']
    assert run('pixels', path, 2, 0, 2)['data'] == ['255', '16']
    assert 'uncompressed image' in run('pixels', path, 1, 0, 1, expect=1)['error']


def actual_samples(nicmos, iue):
    if nicmos:
        assert hashlib.sha256(nicmos.read_bytes()).hexdigest() == NICMOS_SHA256
        with fits.open(nicmos, memmap=False) as reference:
            info = compare_hdus(nicmos, reference)
            assert [item['name'] for item in info['data']] == ['', 'SCI', 'ERR', 'DQ', 'SAMP', 'TIME']
            for index in (1, 3, 5):
                window = run('window', nicmos, index, '15,8', '6,5')
                assert window['data'] == encode(reference[index].data[8:13, 15:21].flatten())
                assert int(window['io']['bytes']) < nicmos.stat().st_size // 10
            print(f'NASA HST/NICMOS: 5 image extensions, {window["io"]["bytes"]}/{nicmos.stat().st_size} bytes for a 6×5 window')
    if iue:
        assert hashlib.sha256(iue.read_bytes()).hexdigest() == IUE_SHA256
        with fits.open(iue, memmap=False) as reference:
            compare_hdus(iue, reference)
            for name in ('WAVELENGTH', 'QUALITY', 'FLUX'):
                assert run('column', iue, 1, name, 0, 1)['data'] == encode(reference[1].data[name])
            print('NASA IUE/LWP: wavelength and all 640 quality and flux vector values match')


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument('--nicmos', type=Path)
    args.add_argument('--iue', type=Path)
    paths = args.parse_args()
    assert astropy.__version__ == '7.2.0'
    work = ROOT / '_build' / 'interop'
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        independent_fixture(Path(tmp))
        compressed_extension(Path(tmp))
        actual_samples(paths.nicmos, paths.iue)


if __name__ == '__main__':
    main()

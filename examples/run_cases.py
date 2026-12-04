"""Run all three MoonFITS review scenarios with the standard-library example archive."""

import json
import subprocess
import tempfile
from pathlib import Path

from make_demo import make_demo

ROOT = Path(__file__).resolve().parents[1]


def query(*args):
    command = ['node', str(ROOT / 'tools/mfits.mjs'), *map(str, args)]
    result = subprocess.run(command, cwd=ROOT, check=True, capture_output=True, encoding='utf-8')
    return json.loads(result.stdout)


def main():
    build = ROOT / '_build'
    build.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=build, prefix='examples-') as directory:
        path = Path(directory)
        archive = make_demo(path / 'observation.fits')

        image = query('sky', archive, 0, 120, -20, 2, 2)['data']
        assert image['origin'] == ['0', '0'] and image['center_pixel'] == [1, 1]
        assert image['values'] == ['10', '20', '50', None]
        print('1. Sky preview:', image['values'])

        cells = query('column', archive, 1, 'SPECTRUM', 0, 3)['data']
        assert cells == [[0.25, 0.5], [], [1, 2, 4]]
        print('2. Catalog spectral vectors:', cells)

        target = path / 'shareable-cutout.fits'
        query('export-sky', archive, 0, 120, -20, 2, 2, target)
        exported = query('info', target)['data']
        assert len(exported) == 1 and exported[0]['axes'] == ['2', '2']
        assert query('pixels', target, 0, 0, 4)['data'] == image['values']
        original = query('world', archive, 0, 1, 1)['data']
        assert query('world', target, 0, 1, 1)['data'] == original
        print('3. Reopened cutout FITS:', target.stat().st_size, 'bytes; WCS and pixels match')


if __name__ == '__main__':
    main()

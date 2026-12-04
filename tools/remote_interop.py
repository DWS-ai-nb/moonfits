"""Compare FITS zenithal coordinates with WCSLIB and exercise real HTTP ranges."""

import argparse
import hashlib
import json
import math
import re
import subprocess
import tempfile
import threading
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.request import Request, urlopen

import numpy as np
from astropy.io import fits
from astropy.wcs import WCS

from interop import ROOT, encode, make_reference_file, run

PUBLIC_HST = 'https://stpubdata.s3.amazonaws.com/hst/public/j8pu/j8pu0y010/j8pu0y010_drc.fits'
PUBLIC_HST_ETAG = '"5e11cfb6e59a128949e5fb3fce3a8fa3"'


def make_image(path, projection, *, rotated=False, swapped=False, unit='deg', galactic=False, legacy=False):
    data = ((np.arange(1024 * 1024, dtype=np.int32) % 32768) - 8192).astype(np.int16).reshape(1024, 1024)
    hdu = fits.PrimaryHDU(data)
    header = hdu.header
    longitude, latitude = ('GLON-', 'GLAT-') if galactic else ('RA---', 'DEC--')
    reference = [359.96, 23.4]
    matrix = [[-0.017, 0.003], [0.001, 0.013]]
    types = [longitude + projection, latitude + projection]
    if swapped:
        types.reverse()
        reference.reverse()
        matrix.reverse()
    scale = math.pi / 180 if unit == 'rad' else 1
    for i in (0, 1):
        axis = i + 1
        header[f'CTYPE{axis}'] = types[i]
        header[f'CUNIT{axis}'] = unit
        header[f'CRVAL{axis}'] = reference[i] * scale
        header[f'CRPIX{axis}'] = (540.5, 501.25)[i]
    if legacy:
        header['CDELT1'] = -0.017 * scale
        header['CDELT2'] = 0.013 * scale
        header['CROTA2'] = 12.0
    elif projection == 'SIN':
        for i, row in enumerate(matrix, 1):
            header[f'CDELT{i}'] = scale * 0.01
            header[f'PC{i}_1'], header[f'PC{i}_2'] = (row[0] / 0.01, row[1] / 0.01)
    else:
        for i, row in enumerate(matrix, 1):
            header[f'CD{i}_1'], header[f'CD{i}_2'] = (row[0] * scale, row[1] * scale)
    if rotated:
        header['LONPOLE'] = 133.0
    hdu.writeto(path)
    return WCS(header), data


def angular_difference(a, b):
    return abs((a - b + 180) % 360 - 180)


def check_world(path, wcs, *, swapped=False):
    largest_error = 0.0
    for x, y in ((539.5, 500.25), (488.1, 448.5), (0, 0), (1023, 1010)):
        # WCSLIB returns values in CTYPE order while MoonFITS always uses lon, lat.
        lon, lat = wcs.all_pix2world([[x, y]], 0)[0]
        if swapped:
            lon, lat = lat, lon
        coord = run('world', path, 0, x, y)['data']
        error = max(angular_difference(coord['longitude'], lon), abs(coord['latitude'] - lat))
        assert error < 1e-9, (path, x, y, error, coord, lon, lat)
        largest_error = max(error, largest_error)
        result = run('sky', path, 0, lon, lat, 1, 1)['data']
        assert np.allclose(result['center_pixel'], [x, y], rtol=0, atol=1e-9)
    return largest_error


@contextmanager
def range_server(contents):
    tag = '"' + hashlib.sha256(contents).hexdigest() + '"'
    total = len(contents)
    requests = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            range_value = self.headers.get('Range', '')
            condition = self.headers.get('If-Match')
            requests.append((self.path, range_value, condition))
            if self.path == '/full':
                self.send_response(200)
                self.send_header('Content-Length', str(total))
                self.end_headers()
                return
            match = re.fullmatch(r'bytes=(\d+)-(\d+)', range_value)
            if not match:
                self.send_error(400)
                return
            start, end = map(int, match.groups())
            if self.path == '/mutate' and condition:
                self.send_error(412)
                return
            if not 0 <= start <= end < total:
                self.send_error(416)
                return
            response_start = start + 1 if self.path == '/wrong' else start
            response_tag = tag
            if self.path == '/weak':
                response_tag = f'W/{tag}'
            if self.path == '/stale' and condition:
                response_tag = '"replacement"'
            self.send_response(206)
            self.send_header('ETag', response_tag)
            self.send_header('Content-Range', f'bytes {response_start}-{end}/{total}')
            if self.path == '/encoding':
                self.send_header('Content-Encoding', 'gzip')
            self.send_header('Content-Length', str(end - start + 1))
            self.end_headers()
            body = contents[start:end + 1]
            try:
                self.wfile.write(body[:-1] if self.path == '/short' else body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        yield f'http://127.0.0.1:{server.server_address[1]}', requests, tag
    finally:
        server.shutdown()
        server.server_close()
        worker.join()


def remote_fail(url, lon, lat):
    command = ['node', str(ROOT / 'tools/mfits.mjs'), 'sky', url, '0', str(lon), str(lat), '4', '3']
    response = subprocess.run(command, capture_output=True, text=True, cwd=ROOT, timeout=20)
    assert response.returncode == 1 and not response.stdout, response
    return response.stderr.strip()


def check_remote(path, wcs, data):
    contents = path.read_bytes()
    lon, lat = wcs.all_pix2world([[620, 504]], 0)[0]
    with range_server(contents) as (base, requests, tag):
        result = run('sky', base + '/ok', 0, lon, lat, 8, 6)
        values = result['data']
        assert values['origin'] == ['616', '501'] and values['shape'] == [8, 6]
        assert values['values'] == encode(data[501:507, 616:624].flatten())
        assert result['http'] == {'requests': 7, 'bytes': '2976'}
        assert len(requests) == 7 and requests[0] == ('/ok', 'bytes=0-2879', None)
        assert all(entry[2] == tag for entry in requests[1:])

        lon_edge, lat_edge = wcs.all_pix2world([[0, 0]], 0)[0]
        clipped = run('sky', base + '/ok', 0, lon_edge, lat_edge, 6, 4)['data']
        assert clipped['origin'] == ['0', '0'] and clipped['shape'] == [3, 2]
        assert clipped['values'] == encode(data[:2, :3].flatten())
        failures = {
            '/full': 'expected HTTP 206', '/wrong': 'different Content-Range',
            '/weak': 'require a strong ETag', '/mutate': 'HTTP 412',
            '/stale': 'changed between ranges', '/encoding': 'identity Content-Encoding',
            '/short': 'terminated',
        }
        for route, expected in failures.items():
            error = remote_fail(base + route, lon, lat)
            assert expected in error, (route, expected, error)
    print(f'HTTP Range + sky cutout: {result["http"]["requests"]} GETs, '
          f'{result["http"]["bytes"]}/{len(contents)} bytes, exact pixels; 7 invalid-response cases rejected')


def check_remote_heap(path):
    make_reference_file(path)
    contents = path.read_bytes()
    details = run('info', path)
    header_bytes = int(details['io']['bytes'])
    with range_server(contents) as (base, requests, tag):
        # One 16-byte Q descriptor and precisely two 8-byte float elements.
        result = run('column', base + '/ok', 5, 'Q64', 1, 1)
        assert result['data'] == [[9.0, -12.0]]
        assert int(result['http']['bytes']) == header_bytes + 32
        assert all(request[2] == tag for request in requests[1:])
        normal_requests = result['http']['requests']
        prefetched = run('column', base + '/ok', '--header-ahead=4', 5, 'Q64', 1, 1)
        assert prefetched['data'] == result['data']
        assert prefetched['http']['requests'] < normal_requests
        assert int(prefetched['http']['bytes']) < len(contents)
    print(f'HTTP Range + Q column: requested descriptor and 2 values; {result["http"]["bytes"]}/{len(contents)} bytes')
    print(f'Header read-ahead: {normal_requests} -> {prefetched["http"]["requests"]} GETs; '
          f'{prefetched["http"]["bytes"]} response bytes')


def check_fits_export(directory):
    path = directory / 'scaled-source.fits'
    wcs, data = make_image(path, 'TAN')
    data[502, 619] = -32768
    source = fits.PrimaryHDU(data, header=wcs.to_header())
    header = source.header
    header['BSCALE'] = 0.5
    header['BZERO'] = 12
    header['BLANK'] = -32768
    header['BUNIT'] = 'Jy'
    source.writeto(path, overwrite=True, checksum=True)
    lon, lat = wcs.all_pix2world([[620, 504]], 0)[0]
    exported = directory / 'cutout.fits'
    with range_server(path.read_bytes()) as (base, _, _):
        result = run('export-sky', base + '/ok', 0, lon, lat, 8, 6, exported)
    content = exported.read_bytes()
    assert int(result['data']['bytes']) == len(content) == 5760
    assert result['http'] == {'requests': 7, 'bytes': '2976'}
    with fits.open(exported, do_not_scale_image_data=True) as raw:
        hdu = raw[0]
        hdu.verify('exception')
        assert hdu.header['BUNIT'] == 'Jy' and hdu.header['BLANK'] == -32768
        assert hdu.header['BSCALE'] == 0.5 and hdu.header['BZERO'] == 12
        assert 'CHECKSUM' not in hdu.header and 'DATASUM' not in hdu.header
        np.testing.assert_array_equal(hdu.data, data[501:507, 616:624])
        points = np.array([[0, 0], [4, 3], [7, 5]])
        np.testing.assert_allclose(
            WCS(hdu.header).all_pix2world(points, 0), wcs.all_pix2world(points + [616, 501], 0),
            rtol=0, atol=1e-9,
        )
    with fits.open(exported) as physical:
        assert np.isnan(physical[0].data[1, 3])
        assert physical[0].data[0, 0] == data[501, 616] * 0.5 + 12
    extra = subprocess.run(
        ['node', str(ROOT / 'tools/mfits.mjs'), 'export-sky', str(path), '0', str(lon), str(lat), '8', '6', str(exported)],
        capture_output=True, text=True, cwd=ROOT,
    )
    assert extra.returncode == 1 and 'EEXIST' in extra.stderr
    assert exported.read_bytes() == content and not list(directory.glob('.*.part'))
    print('FITS export: Astropy checks new HDU, unchanged stored pixels and correct sky coordinates')


def check_public_hst():
    request = Request(PUBLIC_HST, headers={'Range': 'bytes=0-2879', 'Accept-Encoding': 'identity'})
    with urlopen(request, timeout=15) as response:
        assert response.status == 206 and response.headers['ETag'] == PUBLIC_HST_ETAG
        assert response.headers['Content-Range'] == 'bytes 0-2879/224202240'
    with fits.open(PUBLIC_HST, use_fsspec=True, fsspec_kwargs={'block_size': 65536}, memmap=False) as reference:
        science = reference[1]
        wcs = WCS(science.header)
        assert not wcs.has_distortion
        longitude, latitude = wcs.all_pix2world([[32, 11]], 0)[0]
        expected = encode(science.section[10:13, 30:34].flatten())
    result = run('sky', PUBLIC_HST, 1, longitude, latitude, 4, 3)
    assert result['data']['origin'] == ['30', '10']
    assert result['data']['values'] == expected
    assert result['http'] == {'requests': 51, 'bytes': '138288'}
    print('Public HST archive: 12 pixels match Astropy; 51 GETs, 138288/224202240 bytes')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--public-hst', action='store_true', help='Also verify the public HST archive with Astropy fsspec and HTTPS')
    options = parser.parse_args()
    base = ROOT / '_build' / 'interop'
    base.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=base) as temp:
        directory = Path(temp)
        check_remote_heap(directory / 'heap.fits')
        check_fits_export(directory)
        maximum = 0.0
        for projection, kwargs in (
            ('TAN', {}), ('SIN', {}), ('ARC', {'swapped': True, 'rotated': True}),
            ('STG', {'unit': 'rad', 'rotated': True}), ('ZEA', {'galactic': True}),
            ('TAN', {'legacy': True}),
        ):
            path = directory / f'{projection}-{len(kwargs)}.fits'
            wcs, data = make_image(path, projection, **kwargs)
            maximum = max(maximum, check_world(path, wcs, swapped=kwargs.get('swapped', False)))
            if projection == 'TAN' and not kwargs:
                check_remote(path, wcs, data)
        print(f'WCSLIB comparison: five projections and legacy CROTA2, max error {maximum:.3g} deg')
    if options.public_hst:
        check_public_hst()


if __name__ == '__main__':
    main()

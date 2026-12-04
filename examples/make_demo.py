"""Write a small FITS image with a catalog extension using only the Python standard library."""

import argparse
import struct
from pathlib import Path


def hdu(cards, data):
    records = ''.join(f'{name:<8}= {value:>20}'.ljust(80) for name, value in cards) + 'END'.ljust(80)
    header = records.encode('ascii')
    return header + b' ' * (-len(header) % 2880) + data + bytes(-len(data) % 2880)


def make_demo(path):
    primary = hdu([
        ('SIMPLE', 'T'), ('BITPIX', '16'), ('NAXIS', '2'), ('NAXIS1', '4'), ('NAXIS2', '3'),
        ('EXTEND', 'T'), ('OBJECT', "'Demo detector / cutout'"), ('BLANK', '-32768'),
        ('CTYPE1', "'RA---TAN'"), ('CTYPE2', "'DEC--TAN'"), ('CRPIX1', '2.0'), ('CRPIX2', '2.0'),
        ('CRVAL1', '120.0'), ('CRVAL2', '-20.0'), ('CD1_1', '-0.01'), ('CD2_2', '0.01'),
    ], struct.pack('>12h', 10, 20, 30, 40, 50, -32768, 70, 80, 90, 100, 110, 120))
    rows = bytearray()
    heap = bytearray()
    for identifier, flux, spectrum in [(10, 0.5, [0.25, 0.5]), (11, 1.25, []), (12, 3.0, [1.0, 2.0, 4.0])]:
        rows.extend(struct.pack('>qfii', identifier, flux, len(spectrum), len(heap)))
        for element in spectrum:
            heap.extend(struct.pack('>f', element))
    catalog = hdu([
        ('XTENSION', "'BINTABLE'"), ('BITPIX', '8'), ('NAXIS', '2'), ('NAXIS1', '20'), ('NAXIS2', '3'),
        ('PCOUNT', str(len(heap))), ('GCOUNT', '1'), ('TFIELDS', '3'), ('EXTNAME', "'SOURCES'"),
        ('TTYPE1', "'ID'"), ('TFORM1', "'K'"), ('TTYPE2', "'FLUX'"), ('TFORM2', "'E'"),
        ('TUNIT2', "'Jy'"), ('TTYPE3', "'SPECTRUM'"), ('TFORM3', "'1PE(3)'"),
    ], bytes(rows + heap))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(primary + catalog)
    return path


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', type=Path)
    print(make_demo(parser.parse_args().path))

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
    ], struct.pack('>12h', 10, 20, 30, 40, 50, -32768, 70, 80, 90, 100, 110, 120))
    catalog = hdu([
        ('XTENSION', "'BINTABLE'"), ('BITPIX', '8'), ('NAXIS', '2'), ('NAXIS1', '12'), ('NAXIS2', '3'),
        ('PCOUNT', '0'), ('GCOUNT', '1'), ('TFIELDS', '2'), ('EXTNAME', "'SOURCES'"),
        ('TTYPE1', "'ID'"), ('TFORM1', "'K'"), ('TTYPE2', "'FLUX'"), ('TFORM2', "'E'"),
        ('TUNIT2', "'Jy'"),
    ], b''.join(struct.pack('>qf', identifier, flux) for identifier, flux in [(10, 0.5), (11, 1.25), (12, 3.0)]))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(primary + catalog)
    return path


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', type=Path)
    print(make_demo(parser.parse_args().path))

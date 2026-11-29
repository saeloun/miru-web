"""Inventory extracted public-image ELF files; this does not prove dlopen/symbol compatibility."""
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys


def parse_elf(header, output):
    if len(header) < 64 or header[:7] != b'\x7fELF\x02\x01\x01':
        raise ValueError('Expected a complete ELF64 little-endian header')
    kind, machine = struct.unpack_from('<HH', header, 16)
    if machine != 62:
        raise ValueError('Unexpected ELF architecture')
    if 'ELF Header:' not in output:
        raise ValueError('Missing readelf header')
    interpreter = re.findall(r'\[Requesting program interpreter: ([^\]]+)\]', output)
    if len(interpreter) != len(re.findall(r'^\s*INTERP\s', output, re.MULTILINE)):
        raise ValueError('Unparsed ELF interpreter')
    if len(interpreter) > 1 or interpreter and interpreter != ['/lib/ld-musl-x86_64.so.1']:
        raise ValueError('Unexpected ELF interpreter')
    needed = re.findall(r'\(NEEDED\).*Shared library: \[([^\]]+)\]', output)
    if len(needed) != output.count('(NEEDED)'):
        raise ValueError('Unparsed ELF dependency')
    return {'type': kind, 'interpreter': interpreter[0] if interpreter else None,
            'needed': needed, 'classification': 'MUSL_INTERPRETER' if interpreter else 'STATIC_OR_SHARED_UNKNOWN'}


def inspect_elf(path, root):
    if path.is_symlink() or not path.is_file():
        return None
    with path.open('rb') as stream:
        header = stream.read(64)
    if header[:4] != b'\x7fELF':
        return None
    output = subprocess.check_output(['readelf', '--wide', '--file-header', '--program-headers', '--dynamic', str(path)],
                                     text=True, env={'PATH': os.environ['PATH'], 'LANG': 'C', 'LC_ALL': 'C'})
    record = parse_elf(header, output)
    with path.open('rb') as stream:
        record.update(path=str(path.relative_to(root)), sha256=hashlib.file_digest(stream, 'sha256').hexdigest(), readelf=output)
    return record


def inventory(root):
    if root.is_symlink() or not root.is_dir():
        raise ValueError('Expected an extracted image directory')
    records = []
    def traversal_failed(error):
        raise error
    for parent, directories, files in os.walk(root, followlinks=False, onerror=traversal_failed):
        directories[:] = sorted(name for name in directories if not (Path(parent) / name).is_symlink())
        for name in sorted(files):
            record = inspect_elf(Path(parent) / name, root)
            if record is not None:
                records.append(record)
    paths = [record['path'] for record in records]
    system = {Path(path).name for path in paths if Path(path).parent == Path('usr/lib')}
    gems = {Path(path).name for path in paths if path.startswith('usr/local/bundle/')}
    required = {'ruby': 'usr/local/bin/ruby' in paths,
                'chromium': any(path.startswith('usr/lib/') and Path(path).name == 'chromium' for path in paths),
                'nokogiri': 'nokogiri.so' in gems, 'pg': 'pg_ext.so' in gems, 'ffi': 'ffi_c.so' in gems,
                'nokogiri_system_libraries': any(
                    record['path'].startswith('usr/local/bundle/') and Path(record['path']).name == 'nokogiri.so'
                    and {'libxml2.so.2', 'libxslt.so.1'} <= set(record['needed']) for record in records),
                'system_libxml2': any(name.startswith('libxml2.so') for name in system),
                'openexr': any(name.startswith('libOpenEXR') for name in system)}
    for record in records:
        print(json.dumps(record, sort_keys=True))
    print(json.dumps({'elf_count': len(records), 'required_coverage': required,
                      'symbol_and_dlopen_compatibility': 'UNKNOWN'}, sort_keys=True))
    if not all(required.values()):
        raise ValueError('Required native ELF inventory is incomplete')


if __name__ == '__main__':
    inventory(Path(sys.argv[1]))

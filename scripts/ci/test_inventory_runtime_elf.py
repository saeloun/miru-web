import struct
import tempfile
import contextlib
import io
from pathlib import Path
import unittest
from unittest.mock import patch

from inventory_runtime_elf import inspect_elf, inventory, parse_elf


class ElfInventoryTest(unittest.TestCase):
    def header(self, machine=62):
        header = bytearray(64)
        header[:7] = b'\x7fELF\x02\x01\x01'
        struct.pack_into('<HH', header, 16, 3, machine)
        return bytes(header)

    def test_musl_interpreter_and_dependencies(self):
        output = 'ELF Header:\n  INTERP 0x00\n [Requesting program interpreter: /lib/ld-musl-x86_64.so.1]\n (NEEDED) Shared library: [libc.musl-x86_64.so.1]\n'
        result = parse_elf(self.header(), output)
        self.assertEqual(result['interpreter'], '/lib/ld-musl-x86_64.so.1')
        self.assertEqual(result['needed'], ['libc.musl-x86_64.so.1'])

    def test_no_interpreter_is_explicitly_unknown(self):
        self.assertEqual(parse_elf(self.header(), 'ELF Header:')['classification'], 'STATIC_OR_SHARED_UNKNOWN')

    def test_invalid_headers_fail(self):
        for header in [self.header(183), self.header()[:20], b'\x7fELF\x01' + self.header()[5:],
                       b'\x7fELF\x02\x02' + self.header()[6:]]:
            with self.subTest(header=header), self.assertRaises(ValueError):
                parse_elf(header, 'ELF Header:')

    def test_gnu_and_malformed_readelf_fail(self):
        for output in ['', 'ELF Header:\n INTERP 0x00', 'ELF Header:\n (NEEDED) unexpected',
                       'ELF Header:\n INTERP 0x00\n [Requesting program interpreter: /lib64/ld-linux-x86-64.so.2]']:
            with self.subTest(output=output), self.assertRaises(ValueError):
                parse_elf(self.header(), output)

    def test_non_elf_and_symlinks_are_not_inspected(self):
        with tempfile.TemporaryDirectory() as directory, patch('inventory_runtime_elf.subprocess.check_output') as readelf:
            root = Path(directory)
            ordinary = root / 'text'
            ordinary.write_text('not an ELF')
            link = root / 'link'
            link.symlink_to(ordinary)
            self.assertIsNone(inspect_elf(ordinary, root))
            self.assertIsNone(inspect_elf(link, root))
            readelf.assert_not_called()

    def test_empty_inventory_fails(self):
        with tempfile.TemporaryDirectory() as directory, self.assertRaises(ValueError):
            inventory(Path(directory))

    def test_traversal_errors_fail(self):
        def inaccessible(*args, **kwargs):
            kwargs['onerror'](PermissionError('unreadable subtree'))
        with tempfile.TemporaryDirectory() as directory, patch('inventory_runtime_elf.os.walk', inaccessible):
            with self.assertRaises(PermissionError):
                inventory(Path(directory))

    def fixture_inventory(self, root, xml_path):
        paths = ['usr/local/bin/ruby', 'usr/lib/chromium/chromium',
                 'usr/local/bundle/gems/nokogiri/nokogiri.so', 'usr/local/bundle/gems/pg/pg_ext.so',
                 'usr/local/bundle/gems/ffi/ffi_c.so', xml_path, 'usr/lib/libOpenEXR-3_4.so.34']
        for name in paths:
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        return patch('inventory_runtime_elf.inspect_elf', side_effect=lambda path, base: {
            'path': str(path.relative_to(base)),
            'needed': ['libxml2.so.2', 'libxslt.so.1'] if path.name == 'nokogiri.so' else []})

    def test_complete_coverage(self):
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()) as output:
            root = Path(directory)
            with self.fixture_inventory(root, 'usr/lib/libxml2.so.2'):
                inventory(root)
            self.assertIn('"elf_count": 7', output.getvalue())

    def test_bundled_xml_does_not_count_as_system_package(self):
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()):
            root = Path(directory)
            with self.fixture_inventory(root, 'usr/local/bundle/cache/libxml2.so.2'), self.assertRaises(ValueError):
                inventory(root)

    def test_nokogiri_must_link_the_system_libraries(self):
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()):
            root = Path(directory)
            with self.fixture_inventory(root, 'usr/lib/libxml2.so.2') as inspect:
                inspect.side_effect = lambda path, base: {'path': str(path.relative_to(base)), 'needed': []}
                with self.assertRaises(ValueError):
                    inventory(root)


if __name__ == '__main__':
    unittest.main()

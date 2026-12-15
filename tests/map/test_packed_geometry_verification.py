from contextlib import closing
from pathlib import Path
import sqlite3
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts/map'))
import packed_runtime as packed


class PackedGeometryVerificationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / 'ways.yspg'
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)

    def build(self, rows, key_type='INTEGER'):
        self.db.execute(f'CREATE TABLE way_geom(way_id {key_type} PRIMARY KEY, points_json TEXT)')
        self.db.executemany('INSERT INTO way_geom VALUES (?, ?)', rows)
        packed.build_geometry(self.db, self.path, '00' * 32)

    def verify(self):
        with closing(packed.Reader(self.path)) as reader:
            return reader.verify_geometry(self.db)

    def test_integer_primary_key_streams_across_index_batches_and_blocks(self):
        queries = []
        self.db.set_trace_callback(queries.append)
        self.build((key, '[[8.1234567,48.0000000]]' + ' ' * 56) for key in range(4100, 0, -1))
        with patch.object(packed.Reader, 'geometry', side_effect=AssertionError('random lookup')):
            self.assertEqual(self.verify(), 4100)
        self.assertFalse(any('ORDER BY CAST' in sql.upper() for sql in queries))

    def test_text_keys_are_numeric_and_json_spelling_is_exact(self):
        self.build([('10', '[[0.0,1.0]]'), ('2', '[[0,1]]'), ('9007199254740993', '[]')], 'TEXT')
        self.assertEqual(self.verify(), 3)
        self.db.execute("UPDATE way_geom SET points_json='[[0,1]]' WHERE way_id='10'")
        with self.assertRaisesRegex(ValueError, 'differs from source JSON'):
            self.verify()

    def test_long_record_crosses_payload_window(self):
        long_text = '[[8,48]' + ',[8,48]' * 150000 + ']'
        self.build([(1, '[]'), (2, long_text), (3, '[[8,49]]')])
        self.assertEqual(self.verify(), 3)

    def test_empty_pack_and_extra_source_row(self):
        self.build([])
        self.assertEqual(self.verify(), 0)
        self.db.execute("INSERT INTO way_geom VALUES (1, '[]')")
        with self.assertRaisesRegex(ValueError, 'identity mismatch'):
            self.verify()

    def test_extra_packed_record_and_changed_key(self):
        self.build([(1, '[]'), (2, '[]')])
        self.db.execute('UPDATE way_geom SET way_id=3 WHERE way_id=2')
        with self.assertRaisesRegex(ValueError, 'identity mismatch'):
            self.verify()
        self.db.execute('DELETE FROM way_geom WHERE way_id=3')
        with self.assertRaisesRegex(ValueError, 'identity mismatch'):
            self.verify()

    def test_orphan_payload_rejected_with_valid_checksums(self):
        self.db.execute('CREATE TABLE way_geom(way_id INTEGER PRIMARY KEY, points_json TEXT)')
        index = self.path.with_suffix('.idx')
        index.write_bytes(b'')
        packed.pack_chunks([b'[]'], self.path, '00' * 32, index_path=index)
        with self.assertRaisesRegex(ValueError, 'Unindexed geometry payload'):
            self.verify()

    def test_corrupt_index_or_record_rejected_even_with_matching_source(self):
        self.build([(1, '[]'), (2, '[]')])
        original = self.path.read_bytes()
        for offset, reason in [(84, 'index CRC'), (packed.HEADER + 20, 'Geometry CRC'),
                               (packed.HEADER + packed.GEOMETRY.size + 8, 'payload ordering')]:
            with self.subTest(offset=offset):
                data = bytearray(original)
                data[offset] ^= 1
                struct.pack_into('<I', data, 88, zlib.crc32(data[:88]))
                self.path.write_bytes(data)
                with self.assertRaisesRegex(ValueError, reason):
                    self.verify()


if __name__ == '__main__':
    unittest.main()

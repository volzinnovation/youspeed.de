import hashlib
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'scripts/map'))
import packed_runtime as packed
from extract_packed_sign_nodes import Memberships, relevant
from pack_sign_nodes import pack as pack_nodes


class PackedRuntimeReleaseTests(unittest.TestCase):
    def test_frame_sizes_cross_blocks_batches_and_eof(self):
        raw = hashlib.shake_256(b'packed deterministic cross-block source').digest(packed.LEGACY_BLOCK * 3 + 101)
        with tempfile.TemporaryDirectory() as temp:
            for codec, block in [(1, 262144), (2, 262144), (2, 4096), (2, 8192), (2, 16384)]:
                with self.subTest(codec=codec, block=block):
                    path = Path(temp) / f'{codec}-{block}'
                    packed.pack_chunks([raw[:17], raw[17:]], path, hashlib.sha256(raw).hexdigest(),
                                       codec=codec, block_bytes=block)
                    with closing(packed.Reader(path, cache_bytes=2 * block)) as reader:
                        self.assertEqual(reader.block, block)
                        self.assertEqual(reader.read(13, len(raw)), raw[13:])
                        self.assertEqual(reader.read(block-1, 3), raw[block-1:block+2])
                        self.assertEqual(reader.read(len(raw), 100), b'')
                        self.assertEqual(len(reader.cache), 2)

    def test_parallel_compression_preserves_frame_order_across_input_chunk_boundaries(self):
        raw = hashlib.shake_256(b'batches').digest(5 * 262144 + 17)
        with tempfile.TemporaryDirectory() as temp:
            paths = [Path(temp) / str(n) for n in (1, 4)]
            for path, chunk_size in zip(paths, (262144, 513)):
                with patch.dict(os.environ, {'YOUSPEED_PACKED_COMPRESSION_THREADS': path.name}):
                    chunks = (raw[i:i+chunk_size] for i in range(0, len(raw), chunk_size))
                    packed.pack_chunks(chunks, path, '00' * 32)
            self.assertEqual(paths[0].read_bytes(), paths[1].read_bytes())
            with closing(packed.Reader(paths[0])) as reader:
                self.assertEqual(reader.read(0, len(raw)), raw)

    def test_invalid_frame_sizes_and_codec_combinations_are_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'invalid'
            for codec, size in [(1, 8192), (2, 0), (2, 6144), (2, 32768), (3, 262144)]:
                with self.assertRaisesRegex(ValueError, 'block size/codec'):
                    packed.pack_chunks([b'payload'], path, '00' * 32, codec=codec, block_bytes=size)
                self.assertFalse(path.exists())

    def test_build_verification_enforces_the_native_zstd_frame_contract(self):
        frame = packed.encode_batch(b'A' * 8192, 2, 8192)[0][0]
        self.assertEqual(packed.decode_frame(frame, 8192, 8192), b'A' * 8192)
        self.assertTrue(frame[4] & 0x20)
        # The same bytes with an explicit 16 KiB window exceed the 8 KiB limit.
        wide = frame[:4] + bytes([frame[4] & ~0x20, 32]) + frame[5:]
        self.assertEqual(packed.decode_frame(wide, 8192, 16384), b'A' * 8192)
        with self.assertRaisesRegex(ValueError, 'window'):
            packed.decode_frame(wide, 8192, 8192)
        for bad in (frame + frame, frame[:5], frame[:4] + bytes([frame[4] | 1, 1]) + frame[5:]):
            with self.assertRaisesRegex(ValueError, 'frame'):
                packed.decode_frame(bad, 8192, 8192)

    def test_context_preserves_rowids_types_restrictions_and_missing_geometry(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);source=root/'source.sqlite';db=sqlite3.connect(source)
            db.executescript('CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT);CREATE TABLE ways(way_id INTEGER PRIMARY KEY);CREATE TABLE way_geom(way_id INTEGER PRIMARY KEY,points_json TEXT NOT NULL);CREATE TABLE evidence(value,rule TEXT);')
            db.executemany('INSERT INTO ways VALUES(?)',[(10,),(20,),(9007199254740993,)])
            text='[[48.1000000, 9.2000000],[48.100001,9.200001]]'
            db.executemany('INSERT INTO way_geom VALUES(?,?)',[(10,text),(9007199254740993,'[[49,8]]')])
            db.executemany('INSERT INTO evidence(rowid,value,rule) VALUES(?,?,?)',[(2,b'\x00\xff','30 @ (weight>7.5)'),(19,None,'signals')])
            db.commit();source_sha=packed.digest(source)
            geometry=root/'roads.yspg';context=root/'context.yspc'
            packed.build_geometry(db,geometry,source_sha)
            packed.build_context(source,geometry,context,source_sha,'test-one')
            image=packed.Reader(context);logical=root/'logical.sqlite';logical.write_bytes(image.read(0,image.logical));image.close()
            native=packed.Reader(geometry);result=sqlite3.connect(logical);result.create_function('ysp_way_points_json',1,native.geometry)
            self.assertEqual(result.execute('SELECT rowid,* FROM evidence').fetchall(),db.execute('SELECT rowid,* FROM evidence').fetchall())
            self.assertEqual(result.execute('SELECT * FROM ways JOIN way_geom USING(way_id) ORDER BY way_id').fetchall(),db.execute('SELECT * FROM ways JOIN way_geom USING(way_id) ORDER BY way_id').fetchall())
            self.assertEqual(native.geometry(10),text)
            self.assertEqual(native.geometry(9007199254740993),'[[49,8]]')
            self.assertIsNone(native.geometry(20))
            self.assertEqual(packed.digest(source),source_sha)
            result.close();native.close();db.close()

    def test_corrupt_block_fails_closed(self):
        with tempfile.TemporaryDirectory() as temp:
            path=Path(temp)/'source';packed.pack_chunks([b'raw bytes'*50000],path,'00'*32)
            raw=bytearray(path.read_bytes());offset=struct.unpack_from('<Q',raw,48)[0];raw[offset]^=0x80;path.write_bytes(raw)
            reader=packed.Reader(path)
            with self.assertRaises(ValueError):
                reader.read(0,100)
            reader.close()

    def test_empty_generic_nodes_and_international_tags(self):
        self.assertTrue(relevant({'traffic_sign':'FR:B14:50'}))
        self.assertTrue(relevant({'traffic_sign:backward':'CH:2.30'}))
        self.assertTrue(relevant({'maxspeed:hgv:conditional':'30 @ (weight>7.5)'}))
        self.assertFalse(relevant({'amenity':'bench'}))
        self.assertFalse(relevant({'traffic_signals':'signal'}))
        with tempfile.TemporaryDirectory() as temp:
            source=Path(temp)/'nodes.json';source.write_text(json.dumps({'nodes':[],'node_count':0}))
            output=Path(temp)/'nodes.yspn';pack_nodes(source,output)
            self.assertEqual(output.stat().st_size,128)
            self.assertEqual(struct.unpack_from('<Q',output.read_bytes(),16)[0],0)

    def test_snapshot_mismatch_retains_source_membership_without_binding(self):
        database=sqlite3.connect(':memory:');database.execute('CREATE TABLE way_geom(way_id INTEGER,points_json TEXT)')
        database.execute('INSERT INTO way_geom VALUES(10,?)',('[[48,9],[49,10]]',))
        node={'latitude':47.0,'longitude':8.0,'memberships':[],'source_way_memberships':[],'binding_status':'no_admitted_source_way'}
        handler=Memberships(database,{99:node})
        class Ref:
            def __init__(self,ref):self.ref=ref
        class Way:
            id=10
            nodes=[Ref(99),Ref(100)]
        handler.way(Way())
        self.assertEqual(handler.incompatible_ways,1)
        self.assertEqual(node['memberships'],[])
        self.assertEqual(node['source_way_memberships'][0]['way_id'],10)
        database.close()


if __name__=='__main__':unittest.main()

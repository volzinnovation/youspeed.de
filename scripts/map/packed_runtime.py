#!/usr/bin/env python3
"""Lossless production context/geometry containers; see shared/packed-runtime/FORMAT.md."""
from collections import OrderedDict, deque
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import ctypes
import ctypes.util
import hashlib
import os
from pathlib import Path
import shutil
import sqlite3
import struct
import tempfile
import zlib

HEADER = 128
LEGACY_BLOCK = 256 * 1024
BLOCK = 8 * 1024
ZSTD_LEVEL = 12
READER_VERSION = '1.7'
FRAME_CODEC = f'zstd-{ZSTD_LEVEL}-independent-{BLOCK // 1024}KiB-frames'
BUILDER_NAMES = ('build_packed_release.py', 'packed_runtime.py', 'extract_packed_sign_nodes.py',
                 'pack_sign_nodes.py', 'publish_v3_bundle.py', 'approved_sign_groups.py',
                 'vehicle_speed_signs.py', 'traffic_sign_inventory.py')
DIRECTORY = struct.Struct('<QIIII')
GEOMETRY = struct.Struct('<qQII')
_ZSTD = None


def zstd_library():
    global _ZSTD
    if _ZSTD is None:
        name = os.environ.get('YOUSPEED_ZSTD_LIBRARY') or ctypes.util.find_library('zstd')
        if not name and Path('/opt/homebrew/lib/libzstd.dylib').exists():
            name = '/opt/homebrew/lib/libzstd.dylib'
        require(name, 'Install the official libzstd build dependency')
        library = ctypes.CDLL(name)
        library.ZSTD_compressBound.argtypes = [ctypes.c_size_t]
        library.ZSTD_compressBound.restype = ctypes.c_size_t
        library.ZSTD_compress.argtypes = [ctypes.c_void_p,ctypes.c_size_t,ctypes.c_void_p,ctypes.c_size_t,ctypes.c_int]
        library.ZSTD_compress.restype = ctypes.c_size_t
        library.ZSTD_decompress.argtypes = [ctypes.c_void_p,ctypes.c_size_t,ctypes.c_void_p,ctypes.c_size_t]
        library.ZSTD_decompress.restype = ctypes.c_size_t
        for fn, result in ((library.ZSTD_findFrameCompressedSize, ctypes.c_size_t),
                           (library.ZSTD_getFrameContentSize, ctypes.c_ulonglong),
                           (library.ZSTD_getDictID_fromFrame, ctypes.c_uint)):
            fn.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
            fn.restype = result
        library.ZSTD_isError.argtypes = [ctypes.c_size_t]
        library.ZSTD_isError.restype = ctypes.c_uint
        library.ZSTD_versionString.restype = ctypes.c_char_p
        _ZSTD = library
    return _ZSTD


def supported_block(codec, size):
    return ((codec in (1, 2) and size == LEGACY_BLOCK) or
            (codec == 2 and size in (4096, 8192, 16384)))


def decode_frame(encoded, raw_size, block_bytes):
    # ZSTD_decompress alone accepts concatenated frames. Match the phones'
    # single-frame, dictionary-free contract even for externally staged packs.
    library = zstd_library()
    size = len(encoded)
    require(size >= 6 and library.ZSTD_findFrameCompressedSize(encoded, size) == size and
            library.ZSTD_getFrameContentSize(encoded, size) == raw_size and
            library.ZSTD_getDictID_fromFrame(encoded, size) == 0, 'Invalid Zstandard frame')
    if not encoded[4] & 0x20:
        # With Single_Segment unset, the Window_Descriptor follows the flags.
        # Single-segment windows equal the already checked content size.
        base = 1 << (10 + (encoded[5] >> 3))
        require(base + (base >> 3) * (encoded[5] & 7) <= block_bytes, 'Oversized Zstandard window')
    target = ctypes.create_string_buffer(raw_size)
    require(library.ZSTD_decompress(target, raw_size, encoded, size) == raw_size,
            'Zstandard decompression failed')
    return target.raw


def encode_batch(batch, codec, block_bytes):
    """Amortize executor and buffer costs without sharing frame state."""
    if codec == 2:
        library = zstd_library()
        buffer = ctypes.create_string_buffer(library.ZSTD_compressBound(block_bytes))
        level = 15 if block_bytes == LEGACY_BLOCK else ZSTD_LEVEL
    result = []
    for start in range(0, len(batch), block_bytes):
        raw = batch[start:start + block_bytes]
        if codec == 1:
            encoded = zlib.compress(raw, 6)
        else:
            count = library.ZSTD_compress(buffer, len(buffer), raw, len(raw), level)
            require(not library.ZSTD_isError(count), 'Zstandard compression failed')
            encoded = buffer[:count]
        result.append((encoded, len(raw), zlib.crc32(raw)))
    return result


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def release_block_bytes(manifest):
    """Bind the minimum reader to the tested frame layout of both companions."""
    storage = manifest['source']['packed_storage']
    if manifest.get('min_app_version') == '1.6':
        legacy = 'zstd-15-independent-256KiB-frames'
        require(storage.get('context_codec') == legacy and storage.get('geometry_codec', legacy) == legacy,
                'Incompatible legacy packed codec')
        return LEGACY_BLOCK
    require(manifest.get('min_app_version') == READER_VERSION and
            storage.get('context_codec') == storage.get('geometry_codec') == FRAME_CODEC,
            'Incompatible packed reader or codec')
    return BLOCK


def digest(path):
    result = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for chunk in iter(lambda: stream.read(4 * 1024 * 1024), b''):
            result.update(chunk)
    return result.hexdigest()


def builder_digests():
    """Include the sign catalogue used for both new approvals and older inventories."""
    root = Path(__file__).resolve().parents[2]
    paths = [root / 'scripts/map' / name for name in BUILDER_NAMES]
    paths.append(root / 'shared/tsr/sign-mappings/DE.json')
    return {path.relative_to(root).as_posix(): digest(path) for path in paths}


def release_dependencies(manifest):
    context = manifest['db']
    parts = manifest.get('db_parts') or []
    if parts:
        names = [part['file'] for part in parts]
        require(names == sorted(set(names)) and all(Path(name).name == name and name not in ('', '.', '..') for name in names)
                and all(part['bytes'] > 0 for part in parts),
                'Invalid packed context part order or size')
        require(sum(part['bytes'] for part in parts) == context['bytes'] and not context.get('url'),
                'Packed context parts do not match the complete transport')
    dependencies = [*(parts or [context]), manifest['packed_base']['roads'], manifest['packed_base']['nodes']]
    if manifest.get('coverage', {}).get('poly'):
        dependencies.append(manifest['coverage']['poly'])
    if manifest.get('penalty_rules'):
        dependencies.append(manifest['penalty_rules'])
    return dependencies


def quote(name):
    return '"' + name.replace('"', '""') + '"'


def pack_chunks(chunks, output, source_sha256, *, index_path=None, index_count=None, codec=2, block_bytes=None):
    output = Path(output)
    require(not output.exists(), f'Refusing to overwrite {output}')
    require(len(bytes.fromhex(source_sha256)) == 32, 'Invalid source SHA-256')
    if block_bytes is None:
        block_bytes = BLOCK if codec == 2 else LEGACY_BLOCK
    require(supported_block(codec, block_bytes), 'Unsupported output block size/codec')
    if codec == 2:
        zstd_library()
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='pack-', dir=output.parent) as temporary:
        temporary = Path(temporary)
        encoded_path = temporary / 'encoded'
        directory, pending, logical, encoded_size = bytearray(), bytearray(), 0, 0
        workers = min(8,max(1,int(os.environ.get('YOUSPEED_PACKED_COMPRESSION_THREADS','4'))))
        with encoded_path.open('wb') as encoded, ThreadPoolExecutor(max_workers=workers) as executor:
            futures = deque()
            def write_batch(result):
                nonlocal logical, encoded_size
                for compressed, raw_size, crc in result:
                    directory.extend(DIRECTORY.pack(encoded_size, len(compressed), raw_size, crc, 0))
                    encoded.write(compressed)
                    logical += raw_size
                    encoded_size += len(compressed)
            # Each worker gets a bounded multiple of the independent frame size.
            batch_bytes = 256 * 1024
            for chunk in chunks:
                if len(chunk) < batch_bytes - len(pending):
                    pending.extend(chunk)
                    continue
                view = memoryview(chunk)
                position = 0
                while position < len(view):
                    count = min(batch_bytes - len(pending), len(view) - position)
                    pending.extend(view[position:position + count])
                    position += count
                    if len(pending) == batch_bytes:
                        futures.append(executor.submit(encode_batch, bytes(pending), codec, block_bytes))
                        pending.clear()
                        if len(futures) >= workers*2:
                            write_batch(futures.popleft().result())
            if pending:
                futures.append(executor.submit(encode_batch, bytes(pending), codec, block_bytes))
            while futures:
                write_batch(futures.popleft().result())
        geometry = index_path is not None
        index_bytes = Path(index_path).stat().st_size if geometry else 0
        if index_count is None:
            index_count = index_bytes // GEOMETRY.size
        require(index_count * GEOMETRY.size == index_bytes, 'Geometry index size mismatch')
        block_count = len(directory) // DIRECTORY.size
        directory_offset = HEADER + index_bytes
        data_offset = directory_offset + len(directory)
        file_bytes = data_offset + encoded_size
        header = bytearray(HEADER)
        struct.pack_into('<8sIIIIQQQQQQQ', header, 0, b'YSPGEO1\0' if geometry else b'YSPCTX1\0',
                         1, 0x01020304, HEADER, block_bytes, logical, block_count, directory_offset,
                         data_offset, file_bytes, index_count, HEADER if geometry else 0)
        index_crc = 0
        if geometry:
            with Path(index_path).open('rb') as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                    index_crc = zlib.crc32(chunk, index_crc)
        struct.pack_into('<II', header, 80, zlib.crc32(directory), index_crc)
        struct.pack_into('<I', header, 88, zlib.crc32(header[:88]))
        struct.pack_into('<I', header, 92, codec)
        header[96:128] = bytes.fromhex(source_sha256)
        complete = temporary / 'complete'
        with complete.open('wb') as target:
            target.write(header)
            if geometry:
                with Path(index_path).open('rb') as source:
                    shutil.copyfileobj(source, target, 1024 * 1024)
            target.write(directory)
            with encoded_path.open('rb') as source:
                shutil.copyfileobj(source, target, 1024 * 1024)
        require(complete.stat().st_size == file_bytes, 'Container size mismatch')
        complete.rename(output)
    return {'file': output.name, 'bytes': file_bytes, 'logical_bytes': logical,
            'sha256': digest(output), 'blocks': block_count, 'geometry_records': index_count}


def pack_file(source, output, source_sha256):
    with Path(source).open('rb') as stream:
        return pack_chunks(iter(lambda: stream.read(1024 * 1024), b''), output, source_sha256)


class Reader:
    """Independent bounded Python decoder for build verification, not app runtime."""
    def __init__(self, path, cache_bytes=8 * 1024 * 1024):
        self.file = Path(path).open('rb')
        try:
            self._read_header()
        except BaseException:
            self.close()
            raise
        self.cache, self.cache_limit = OrderedDict(), max(1, cache_bytes // self.block)

    def _read_header(self):
        header = self.file.read(HEADER)
        require(len(header) == HEADER and header[:8] in (b'YSPCTX1\0', b'YSPGEO1\0'), 'Invalid packed header')
        fields = struct.unpack_from('<8sIIIIQQQQQQQ', header)
        _, version, endian, size, self.block, self.logical, count, directory, self.data, physical, self.index_count, self.index = fields
        self.codec = struct.unpack_from('<I',header,92)[0]
        require((version, endian, size) == (1, 0x01020304, HEADER) and
                supported_block(self.codec, self.block), 'Unsupported packed format')
        require(zlib.crc32(header[:88]) == struct.unpack_from('<I', header, 88)[0], 'Header CRC mismatch')
        self.is_geometry = header[:8] == b'YSPGEO1\0'
        self.index_crc = struct.unpack_from('<I', header, 84)[0]
        require(self.index == (HEADER if self.is_geometry else 0) and
                (self.is_geometry or (self.index_count == self.index_crc == 0 and self.logical > 0)) and
                directory == HEADER + self.index_count * GEOMETRY.size and
                count == (self.logical + self.block - 1) // self.block and
                physical == os.fstat(self.file.fileno()).st_size and directory + count * DIRECTORY.size == self.data <= physical,
                'Packed section bounds')
        self.file.seek(directory)
        raw_directory = self.file.read(count * DIRECTORY.size)
        require(zlib.crc32(raw_directory) == struct.unpack_from('<I', header, 80)[0], 'Directory CRC mismatch')
        # Keep the directory packed even on national builds with millions of frames.
        self.directory = raw_directory
        end = 0
        for number, (offset, size, raw, _, flags) in enumerate(DIRECTORY.iter_unpack(self.directory)):
            require(flags == 0 and raw == min(self.block, self.logical - number * self.block)
                    and 0 < size <= self.block + 1024 and end <= offset <= physical - self.data - size,
                    'Invalid block descriptor')
            end = offset + size

    def close(self):
        self.file.close()

    def read(self, offset, count):
        require(0 <= offset <= self.logical and count >= 0, 'Invalid logical read')
        count = min(count, self.logical - offset)
        result = bytearray()
        while count:
            number, within = divmod(offset, self.block)
            if number not in self.cache:
                encoded, size, raw_size, crc, _ = DIRECTORY.unpack_from(self.directory, number * DIRECTORY.size)
                self.file.seek(self.data + encoded)
                encoded_bytes = self.file.read(size)
                if self.codec == 1:
                    value = zlib.decompress(encoded_bytes)
                else:
                    value = decode_frame(encoded_bytes, raw_size, self.block)
                require(len(value) == raw_size and zlib.crc32(value) == crc, 'Block CRC mismatch')
                self.cache[number] = value
                while len(self.cache) > self.cache_limit:
                    self.cache.popitem(last=False)
            self.cache.move_to_end(number)
            value = self.cache[number]
            size = min(count, len(value) - within)
            require(size > 0, 'Truncated logical block')
            result.extend(value[within:within + size])
            offset += size
            count -= size
        return bytes(result)

    def geometry(self, way_id):
        low, high = 0, self.index_count
        while low < high:
            middle = (low + high) // 2
            self.file.seek(self.index + middle * GEOMETRY.size)
            row = GEOMETRY.unpack(self.file.read(GEOMETRY.size))
            if row[0] < int(way_id):
                low = middle + 1
            else:
                high = middle
        if low == self.index_count:
            return None
        self.file.seek(self.index + low * GEOMETRY.size)
        key, offset, size, crc = GEOMETRY.unpack(self.file.read(GEOMETRY.size))
        if key != int(way_id):
            return None
        value = self.read(offset, size)
        require(zlib.crc32(value) == crc, 'Geometry CRC mismatch')
        return value.decode('utf-8')

    def verify_geometry(self, source):
        """Check all records in index order, including staged packs from an earlier build."""
        require(self.is_geometry, 'Expected a geometry pack')
        rows = ordered_geometry_rows(source)
        previous = payload_end = index_crc = 0
        window, window_start = b'', 0
        # Alternate bounded index batches and sequential payload reads. A binary
        # search for every source row would repeatedly seek through the index.
        for start in range(0, self.index_count, 4096):
            self.file.seek(self.index + start * GEOMETRY.size)
            size = min(4096, self.index_count - start) * GEOMETRY.size
            batch = self.file.read(size)
            require(len(batch) == size, 'Truncated geometry index')
            index_crc = zlib.crc32(batch, index_crc)
            for key, offset, length, crc in GEOMETRY.iter_unpack(batch):
                require(previous < key and offset == payload_end and
                        0 < length <= 16 * 1024 * 1024 and offset + length <= self.logical,
                        'Invalid geometry identity or payload ordering')
                row = next(rows, None)
                require(row is not None and key == int(row[0]), 'Geometry identity mismatch')
                if offset + length > window_start + len(window):
                    window_start = offset
                    window = self.read(offset, max(1024 * 1024, length))
                within = offset - window_start
                value = window[within:within + length]
                require(zlib.crc32(value) == crc, 'Geometry CRC mismatch')
                require(isinstance(row[1], str) and value == row[1].encode('utf-8'),
                        'Packed geometry differs from source JSON')
                previous, payload_end = key, offset + length
        require(index_crc == self.index_crc, 'Geometry index CRC mismatch')
        require(payload_end == self.logical, 'Unindexed geometry payload')
        require(next(rows, None) is None, 'Geometry identity mismatch')
        return self.index_count


def ordered_geometry_rows(source):
    # ORDER BY CAST forces a temporary sort of every JSON payload even when
    # the source already uses the OSM ID as its INTEGER PRIMARY KEY.
    columns = source.execute('PRAGMA table_info(way_geom)')
    integer_key = any(name == 'way_id' and kind.upper() == 'INTEGER' and pk
                      for _, name, kind, _, _, pk in columns)
    order = 'way_id' if integer_key else 'CAST(way_id AS INTEGER)'
    return source.execute('SELECT way_id,points_json FROM way_geom ORDER BY ' + order)


def build_geometry(source, output, source_sha256):
    with tempfile.TemporaryDirectory(prefix='geometry-', dir=Path(output).parent) as temporary:
        temporary = Path(temporary)
        index = temporary / 'index'
        logical, last = 0, 0
        rows = ordered_geometry_rows(source)
        with index.open('wb') as directory:
            def chunks():
                nonlocal logical, last
                for key, text in rows:
                    key = int(key)
                    require(last < key < 2**63, 'Duplicate, unordered or invalid geometry way ID')
                    require(isinstance(text, str), 'Geometry JSON must be source text')
                    raw = text.encode('utf-8')
                    require(0 < len(raw) <= 16 * 1024 * 1024, 'Oversized geometry record')
                    directory.write(GEOMETRY.pack(key, logical, len(raw), zlib.crc32(raw)))
                    last, logical = key, logical + len(raw)
                    yield raw
                directory.flush()
            # The index is complete when the last input chunk has been consumed.
            return pack_chunks(chunks(), output, source_sha256, index_path=index)


def build_context(source_path, geometry_path, output, source_sha256, generation):
    """Clone original SQL semantics; move only geometry payload into its companion."""
    output = Path(output)
    with tempfile.TemporaryDirectory(prefix='context-', dir=output.parent) as temporary:
        temporary = Path(temporary)
        database = temporary / 'context.sqlite'
        source = sqlite3.connect('file:' + str(Path(source_path).resolve()) + '?mode=ro&immutable=1', uri=True)
        target = sqlite3.connect(database)
        source.backup(target, pages=4096)
        source.close()
        # Zero deleted geometry pages so the container can compress them cheaply.
        # Avoid VACUUM: implicit rowids in unrelated source tables must survive.
        target.execute('PRAGMA secure_delete=ON')
        columns = target.execute('PRAGMA table_info(way_geom)').fetchall()
        names = [row[1] for row in columns]
        require('way_id' in names and 'points_json' in names, 'Missing original geometry schema')
        keep = [name for name in names if name != 'points_json']
        target.execute('CREATE TABLE ysp_geometry_keys AS SELECT ' + ','.join(map(quote, keep)) + ' FROM way_geom')
        target.execute('CREATE UNIQUE INDEX ysp_geometry_key_id ON ysp_geometry_keys(way_id)')
        target.execute('DROP TABLE way_geom')
        projection = ["ysp_way_points_json(CAST(way_id AS TEXT)) AS points_json" if name == 'points_json' else quote(name) for name in names]
        target.execute('CREATE VIEW way_geom AS SELECT ' + ','.join(projection) + ' FROM ysp_geometry_keys')
        values = {'packed_geometry_version':'1', 'packed_geometry_file':Path(geometry_path).name,
                  'packed_geometry_sha256':digest(geometry_path), 'packed_generation':generation}
        target.executemany('INSERT OR REPLACE INTO metadata(key,value) VALUES(?,?)', values.items())
        target.commit()
        geometry = Reader(geometry_path)
        target.create_function('ysp_way_points_json', 1, geometry.geometry)
        require(target.execute('PRAGMA quick_check').fetchone() == ('ok',), 'Context quick_check failed')
        count = target.execute('SELECT COUNT(*) FROM way_geom').fetchone()[0]
        require(count == geometry.index_count, 'Geometry identity mismatch')
        target.close()
        geometry.close()
        logical_sha = digest(database)
        result = pack_file(database, output, source_sha256)
        result['logical_sha256'] = logical_sha
        check = hashlib.sha256()
        with closing(Reader(output)) as reader:
            for offset in range(0, reader.logical, 1024 * 1024):
                check.update(reader.read(offset, 1024 * 1024))
        require(check.hexdigest() == logical_sha, 'Packed context differs from exact SQL image')
        result['geometry_rows'] = count
    return result

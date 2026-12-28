"""Reproduce the four junction examples from the same open database as karlsruhe.js."""
import argparse
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3

HERE = Path(__file__).resolve().parent
# Zero-based section indices. Both sections are travelled in geometry order.
PAIRS = [
    ('crossing', 8739, 6025),
    ('portal', 9395, 724),
    ('interior', 302, 1),
    ('turn', 103, 6223),
]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def evidence(db, atlas, kind, i, j):
    vertex = atlas['nodes']
    first, second = [atlas['edges'][index] for index in (i, j)]
    ways = [first[2], second[2]]
    require(first[5] >= 0 and second[5] >= 0, 'Expected forward arcs')
    tunnels, barriers, coords, segments = [], [], [], []
    for way in ways:
        tunnel, barrier, verified, geometry = db.execute("""
            SELECT w.tunnel, u.restriction_barrier, u.geometry_verified, g.points_json
            FROM ways w JOIN upcoming_path_way u USING(way_id)
            JOIN way_geom g USING(way_id) WHERE w.way_id=?
        """, (way,)).fetchone()
        require(verified, 'Missing verified geometry')
        tunnels.append(tunnel)
        barriers.append(barrier)
        coords.append([(round(lon*1e7), round(lat*1e7)) for lat, lon in json.loads(geometry)])
        segments.append(db.execute("""
            SELECT s.segment_id,s.start_node_id,s.end_node_id,s.permission_status,
                   x.status,x.to_segment_id
            FROM upcoming_path_segment s
            JOIN upcoming_path_successor x ON x.from_segment_id=s.segment_id
            WHERE s.way_id=? AND s.direction=1 ORDER BY s.start_chainage_m
        """, (way,)).fetchall())

    common = set(coords[0]) & set(coords[1])
    links = [row[0] for row in db.execute("""
        SELECT shared_node_key FROM way_links WHERE way_id=? AND linked_way_id=?
    """, ways)]
    shared = [{node for row in rows for node in row[1:3]} for rows in segments]
    common_ids = shared[0] & shared[1]
    result = dict(kind=kind, sections=[i,j], ways=ways, tunnel=tunnels,
                  wayBarrier=barriers, linkKey=links[0] if links else None)
    if kind == 'crossing':
        require(not common and not common_ids and not links, 'Crossing already connected')
        return dict(result, sourceNode=None, commonVertices=0)

    require(first[1] == second[0], 'Atlas junction mismatch')
    (x,y), = common
    require([round((x-84100000)*.00730,1), round((490000000-y)*.01112,1)] ==
            vertex[first[1]], 'Coordinate mismatch')
    require((x,y) == coords[0][-1], 'Incoming way must end at this junction')
    at_start = (x,y) == coords[1][0]
    require(links == ([f'{x}:{y}'] if at_start else []), 'Endpoint index mismatch')
    via, = common_ids
    before = segments[0][-1]
    after, = [s for s in segments[1] if s[1] == via]
    require(before[2] == via and before[3] == after[3] == 'allowed', 'Direction mismatch')
    require(before[5] is None or before[5] == after[0], 'Different certified successor')
    degree, barrier = db.execute("""
        SELECT source_degree, restriction_barrier FROM upcoming_path_node WHERE node_id=?
    """, (via,)).fetchone()
    return dict(result, sourceNode=via, commonVertices=1, degreeCapped=degree,
                nodeBarrier=barrier, outgoingAtStart=at_start, successor=before[4])


def render(path):
    raw = (HERE / 'karlsruhe.js').read_bytes()
    atlas = json.loads(raw.decode().removeprefix('const region = ').strip().removesuffix(';'))
    digest = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024*1024), b''):
            digest.update(chunk)
    require(digest.hexdigest() == atlas['sha256'], 'Wrong atlas source')
    with closing(sqlite3.connect(path.resolve().as_uri()+'?mode=ro&immutable=1', uri=True)) as db:
        caps = dict(db.execute('SELECT key,value FROM upcoming_path_capability'))
        require(caps['completeness'] == 'complete' and caps['version'] == '1', 'Path data unavailable')
        data = dict(atlasSha256=hashlib.sha256(raw).hexdigest(), sourceSha256=atlas['sha256'],
                    pbfSha256=caps['road_snapshot_sha256'],
                    cases=[evidence(db,atlas,*pair) for pair in PAIRS])
    return ('const junctionData = '+json.dumps(data,indent=2)+';\n').encode()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source',type=Path)
    parser.add_argument('--check',action='store_true')
    args = parser.parse_args()
    output = HERE / 'junction-data.js'
    data = render(args.source)
    if args.check:
        require(output.read_bytes() == data, 'Stale junction evidence')
    else:
        output.write_bytes(data)
    print('Four paired junctions',hashlib.sha256(data).hexdigest())

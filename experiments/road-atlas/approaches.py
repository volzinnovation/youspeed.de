"""Audit projected approaches to the Karlsruhe charging sites. No routing or entrance claims."""
import argparse
from contextlib import closing
from hashlib import sha256
import json
import math
from pathlib import Path
import sqlite3

from extract import position

HERE = Path(__file__).resolve().parent
GRID = (84100000, 490000000, 0.00730, 0.01112)
RADIUS = 75
PROJECTIONS = {
    'karlsruhe.js': 'c90b0633fee6618c1629ba393d6ca18bf7669aa0f34bd4293ca4a02eacbb82d1',
    'charging-sites.js': '057d25d7fcacf75a8d24ad842420e33573e095255e303b4520c9634f487b0487',
}
ROAD_SHA = 'e973d279de2803b13037b9e87132be72f28a22d8f9c9bbef79d73093772b1849'
SITE_SHA = '8ca4fe0948f93c191a20a934c21efaa509c6022eb9d6e54f47b5ff691bd23f79'


def project(point, a, b):
    """Distance, foot and tangent in the east/south grid. Ignore zero-length legs."""
    x, y = point
    dx, dy = b[0]-a[0], b[1]-a[1]
    length = math.hypot(dx, dy)
    if not length:
        return None
    t = max(0, min(1, ((x-a[0])*dx+(y-a[1])*dy)/(dx*dx+dy*dy)))
    foot = (a[0]+t*dx, a[1]+t*dy)
    return math.dist(foot, point), foot, (dx, dy), min(t, 1-t)*length


def approaches(edge, point, hit, tied):
    distance, foot, (dx, dy), clearance = hit
    cross = dx*(point[1]-foot[1])-dy*(point[0]-foot[0])
    rows = []
    for k, sign in enumerate((1, -1)):
        ambiguous = tied or clearance <= 0.2
        bearing = None if ambiguous else round(math.degrees(math.atan2(sign*dx, -sign*dy)), 1) % 360
        side = 'unknown' if ambiguous or distance <= 0.2 else 'right' if cross*sign > 0 else 'left'
        rows.append(dict(direction=('forward', 'backward')[k], modeled=edge[5+k] >= 0,
                         from_node=edge[k], to_node=edge[1-k], bearing_deg=bearing, site_side=side))
    return rows


def associations(region, sites):
    """Reconstruct the JS associations for the same whole sections, including tie handling."""
    lines = []
    for i, edge in enumerate(region['edges']):
        if edge[4] == 'trunk' or edge[4].endswith('_link') or max(edge[5:7]) < 0:
            continue
        path = [region['nodes'][edge[0]], *edge[9], region['nodes'][edge[1]]]
        for a, b in zip(path, path[1:]):
            lines.append((min(a[0], b[0])-RADIUS, max(a[0], b[0])+RADIUS,
                          min(a[1], b[1])-RADIUS, max(a[1], b[1])+RADIUS, i, edge[2], a, b))
    for record, (x, y, _, origin, _) in enumerate(sites, 1):
        ways = {}
        for west, east, north, south, i, way, a, b in lines:
            if west <= x <= east and north <= y <= south:
                hit = project((x, y), a, b)
                if hit and hit[0] <= RADIUS:
                    ways.setdefault(way, []).append((i, hit))
        nearest = [min(group, key=lambda item: item[1][0]) for group in ways.values()]
        nearest.sort(key=lambda item: (item[1][0], item[0]))
        if not nearest or (len(nearest) > 1 and nearest[1][1][0]-nearest[0][1][0] <= 10):
            continue
        section, hit = nearest[0]
        edge = region['edges'][section]
        tied = sum(abs(other[0]-hit[0]) < 1e-7 for _, other in ways[edge[2]]) > 1
        yield dict(record=record, site_source=origin, section=section, way=edge[2], street=edge[3],
                   distance_m=round(hit[0], 2), directions=approaches(edge, (x, y), hit, tied),
                   evidence='proximity_only', entrance='unknown', grade='unknown',
                   physical_barrier='unknown', crossing_permission='unknown',
                   source_review=None), hit[1], (x, y)


def crosses(a, b, c, d):
    """Strictly interior projected intersections. Endpoint contact and overlap are omitted."""
    def side(p, q, r):
        cross = (q[0]-p[0])*(r[1]-p[1])-(q[1]-p[1])*(r[0]-p[0])
        return 0 if abs(cross) < 1e-7 else (1 if cross > 0 else -1)
    return side(a, b, c)*side(a, b, d) == -1 and side(c, d, a)*side(c, d, b) == -1


NEARBY = """
SELECT w.way_id, w.highway, w.service, w.tunnel, u.restriction_barrier,
       u.geometry_verified, g.points_json
FROM ways_rtree r JOIN ways w USING(way_id) JOIN way_geom g USING(way_id)
LEFT JOIN upcoming_path_way u USING(way_id)
WHERE r.min_lon <= ? AND r.max_lon >= ? AND r.min_lat <= ? AND r.max_lat >= ?
ORDER BY w.way_id
"""


def joins(db, road, service):
    """Common source nodes anywhere on the two ways, with independent arm evidence."""
    def arms(way, column):
        result = {}
        for direction, node, state in db.execute(
                f"SELECT direction, {column}, permission_status FROM upcoming_path_segment "
                "WHERE way_id=? ORDER BY segment_id", (way,)):
            if node is not None:
                result.setdefault(node, []).append(dict(direction=direction, status=state))
        return result

    incoming = arms(road, 'end_node_id')
    outgoing = arms(service, 'start_node_id')
    result = []
    for node in sorted(incoming.keys() & outgoing.keys()):
        flag = db.execute("SELECT restriction_barrier FROM upcoming_path_node WHERE node_id=?",
                          (node,)).fetchone()
        result.append(dict(node=node, restriction_review=flag[0] if flag else None,
                           approaching=incoming[node], departing=outgoing[node],
                           turn_permission='unknown'))
    return result


def inspect(db, way, foot, point):
    """Inspect other roads around the site, including ways omitted from the atlas."""
    x, y = point
    # Extra metre for rounding in the source RTree and in the two local projections.
    pad = RADIUS + 1
    params = (8.41+(x+pad)/73000, 8.41+(x-pad)/73000,
              49-(y-pad)/111200, 49-(y+pad)/111200)
    anchor, crossing, services = None, [], []
    for uid, highway, service, tunnel, restriction, verified, raw in db.execute(NEARBY, params):
        vertices = [(round(lon*1e7), round(lat*1e7)) for lat, lon in json.loads(raw)]
        flags = dict(way=uid, tunnel=tunnel, restriction_review=restriction, geometry_verified=verified)
        if uid == way:
            anchor = (flags, set(vertices))
            continue
        path = [position(p, GRID) for p in vertices]
        segments = list(zip(path, path[1:]))
        if any(crosses(foot, point, a, b) for a, b in segments):
            crossing.append(dict(flags, highway=highway))
        if highway == 'service' and service in ('driveway', 'parking_aisle'):
            hits = [h[0] for a, b in segments if (h := project(point, a, b))]
            if hits and min(hits) <= RADIUS:
                services.append((min(hits), uid, vertices, dict(flags, service=service)))
    if not anchor:
        raise ValueError(f'No source evidence for way {way}')
    nearby = None
    if services:
        distance, _, vertices, detail = min(services)
        nearby = dict(detail, distance_m=round(distance, 2),
                      shared_way_vertex=bool(anchor[1].intersection(vertices)),
                      common_nodes=joins(db, way, detail['way']))
    if not nearby:
        link = 'no_driveway_or_aisle_in_radius'
    elif nearby['common_nodes']:
        link = 'shared_source_node'
    else:
        link = 'no_shared_node_in_extract'
    return dict(road=anchor[0], projected_crossings=crossing, nearest_service=nearby, link=link)


def load(filename, prefix, digest):
    data = (HERE / filename).read_bytes()
    if sha256(data).hexdigest() != PROJECTIONS[filename]:
        raise ValueError(f'Projection changed. Recheck record and section identities in {filename}')
    raw = data.decode('utf8')
    data = json.loads(raw.removeprefix(prefix).strip().removesuffix(';'))
    if data['sha256'] != digest:
        raise ValueError('Unexpected projection source')
    return data


def audit(source=None):
    region = load('karlsruhe.js', 'const region = ', ROAD_SHA)
    sites = load('charging-sites.js', 'const chargingSites = ', SITE_SHA)
    rows = list(associations(region, sites['sites']))
    if len(rows) != 71:
        raise ValueError('Unexpected association count')
    if source is not None:
        digest = sha256()
        with source.open('rb') as f:
            for chunk in iter(lambda: f.read(1024*1024), b''):
                digest.update(chunk)
        if digest.hexdigest() != ROAD_SHA:
            raise ValueError('Expected the pinned Karlsruhe road database')
        with closing(sqlite3.connect(source.resolve().as_uri()+'?mode=ro&immutable=1', uri=True)) as db:
            for row, foot, point in rows:
                row['source_review'] = inspect(db, row['way'], foot, point)
    return dict(study='Karlsruhe proximity only, unsuitable for navigation',
                roads=region['source'], road_sha256=ROAD_SHA,
                charging=sites['germany'], charging_sha256=SITE_SHA,
                attribution='© OpenStreetMap contributors, ODbL 1.0',
                charging_attribution=sites['sources'], source_reviewed=source is not None,
                records=[row for row, _, _ in rows])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--roads', type=Path, help='include the pinned public SQLite road evidence')
    parser.add_argument('--record', type=int, help='one local station number with a unique street')
    args = parser.parse_args()
    output = audit(args.roads)
    if args.record is not None:
        output['records'] = [r for r in output['records'] if r['record'] == args.record]
        if not output['records']:
            parser.error('No unique association for this local station number')
    print(json.dumps(output, ensure_ascii=False, indent=2, allow_nan=False))

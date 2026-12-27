"""Prepare a local research extract. Karlsruhe is the default. Inputs are never changed."""
import argparse
import collections
import hashlib
import json
import math
from pathlib import Path
import sqlite3

FILTER = """
WHERE r.min_lon > ? AND r.max_lon < ? AND r.min_lat > ? AND r.max_lat < ?
AND w.highway IN ('primary','secondary','tertiary','residential','unclassified',
'living_street','primary_link','secondary_link','tertiary_link','trunk','trunk_link')
ORDER BY w.way_id
"""

QUERY = """
SELECT w.way_id, w.street_name, w.ref, w.highway, d.forward_allowed,
       d.backward_allowed, d.maxspeed_forward, d.maxspeed_backward,
       d.lane_tags_json, g.points_json
FROM ways_rtree r JOIN ways w USING(way_id)
JOIN traffic_sign_way_direction d USING(way_id) JOIN way_geom g USING(way_id)
""" + FILTER


def speed(value):
    return int(value) if value and value.isdigit() and 0 < int(value) <= 150 else 0


def position(pt, grid):
    x, y, dx, dy = grid
    return [round((pt[0]-x)*dx,1), round((y-pt[1])*dy,1)]


def extract(db, bounds=(8.34,8.48,48.96,49.045), grid=(84100000,490000000,0.00730,0.01112)):
    nodes, arcs, counts, ways = {}, [], collections.Counter(), []
    for wid, name, ref, road, fw, bw, a, b, raw, geom in db.execute(QUERY, bounds):
        if not (fw or bw):
            continue
        coords = [(round(lon*1e7), round(lat*1e7)) for lat, lon in json.loads(geom)]
        if len(coords)<2:
            continue
        counts.update(set(coords))
        tags = json.loads(raw)
        conditions = {k:v for k,v in tags.items() if 'conditional' in k}
        ways.append((wid,name or ref or road,road,fw,bw,speed(a),speed(b),conditions,coords))
    def node(pt):
        return nodes.setdefault(pt,len(nodes))
    def pos(pt):
        return position(pt, grid)
    for wid,name,road,fw,bw,a,b,cond,points in ways:
        start=0
        for j in range(1,len(points)):
            if j<len(points)-1 and counts[points[j]]<2:
                continue
            part=points[start:j+1]
            path=[pos(p) for p in part]
            length=round(sum(math.dist(p,q) for p,q in zip(path,path[1:])),1)
            if part[0]!=part[-1] and length>0:
                arcs.append([node(part[0]),node(part[-1]),wid,name,road,
                             a if fw else -1,b if bw else -1,cond,length,path[1:-1]])
            start=j
    return dict(nodes=list(map(pos,nodes)), edges=arcs, wayCount=len(ways))


if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source',type=Path)
    args=parser.parse_args()
    digest=hashlib.sha256()
    with args.source.open('rb') as f:
        for chunk in iter(lambda:f.read(2**20),b''):
            digest.update(chunk)
    with sqlite3.connect(args.source.resolve().as_uri()+'?immutable=1&mode=ro', uri=True) as db:
        data=extract(db)
        data["source"]=db.execute("select value from metadata where key='source_input_pbf'").fetchone()[0]
    data['sha256']=digest.hexdigest()
    print(data['source'], data['sha256'], data['wayCount'], len(data['nodes']),len(data['edges']))
    assert data['wayCount']>8000
    Path(__file__).with_name('karlsruhe.js').write_text('const region = '+json.dumps(data,ensure_ascii=False,separators=(',',':'))+';\n',encoding='utf-8')

"""Small independent projections from the two existing open road snapshots."""
import argparse
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3

from extract import FILTER, extract, position

HERE = Path(__file__).resolve().parent
BW = 'e973d279de2803b13037b9e87132be72f28a22d8f9c9bbef79d73093772b1849'
CH = '44176ac7aee8620c1b1ef8197b28629386c02bb943ca9226dc9570a259614a9b'
CREDIT = '© OpenStreetMap contributors · ODbL 1.0 · https://www.openstreetmap.org/copyright'


def require(test, message):
    if not test:
        raise ValueError(message)


def projection(path, country):
    digest = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024*1024), b''):
            digest.update(chunk)
    require(digest.hexdigest() == {'CH': CH, 'DE': BW}[country], 'Unexpected input for '+country)
    with closing(sqlite3.connect(path.resolve().as_uri()+'?mode=ro&immutable=1', uri=True)) as db:
        meta = dict(db.execute('SELECT key,value FROM metadata'))
        require(meta['country_code']==country and meta['road_geometry_policy']=='source_vertices_v1',
                'Unexpected road geometry or country')
        directed = db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='traffic_sign_way_direction'").fetchone()
        require(bool(directed) == (country=='DE'), 'Source capabilities changed')
        source = dict(sha256=digest.hexdigest(), country=country, attribution=CREDIT,
                      pbf=Path(meta['source_input_pbf']).name, schemaVersion=meta['schema_version'])
        if country == 'DE':
            require(source['pbf']=='baden-wuerttemberg-260913.osm.pbf', 'Unrecognized road date')
            # Keep the existing Karlsruhe sections, projection and vertex indices stable.
            original = extract(db)
            original.update(source=meta['source_input_pbf'],sha256=BW)
            require(render('region', original)==(HERE/'karlsruhe.js').read_bytes(),
                    'Karlsruhe extract changed')
            bounds = [7.832,7.853,47.984,48.001]
            grid = [78425000,479925000,0.00744,0.01112]
            data = extract(db, bounds, grid)
            # Guard against source speed clauses outside the direction table.
            for way, tags in {e[2]:e[7] for e in data['edges']}.items():
                recorded = dict(db.execute("""
                    SELECT key,raw_value FROM road_speed_source_tag
                    WHERE way_id=? AND key LIKE 'maxspeed%conditional%'
                """, (way,)))
                require(tags==recorded, 'Conditional tag mismatch')
            source.update(snapshot='2026-09-13', bounds=bounds, grid=grid)
            return dict(schema='freiburg-directed-v1', source=source, **data)

        # Switzerland has no evidence of direction or time rules in this schema.
        # Keep a way inventory, with no route nodes or inferred direction flags.
        bounds = [7.582,7.601,47.549,47.559]
        grid = [75915000,475540000,0.00750,0.01112]
        ways = []
        query = """
            SELECT w.way_id,w.street_name,w.ref,w.highway,w.maxspeed,g.points_json
            FROM ways_rtree r JOIN ways w USING(way_id) JOIN way_geom g USING(way_id)
        """ + FILTER
        for wid,name,ref,road,raw,geom in db.execute(query,bounds):
            points = [position((round(lon*1e7),round(lat*1e7)),grid) for lat,lon in json.loads(geom)]
            if len(points)>=2:
                ways.append([wid,name or ref or road,road,raw,points])
        source.update(snapshot=None,bounds=bounds,grid=grid)
        return dict(schema='basel-inventory-v1',source=source,ways=ways)


def render(name,data):
    return ('const '+name+' = '+json.dumps(data,ensure_ascii=False,separators=(',',':'))+';\n').encode()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baden_wuerttemberg',type=Path)
    parser.add_argument('switzerland',type=Path)
    parser.add_argument('--check',action='store_true')
    args=parser.parse_args()
    outputs = {'freiburg':projection(args.baden_wuerttemberg,'DE'),
               'basel':projection(args.switzerland,'CH')}
    for name,data in outputs.items():
        content = render(name,data)
        file=HERE/(name+'.js')
        if args.check:
            require(content==file.read_bytes(), 'Stale '+name+' extract')
        else:
            file.write_bytes(content)
        print(name,len(content),'bytes',hashlib.sha256(content).hexdigest())

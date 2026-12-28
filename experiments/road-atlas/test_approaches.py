"""Cross-check the Python review against the original JavaScript station selection."""
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import unittest

from approaches import HERE, approaches, audit, crosses, project


class ApproachChecks(unittest.TestCase):
    def test_oriented_tangent_in_east_south_grid(self):
        edge = [4, 9, 13, 'example', 'residential', -1, 0]
        self.assertIsNone(project((2, 0), (0, 0), (0, 0)))
        for point, a, b, expected in [
            ((5, 1), (0, 0), (10, 0), (90, 'right', 270, 'left')),
            ((1, 5), (0, 10), (0, 0), (0, 'right', 180, 'left')),
            ((0, 5), (0, 10), (0, 0), (0, 'unknown', 180, 'unknown')),
            ((0.1, 1), (0, 0), (10, 0), (None, 'unknown', None, 'unknown')),
        ]:
            hit = project(point, a, b)
            f, r = approaches(edge, point, hit, False)
            self.assertEqual((f['bearing_deg'], f['site_side'], r['bearing_deg'], r['site_side']),
                             expected)
            self.assertFalse(f['modeled'])
            self.assertTrue(r['modeled'])
            self.assertEqual((r['from_node'], r['to_node']), (9, 4))
            self.assertIsNone(approaches(edge, point, hit, True)[0]['bearing_deg'])

    def test_only_strict_crossings(self):
        a, b = (0, 0), (10, 0)
        self.assertTrue(crosses(a, b, (3, -1), (3, 5)))
        self.assertTrue(crosses(b, a, (3, -1), (3, 5)))
        for c, d in [((0, -1), (0, 1)), ((4, 0), (4, 1)), ((1, 0), (6, 0)),
                     ((1, 1), (8, 1)), ((2, 0), (2, 0)), ((11, -1), (11, 1))]:
            self.assertFalse(crosses(a, b, c, d))

    def test_same_sections_and_directions_as_atlas(self):
        code = """
const fs=require('node:fs')
const read=file=>JSON.parse(fs.readFileSync(file,'utf8').split(' = ',2)[1].trim().slice(0,-1))
const region=read('karlsruhe.js'), layer=read('charging-sites.js')
const graph=require('./graph.js')(region)
const sites=require('./charging.js').associateSites(region,layer.sites)
const rows=sites.filter(s=>s.status==='unique').map(s=>{
 const road=graph.inspect(s.first.edge,{hour:12,weekday:true})
 return [s.id,s.first.edge,road.way,s.first.meters,road.forward.allowed,road.backward.allowed]
})
console.log(JSON.stringify(rows))
"""
        baseline = json.loads(subprocess.check_output(['node', '-e', code], cwd=HERE))
        report = audit()
        self.assertFalse(report['source_reviewed'])
        rows = report['records']
        self.assertEqual(len(rows), 71)
        for row, (idx, section, way, meters, f, r) in zip(rows, baseline, strict=True):
            self.assertEqual((row['record'], row['section'], row['way']), (idx, section, way))
            self.assertAlmostEqual(row['distance_m'], meters, delta=0.005001)
            self.assertEqual([d['modeled'] for d in row['directions']], [f, r])
            self.assertIsNone(row['source_review'])
            self.assertIn(row['site_source'], report['charging_attribution'])
            self.assertEqual(row['evidence'], 'proximity_only')
            for key in ('entrance', 'grade', 'physical_barrier', 'crossing_permission'):
                self.assertEqual(row[key], 'unknown')
        sides = Counter(d['site_side'] for r in rows for d in r['directions'] if d['modeled'])
        self.assertEqual(sides, {'left': 50, 'right': 54, 'unknown': 28})

    def test_reject_other_snapshot(self):
        with self.assertRaisesRegex(ValueError, 'pinned Karlsruhe'):
            audit(Path(__file__))

    @unittest.skipUnless(os.getenv('BW_ROADS'), 'set BW_ROADS for the pinned public road snapshot')
    def test_service_road_evidence(self):
        report = audit(Path(os.environ['BW_ROADS']))
        self.assertTrue(report['source_reviewed'])
        rows = {r['record']: r for r in report['records']}
        review = {n: r['source_review'] for n, r in rows.items()}
        self.assertTrue(all(r['entrance'] == 'unknown' for r in rows.values()))
        self.assertTrue(all(d['road']['way'] == rows[n]['way'] for n, d in review.items()))
        self.assertEqual(Counter(d['link'] for d in review.values()), {
            'shared_source_node': 18, 'no_shared_node_in_extract': 46,
            'no_driveway_or_aisle_in_radius': 7})
        crossings = Counter(len(r['projected_crossings']) for r in review.values())
        self.assertEqual(crossings, {0: 52, 1: 17, 2: 1, 4: 1})
        service = {n: r['nearest_service'] for n, r in review.items() if r['nearest_service']}
        self.assertEqual(len(service), 64)
        self.assertEqual(sum(r['distance_m'] < rows[n]['distance_m'] for n, r in service.items()), 39)
        self.assertEqual(sum(bool(r['common_nodes']) for r in service.values()), 18)
        self.assertEqual({c['node'] for c in service[16]['common_nodes']}, {1417317807, 2622310042})
        self.assertEqual(service[30]['common_nodes'], [])
        self.assertEqual(service[30]['distance_m'], 4.72)
        self.assertEqual(len(review[30]['projected_crossings']), 4)
        self.assertEqual(service[82]['common_nodes'][0]['departing'], [
            {'direction': -1, 'status': 'unknown'}])
        for r in service.values():
            for node in r['common_nodes']:
                self.assertEqual(node['turn_permission'], 'unknown')


if __name__ == '__main__':
    unittest.main()

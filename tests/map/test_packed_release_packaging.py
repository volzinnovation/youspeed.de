import copy
from contextlib import closing
import gzip
import hashlib
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'scripts/map'))
import build_packed_release as builder
import packed_runtime as packed
import plan_packed_releases as planner
from validate_traffic_sign_runtime import validate


def approved_face(group, code, **fields):
    return {'group_id': group, 'revision': 'a' * 64, 'sign_code': code,
            'longitude': 8.5, 'latitude': 48.5, 'front_azimuth_deg': 233.0, **fields}


class PackedReleasePackagingTests(unittest.TestCase):
    def test_inline_pinned_coverage_is_not_mutated_by_release_urls(self):
        with tempfile.TemporaryDirectory() as temporary:
            fixture=self.fixture(Path(temporary))
            fixture['manifest']['coverage']={'poly':{'file':'old.poly','url':'https://example/old.poly'}}
            fixture['entry']['extras']['poly']={'name':'old.poly','size':7}
            fixture['contents']['old.poly']=b'polygon'
            original=copy.deepcopy(fixture['entry'])
            self.build(fixture,fixture['workspace'])
            self.assertEqual(fixture['entry'],original)

    def test_stale_or_corrupt_gzip_is_atomically_regenerated_from_installed_bytes(self):
        with tempfile.TemporaryDirectory() as temporary:
            path=Path(temporary)/'roads.yspg';path.write_bytes(b'old geometry')
            builder.artifact(path,'tag','owner/repo',True)
            for content in [b'new geometry with different bytes',b'final geometry']:
                path.write_bytes(content)
                if content==b'final geometry':path.with_name(path.name+'.gz').write_bytes(b'truncated gzip')
                artifact=builder.artifact(path,'tag','owner/repo',True)
                self.assertEqual(gzip.decompress(path.with_name(path.name+'.gz').read_bytes()),content)
                self.assertEqual(artifact['uncompressed_sha256'],hashlib.sha256(content).hexdigest())
                self.assertEqual(artifact['uncompressed_bytes'],len(content))
            self.assertFalse(list(Path(temporary).glob('*.partial')))

    def test_raw_context_is_referenced_and_legacy_delta_and_parts_are_removed(self):
        with tempfile.TemporaryDirectory() as temporary:
            fixture=self.fixture(Path(temporary))
            result=self.build(fixture,fixture['workspace'])
            root=fixture['workspace']/'fixture'/'bundle'
            manifest=json.loads((root/'fixture_manifest.json').read_text())
            self.assertEqual(manifest['min_app_version'], '1.7')
            self.assertEqual(packed.release_block_bytes(manifest), 8192)
            for item in (manifest['db'], manifest['packed_base']['roads']):
                with closing(packed.Reader(root/item['file'])) as reader:
                    self.assertEqual((reader.codec, reader.block), (2, 8192))
            self.assertIsNone(manifest['delta_index']);self.assertNotIn('db_parts',manifest)
            self.assertNotIn('compression',manifest['db'])
            self.assertTrue(manifest['db']['url'].endswith('.context.yspc'))
            names={item['file'] for item in result['release_files']}
            self.assertIn(manifest['db']['file'],names)
            self.assertFalse(any('delta_index' in name for name in names))
            for key in ['roads','nodes']:
                item=manifest['packed_base'][key];self.assertEqual(item['compression'],'gzip')
                self.assertIn(item['file']+'.gz',names)
                self.assertEqual(hashlib.sha256(gzip.decompress((root/(item['file']+'.gz')).read_bytes())).hexdigest(),item['uncompressed_sha256'])
            self.assertTrue(result['build_cache_identity'])

    def test_staged_legacy_frames_cannot_be_relabelled_as_the_new_recipe(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / 'legacy.yspc'
            packed.pack_chunks([b'SQLite format 3\0'], path, '00' * 32, block_bytes=packed.LEGACY_BLOCK)
            with self.assertRaisesRegex(ValueError, 'block size differs'):
                builder.validate_container_binding(path, b'YSPCTX1\0', '00' * 32)

    def test_completed_cache_is_bound_to_plan_version_source_and_recipe(self):
        with tempfile.TemporaryDirectory() as temporary:
            fixture=self.fixture(Path(temporary));result=self.build(fixture,fixture['workspace'])
            with patch.object(builder,'download_asset',side_effect=AssertionError('Cached result must not download')):
                self.assertEqual(builder.build_one(fixture['plan'],fixture['entry'],fixture['workspace']),result)
            changed=copy.deepcopy(fixture['entry']);changed['bundle_version']='new-packed-generation'
            with self.assertRaisesRegex(ValueError,'recipe/source plan changed'):
                self.build(fixture,fixture['workspace'],changed)
            args=(fixture['plan'],fixture['entry'],fixture['manifest'])
            baseline=builder.cache_identity(*args,{'builder':'old'},'1.5.7')
            self.assertNotEqual(baseline,builder.cache_identity(*args,{'builder':'new'},'1.5.7'))
            self.assertNotEqual(baseline,builder.cache_identity(*args,{'builder':'old'},'new-encoder'))
            source=copy.deepcopy(fixture['manifest']);source['db']['sha256']='a'*64
            self.assertNotEqual(baseline,builder.cache_identity(fixture['plan'],fixture['entry'],source,{'builder':'old'},'1.5.7'))

    def test_large_context_uses_ordered_release_parts_with_the_original_digest(self):
        with tempfile.TemporaryDirectory() as temporary:
            fixture = self.fixture(Path(temporary))
            with patch.object(builder, 'MAX_CONTEXT_ASSET_BYTES', 256):
                result = self.build(fixture, fixture['workspace'])
            root = fixture['workspace'] / 'fixture' / 'bundle'
            manifest = json.loads((root / 'fixture_manifest.json').read_text())
            parts = manifest['db_parts']
            self.assertGreater(len(parts), 1)
            self.assertTrue(all(0 < part['bytes'] <= 256 for part in parts))
            self.assertIsNone(manifest['db']['url'])
            complete = b''.join((root / part['file']).read_bytes() for part in parts)
            self.assertEqual(complete, (root / manifest['db']['file']).read_bytes())
            self.assertEqual(hashlib.sha256(complete).hexdigest(), manifest['db']['sha256'])
            names = {item['file'] for item in result['release_files']}
            self.assertNotIn(manifest['db']['file'], names)
            self.assertTrue({part['file'] for part in parts} <= names)

    def test_bw_rejects_pinned_mobidata_before_fetching_approvals_or_assets(self):
        with tempfile.TemporaryDirectory() as temporary:
            fixture = self.fixture(Path(temporary))
            fixture['entry']['region'] = 'baden-wuerttemberg'
            for source in ({'traffic_sign_inventory': [{'source_id': 'mobidata-bw-vzk'}]},
                           {'traffic_sign_runtime': {'source_snapshots': {'mobidata-bw-vzk': 'old'}}},
                           {'traffic_sign_runtime': {'mobidata_signs': 163504}}):
                fixture['manifest']['source'] = source
                with self.subTest(source=source), patch.object(subprocess, 'run') as network:
                    with self.assertRaisesRegex(ValueError, 'MobiData'):
                        builder.build_one(fixture['plan'], fixture['entry'], fixture['workspace'])
                    network.assert_not_called()
                    self.assertFalse(fixture['workspace'].exists())

    def test_baden_wuerttemberg_fetches_fresh_approvals_and_rejects_a_stale_build(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture = self.fixture(root)
            region = 'baden-wuerttemberg'
            fixture['entry'].update(region=region, manifest_file=f'{region}_manifest.json')
            fixture['manifest']['region'] = region
            poly = b'fixture\n1\n 8 48\n 9 48\n 9 49\n 8 49\n 8 48\nEND\nEND\n'
            fixture['entry']['extras']['poly'] = {'name': 'fixture.poly', 'size': len(poly)}
            fixture['contents']['fixture.poly'] = poly
            group = {'group_id': 'approved-fixture-sign', 'revision': 'a' * 64, 'sign_code': 'DE:265-3,8',
                     'longitude': 8.5, 'latitude': 48.5, 'front_azimuth_deg': 233.0}
            config = root / 'ssh_config'
            config.touch()
            snapshots = [subprocess.CompletedProcess([], 0, json.dumps({
                'schema_version': 1, 'region': region, 'rows': rows,
            })) for rows in ([group], [], [])]
            approved_workspace = fixture['workspace']
            revoked_workspace = root / 'revoked'
            with (patch.object(builder.approved_sign_groups, 'LIVE_SSH_CONFIG', config),
                  patch.object(subprocess, 'run', side_effect=snapshots) as ssh):
                approved = self.build(fixture, approved_workspace)
                with self.assertRaisesRegex(ValueError, 'recipe/source plan changed'):
                    self.build(fixture, approved_workspace)
                revoked = self.build(fixture, revoked_workspace)
            self.assertEqual(ssh.call_count, 3)
            self.assertIn('python -m inspector.export_sign_groups baden-wuerttemberg', ssh.call_args.args[0][-1])
            self.assertNotEqual(approved['build_cache_identity'], revoked['build_cache_identity'])
            self.assertTrue(approved['local_source_upgrade'])
            self.assertFalse(revoked['local_source_upgrade'])
            for workspace, count in ((approved_workspace, 1), (revoked_workspace, 0)):
                bundle = workspace / 'fixture' / 'bundle'
                manifest = json.loads((bundle / f'{region}_manifest.json').read_text())
                self.assertEqual(manifest['source']['packed_storage']['local_full_bw_upgrade'], bool(count))
                self.assertEqual(manifest['source']['approved_sign_groups']['count'], count)
                self.assertEqual(manifest['source']['approved_sign_groups']['groups'],
                                 {group['group_id']: group['revision']} if count else {})
                context = workspace / 'context.sqlite'
                with closing(builder.Reader(bundle / manifest['db']['file'])) as reader:
                    context.write_bytes(reader.read(0, reader.logical))
                with closing(sqlite3.connect(context)) as db:
                    if count:
                        rows = db.execute('SELECT record_key, sign_code FROM traffic_sign_inventory').fetchall()
                        self.assertEqual(rows, [(group['group_id'], group['sign_code'])])
                        self.assertEqual(db.execute("""SELECT r.kind, r.orientation_deg, a.status, a.way_id
                            FROM traffic_sign_runtime r JOIN traffic_sign_association a USING(sign_id)""").fetchall(),
                                         [('secondary', 53.0, 'inventory_only', None)])
                        self.assertEqual(db.execute('SELECT count(*) FROM traffic_sign_way_rule').fetchone()[0], 0)
                    else:
                        self.assertFalse(builder.approved_sign_groups.already_imported(db))

    def test_approved_warning_references_must_be_unique_and_resolve_in_the_same_export(self):
        warning = approved_face('warning', 'DE:131')
        speed = approved_face('speed', 'DE:274-70', warning_group_id='warning')
        for rows in (
            [speed], [warning, speed, warning], [warning, speed, dict(speed, group_id='another')],
            [warning, dict(speed, warning_group_id='speed')], [warning, dict(speed, warning_group_id=None)],
            [warning, dict(speed, sign_code='DE:278-70')], [warning, dict(speed, sign_code='DE:274')],
            [warning, dict(speed, sign_code='DE:274-999')], [warning, dict(speed, sign_code='DE:274[0]')],
            [dict(warning, sign_code='DE:131-99'), speed], [dict(warning, sign_code='DE:301'), speed],
        ):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                builder.approved_sign_groups.validate_export(
                    {'schema_version': 1, 'region': 'fixture', 'rows': rows}, 'fixture')

    def test_packed_warning_and_limit_preserve_both_approvals_without_creating_a_rule(self):
        approvals = builder.approved_sign_groups
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            fixture = self.fixture(root)
            poly = root / 'fixture.poly'
            poly.write_text('fixture\n1\n 8 48\n 9 48\n 9 49\n 8 49\n 8 48\nEND\nEND\n')
            fixture['entry']['extras']['poly'] = {'name': poly.name, 'size': poly.stat().st_size}
            fixture['contents'][poly.name] = poly.read_bytes()
            rows = [
                approved_face('warning', 'DE:131', latitude=48.50001),
                approved_face('speed', 'DE:274-70', warning_group_id='warning'),
                approved_face('nearby', 'DE:123'),
            ]
            snapshot = root / 'approvals.json'
            snapshot.write_text(json.dumps({'schema_version': 1, 'region': 'fixture', 'rows': rows}))
            self.build(fixture, fixture['workspace'], approval_database=snapshot)
            bundle = fixture['workspace'] / 'fixture' / 'bundle'
            manifest = json.loads((bundle / 'fixture_manifest.json').read_text())
            index = manifest['source']['approved_sign_groups']
            self.assertEqual(index['revision'], approvals.revision(rows))
            self.assertNotEqual(index['revision'], approvals.revision([
                rows[0], approved_face('speed', 'DE:274-70'), rows[2]]))
            self.assertEqual(index['groups'], {row['group_id']: row['revision'] for row in rows})
            recipe = manifest['source']['packed_storage']['builder_files_sha256']
            self.assertEqual(recipe['shared/tsr/sign-mappings/DE.json'], builder.digest(approvals.GERMAN_SIGN_MAPPING))
            context = root / 'context.sqlite'
            with closing(builder.Reader(bundle / manifest['db']['file'])) as reader:
                context.write_bytes(reader.read(0, reader.logical))
            with closing(sqlite3.connect(context)) as db:
                self.assertEqual(db.execute("""SELECT record_key, group_id, location_id, group_order,
                    json_extract(raw_properties_json, '$.panel_order'), latitude
                    FROM traffic_sign_inventory ORDER BY record_key""").fetchall(), [
                    ('nearby', 'nearby', 'nearby', None, None, 48.5),
                    ('speed', 'speed', 'speed', None, 2, 48.5),
                    ('warning', 'speed', 'speed', None, 1, 48.50001),
                ])
                evidence = dict(db.execute("""SELECT r.record_key, a.evidence_json FROM traffic_sign_runtime r
                    JOIN traffic_sign_association a USING(sign_id)"""))
                self.assertEqual(json.loads(evidence['speed']), {'danger_sign': {
                    'sign_id': 'streetshots-approved:warning', 'sign_code': 'DE:131', 'basis': 'approved_panels'}})
                self.assertEqual(evidence['warning'], '{}')
                self.assertEqual(evidence['nearby'], '{}')
                self.assertEqual(db.execute('SELECT count(*) FROM traffic_sign_way_rule').fetchone()[0], 0)
                self.assertTrue(validate(db, require=True)['ready'])

                # The same inventory can be refreshed with another pair or with the warning revoked.
                approvals.import_approved(db, [approved_face('warning', 'DE:101-14'),
                    approved_face('speed', 'DE:274[70]', warning_group_id='warning')], poly)
                self.assertEqual(db.execute("""SELECT sign_code, pictogram_code FROM traffic_sign_runtime
                    ORDER BY record_key""").fetchall(), [('DE:274[70]', 'DE:274-70'), ('DE:101-14', 'DE:101-14')])
                approvals.import_approved(db, [approved_face('speed', 'DE:274-70')], poly)
                self.assertEqual(db.execute("""SELECT record_key, json_extract(raw_properties_json, '$.panel_order')
                    FROM traffic_sign_inventory""").fetchall(), [('speed', None)])
                self.assertEqual(db.execute('SELECT evidence_json FROM traffic_sign_association').fetchall(), [('{}',)])
                self.assertTrue(validate(db, require=True)['ready'])

    def test_explicit_staged_files_are_reused_only_with_full_source_bindings(self):
        with tempfile.TemporaryDirectory() as temporary:
            fixture=self.fixture(Path(temporary));self.build(fixture,fixture['workspace'])
            original=fixture['workspace']/'fixture';target=Path(temporary)/'adopted'/'fixture'
            shutil.copytree(original/'work',target/'work');shutil.copytree(original/'bundle',target/'bundle')
            with (patch.object(builder,'build_geometry',side_effect=AssertionError('Must reuse verified geometry')),
                  patch.object(builder,'build_context',side_effect=AssertionError('Must reuse verified context')),
                  patch.object(builder,'extract',side_effect=AssertionError('Must reuse verified source nodes'))):
                adopted=self.build(fixture,target.parent,keep_extract=True)
            self.assertTrue(adopted['verification']['every_original_geometry_text_exact'])
            geometry=target/'bundle'/('fixture_'+fixture['entry']['bundle_version']+'.ways.yspg')
            with self.assertRaisesRegex(ValueError,'another source SQLite'):
                builder.validate_container_binding(geometry,b'YSPGEO1\0','00'*32)
            old=geometry.read_bytes();codec1=bytearray(old);codec1[92:96]=(1).to_bytes(4,'little');geometry.write_bytes(codec1)
            with self.assertRaisesRegex(ValueError,'codec2'):
                builder.validate_container_binding(geometry,b'YSPGEO1\0',builder.digest(target/'work'/'source.sqlite'))
            geometry.write_bytes(old)
            context=target/'bundle'/('fixture_'+fixture['entry']['bundle_version']+'.context.yspc')
            database=sqlite3.connect(target/'work'/'source.sqlite')
            try:
                with self.assertRaisesRegex(ValueError,'packed_generation'):
                    builder.verify_logical_tables(database,context,geometry,'another-generation')
            finally:database.close()
            (target/'result.json').unlink()
            node_json=target/'work'/'sign-nodes.json';document=json.loads(node_json.read_text())
            document['source_sqlite_sha256']='00'*32;node_json.write_text(json.dumps(document))
            with self.assertRaisesRegex(ValueError,'node JSON source provenance'):
                self.build(fixture,target.parent)

    def test_planner_skips_published_v4_generations_without_failure(self):
        with tempfile.TemporaryDirectory() as temporary:
            root=Path(temporary)
            def asset(identity,name,content):return {'id':identity,'name':name,'size':len(content),'digest':'sha256:'+hashlib.sha256(content).hexdigest()}
            db=b'database';manifest={'format':'youspeed.v3.bundle.manifest','region':'fixture','country_code':'DE',
                'bundle_version':'source','db':{'file':'db.gz','url':'https://github.com/owner/repo/releases/download/fixture/db.gz',
                'bytes':len(db),'sha256':hashlib.sha256(db).hexdigest()}}
            sources={1:json.dumps(manifest).encode(),4:json.dumps({'format':'youspeed.v4.bundle.manifest'}).encode()}
            def release(identity,tag,assets):return {'id':identity,'tag_name':tag,'draft':False,'html_url':'https://example/'+tag,'assets':assets}
            inventory=[release(1,'fixture',[asset(1,'fixture_manifest.json',sources[1]),asset(2,'db.gz',db)]),
                release(2,'fixture-pbf-latest',[asset(3,'fixture.osm.pbf',b'pbf')]),
                release(3,'fixture-packed-v1-2026-10-27',[asset(4,'fixture_manifest.json',sources[4])])]
            path=root/'inventory.json';path.write_text(json.dumps(inventory))
            def download(repo,item,output):
                output.parent.mkdir(parents=True,exist_ok=True);output.write_bytes(sources[item['id']]);return output
            with patch.object(planner,'download_asset',side_effect=download),patch.object(sys,'argv',
                ['planner','--inventory',str(path),'--workspace',str(root/'plan'),'--repo','owner/repo']):planner.main()
            plan=json.loads((root/'plan'/'plan.json').read_text())
            self.assertEqual(plan['failures'],[]);self.assertEqual(len(plan['bundles']),1)

    def fixture(self,root):
        source=root/'original.sqlite';db=sqlite3.connect(source)
        db.executescript('CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT);CREATE TABLE ways(way_id INTEGER PRIMARY KEY);CREATE TABLE way_geom(way_id INTEGER PRIMARY KEY,points_json TEXT);')
        db.execute("INSERT INTO metadata VALUES('country_code','DE')")
        db.execute('INSERT INTO ways VALUES(9007199254740993)')
        db.execute("INSERT INTO way_geom VALUES(9007199254740993,'[[49.0000000,8.0],[49.000001,8.000001]]')")
        db.commit();db.close()
        raw=source.read_bytes();compressed=gzip.compress(raw,mtime=0);pbf=b'fixture PBF bytes'
        manifest={'format':'youspeed.v3.bundle.manifest','schema_version':1,'variant':'v3','region':'fixture',
            'country_code':'DE','bundle_version':'source-1','min_app_version':'1.0',
            'db':{'file':'source.sqlite','bytes':len(compressed),'sha256':hashlib.sha256(compressed).hexdigest(),
                'compression':'gzip','uncompressed_bytes':len(raw),'uncompressed_sha256':hashlib.sha256(raw).hexdigest()},
            'db_parts':[{'file':'old-source.part1'}],'delta_index':{'file':'old-delta.json'}}
        entry={'region':'fixture','source_release_tag':'fixture','source_release_url':'https://example/fixture',
            'source_manifest_document':manifest,'release_tag':'fixture-packed-v1-2026-10-27','bundle_version':'2026-10-27-packed-v1',
            'manifest_file':'fixture_manifest.json','database_assets':[{'name':'source.sqlite.gz','size':len(compressed)}],
            'pbf_assets':[{'name':'source.osm.pbf','size':len(pbf)}],'extras':{}}
        return {'plan':{'repo':'owner/repo','version':'2026-10-27'},'entry':entry,'manifest':manifest,
            'workspace':root/'workspace','contents':{'source.sqlite.gz':compressed,'source.osm.pbf':pbf}}

    def build(self,fixture,workspace,entry=None,keep_extract=False,approval_database=None):
        def download(repo,item,output):
            output.parent.mkdir(parents=True,exist_ok=True);output.write_bytes(fixture['contents'][item['name']]);return output
        def extract(pbf,source,output):
            output.write_text(json.dumps({'schema':'youspeed.generic-sign-nodes.v1','node_count':0,'nodes':[],
                'source_sqlite_sha256':builder.digest(source),'source_pbf_sha256':builder.digest(pbf)}))
        with patch.object(builder,'download_asset',side_effect=download):
            if keep_extract:return builder.build_one(fixture['plan'],entry or fixture['entry'],workspace,retain_work=True)
            with patch.object(builder,'extract',side_effect=extract):
                return builder.build_one(fixture['plan'],entry or fixture['entry'],workspace,retain_work=True,
                                         approval_database=approval_database)


if __name__=='__main__':unittest.main()

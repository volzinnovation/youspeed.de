#!/usr/bin/env python3
"""Rebuild one region from a fresh PBF and stage its pinned source and packed drafts."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

from packed_runtime import digest, require
from plan_packed_releases import pin_artifact
from publish_packed_release import release_info
from rebuild_release_bundle import package_artifacts, write_json


ROOT = Path(__file__).resolve().parents[2]
CATALOG = ROOT / 'shared/packed-runtime/releases/source-plan-2026-10-27.json'
ASSET_LIMIT = 1_900_000_000


def available_targets():
    return sorted({entry['region'] for entry in json.loads(CATALOG.read_text())['bundles']})


def draft_exists(repo, tag):
    probe = subprocess.run(['gh', 'release', 'view', tag, '--repo', repo, '--json', 'isDraft'],
                           capture_output=True, text=True)
    if probe.returncode:
        require('release not found' in probe.stderr.lower(), probe.stderr.strip())
        return False
    require(json.loads(probe.stdout)['isDraft'], 'Expected a draft source release')
    return True


def stage_source(repo, tag, source_commit, files, manifest_name):
    expected = {path.name: (path.stat().st_size, 'sha256:' + digest(path)) for path in files}
    require(len(expected) == len(files) and manifest_name in expected, 'Invalid source asset set')
    require(all(size <= ASSET_LIMIT for size, _ in expected.values()), 'Oversized source asset')
    if not draft_exists(repo, tag):
        subprocess.run(['gh', 'release', 'create', tag, '--repo', repo, '--target', source_commit,
                        '--draft', '--latest=false', '--title', tag,
                        '--notes', 'Exact source files for the fresh lookahead bundle build.'], check=True)
    staged = release_info(repo, tag)
    require(staged['draft'] and staged['target_commitish'] == source_commit, 'Source draft identity differs')
    previous = {asset['name']: (asset['size'], asset.get('digest')) for asset in staged['assets']}
    require(all(expected.get(name) == value for name, value in previous.items()), 'Existing source draft bytes differ')
    missing = [path for path in files if path.name not in previous and path.name != manifest_name]
    if manifest_name not in previous:
        missing.append(next(path for path in files if path.name == manifest_name))
    for path in missing:
        subprocess.run(['gh', 'release', 'upload', tag, str(path), '--repo', repo], check=True)
    staged = release_info(repo, tag)
    require(staged['draft'] and {a['name']: (a['size'], a.get('digest')) for a in staged['assets']} == expected,
            'GitHub source draft verification failed')
    return staged


def rebuild(target, version, source_commit, repo):
    import build_packed_release

    report_dir = Path('mapdata/reports/full-refresh') / target
    source_tag = f'{target}-lookahead-source-{version}'
    input_tag = f'{target}-lookahead-input-{version}'
    prefetched = draft_exists(repo, input_tag)
    command = [sys.executable, 'scripts/map/rebuild_release_bundle.py', '--target', target,
               '--bundle-version', version, '--source-commit', source_commit, '--repo', repo,
               '--build-only', '--source-draft-tag', source_tag]
    if prefetched:
        command.extend(['--prefetched-source-tag', input_tag])
    subprocess.run(command, check=True)
    region_plan = json.loads((report_dir / 'plan.json').read_text())
    require(region_plan['region_slug'] == target, 'Region changed during source resolution')
    source_dir = Path('mapdata/bundles/v3') / target / version
    manifest_path = source_dir / region_plan['bundle_manifest_asset']
    manifest = json.loads(manifest_path.read_text())
    pbf = Path(region_plan['input_pbf_path'])
    shutil.rmtree(Path('mapdata/dist') / target)
    # Split only for the release transport. The packed builder reads the exact original PBF.
    pbf_uploads = []
    if prefetched:
        pbf_assets = json.loads((report_dir / 'prefetched-pbf.json').read_text())['assets']
    elif pbf.stat().st_size > ASSET_LIMIT:
        subprocess.run(['split', '-b', str(ASSET_LIMIT), '-d', '-a', '3', str(pbf),
                        str(source_dir / f'{pbf.name}.part')], check=True)
        pbf_uploads = sorted(source_dir.glob(f'{pbf.name}.part*'))
    else:
        pbf_uploads = [pbf]
    files = sorted(source_dir.iterdir())
    if pbf_uploads == [pbf]:
        files.append(pbf)
    sign_source = None
    if target == 'baden-wuerttemberg':
        sign_source = Path('mapdata/raw/mobidata-bw-signs.geojson')
        files.append(sign_source)
    staged = stage_source(repo, source_tag, source_commit, files, manifest_path.name)
    assets = {asset['name']: asset for asset in staged['assets']}
    if not prefetched:
        pbf_assets = [assets[path.name] for path in pbf_uploads]
    for path in pbf_uploads:
        if path != pbf:
            path.unlink()
    database_assets = [pin_artifact(item, assets) for item in (manifest.get('db_parts') or [manifest['db']])]
    extras = {'poly': pin_artifact(manifest['coverage']['poly'], assets)}
    if manifest.get('penalty_rules'):
        extras['penalty_rules'] = pin_artifact(manifest['penalty_rules'], assets)
    plan = {'format': 'youspeed.v4.pinned-release-plan', 'schema_version': 1,
            'repo': repo, 'version': version, 'bundles': [], 'failures': []}
    labels = [target]
    if target == 'karlsruhe-regbez':
        labels.append('deu-v3-data-karlsruhe-latest')
    workspace = Path('mapdata/build/fresh-packed')
    database = Path('mapdata/dist-v3') / target / 'speeds_v3.sqlite'
    for label in labels:
        entry = {'region': target, 'country_code': manifest['country_code'], 'fresh_source': True,
                 'source_release_tag': label, 'source_draft_tag': source_tag, 'source_release_id': staged['id'],
                 'source_release_url': staged['html_url'], 'source_manifest_document': manifest,
                 'source_manifest_asset': assets[manifest_path.name], 'source_bundle_version': version,
                 'pbf_release_tag': input_tag if prefetched else source_tag,
                 'pbf_assets': pbf_assets, 'database_assets': database_assets,
                 'extras': extras, 'release_tag': f'{label}-packed-v1-{version}',
                 'bundle_version': f'{version}-packed-v1', 'manifest_file': f'{target}_manifest.json'}
        if sign_source:
            entry['sign_source_assets'] = [assets[sign_source.name]]
        plan['bundles'].append(entry)
    write_json(report_dir / 'pinned-sources.json', plan)
    for entry in plan['bundles']:
        label = entry['source_release_tag']
        work = workspace / label / 'work'
        work.mkdir(parents=True, exist_ok=True)
        (work / 'source.sqlite').hardlink_to(database)
        for asset in extras.values():
            (work / asset['name']).hardlink_to(source_dir / asset['name'])
        build_packed_release.build_one(plan, entry, workspace, prefer_local_bw=False, local_pbf=pbf)
        subprocess.run([sys.executable, 'scripts/map/publish_packed_release.py', '--result',
                        workspace / label / 'result.json', '--repo', repo, '--source-commit', source_commit], check=True)
        for name in ('result.json', 'github-verified.json'):
            shutil.copyfile(workspace / label / name, report_dir / f'{label}-{name}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--target', choices=available_targets(), required=True)
    parser.add_argument('--version', required=True)
    parser.add_argument('--source-commit', required=True)
    parser.add_argument('--repo', required=True)
    args = parser.parse_args()
    require(re.fullmatch(r'[a-z0-9][a-z0-9._-]*', args.version), 'Invalid generation version')
    require(re.fullmatch(r'[0-9a-f]{40}', args.source_commit), 'Invalid source commit')
    require(re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', args.repo), 'Invalid repository')
    os.chdir(ROOT)
    rebuild(args.target, args.version, args.source_commit, args.repo)


if __name__ == '__main__':
    main()

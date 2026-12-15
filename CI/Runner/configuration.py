"""Validated local opt-in policy. Never load configuration from a queued PR."""
import json
from pathlib import Path
import re

NAME = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]{0,63}')
SLUG = re.compile(r'[a-z][a-z0-9-]{0,23}')
REPOSITORY = re.compile(r'[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9][A-Za-z0-9._-]*')

def missing(path):
    return (f'{path} does not exist. It is this computer\'s own list of projects and is never committed: '
            'create it in the shape of tests/config.json, with your own projects.')

def load(path):
    value = json.loads(Path(path).read_text())
    if set(value) != {'version','max_vms','poll_seconds','idle_seconds','job_seconds','projects'} or value['version'] != 1:
        raise ValueError('Unsupported configuration schema')
    for key, low, high in [('max_vms',1,2), ('poll_seconds',15,300), ('idle_seconds',30,600), ('job_seconds',60,7200)]:
        if type(value[key]) is not int or not low <= value[key] <= high:
            raise ValueError('Invalid '+key)
    ids, repos = set(), set()
    if not isinstance(value['projects'], list): raise ValueError('projects must be a list')
    for project in value['projects']:
        if not {'id','repository','owner','workflows','events','platforms'} <= set(project) or set(project)-{'id','repository','owner','workflows','events','platforms','public_owner_prs'}:
            raise ValueError('Invalid project keys')
        name, repo, owner = project['id'], project['repository'], project['owner']
        if not SLUG.fullmatch(name) or not REPOSITORY.fullmatch(repo) or repo.split('/')[0] != owner:
            raise ValueError('Invalid owner or repository identity')
        if name in ids or repo in repos: raise ValueError('Duplicate project')
        ids.add(name); repos.add(repo)
        if not project['workflows'] or not all(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*\.ya?ml', w) for w in project['workflows']):
            raise ValueError('Explicit workflow filenames required')
        if not project['events'] or not set(project['events']) <= {'pull_request_target','workflow_dispatch','push'}:
            raise ValueError('Unsupported workflow event')
        public = project.get('public_owner_prs')
        if public is not None:
            if not isinstance(public, dict) or set(public) != {'base_branch','workflow_sha256'}:
                raise ValueError('Invalid public owner PR policy')
            if project['events'] != ['pull_request_target'] or not NAME.fullmatch(public['base_branch']):
                raise ValueError('Public runners require only trusted target PR events')
            hashes = public['workflow_sha256']
            if not isinstance(hashes, dict) or set(hashes) != set(project['workflows']) or not all(isinstance(v,str) and re.fullmatch(r'[a-f0-9]{64}',v) for v in hashes.values()):
                raise ValueError('Public runners require every trusted workflow digest')
        if not project['platforms'] or not set(project['platforms']) <= {'macos','linux'}:
            raise ValueError('Unsupported platform')
        labels = set()
        for platform, lane in project['platforms'].items():
            if not {'base','label','profile','python'} <= set(lane) or set(lane)-{'base','label','profile','python','rosetta'}:
                raise ValueError('Invalid platform keys')
            if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._ -]{0,90}', lane['base']) or lane['base'].endswith((' ', '.')) or not NAME.fullmatch(lane['label']) or lane['label'] in labels:
                raise ValueError('Invalid or repeated base/label')
            labels.add(lane['label'])
            if lane['profile'] not in ('basic','blog-studio') or not re.fullmatch(r'/[A-Za-z0-9_./-]+', lane['python']):
                raise ValueError('Invalid trusted profile or guest Python path')
            if type(lane.get('rosetta',False)) is not bool or (lane.get('rosetta') and platform != 'linux'):
                raise ValueError('Rosetta is a Linux-only option')
    return value

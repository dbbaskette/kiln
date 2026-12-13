"""Explicit owner-only public PR policy; never trust workflow code from PR heads."""
import base64
import hashlib
from urllib.parse import quote

def approved_workflow(project, filename, revision, api):
    policy = project.get('public_owner_prs')
    if not policy or filename not in policy['workflow_sha256']:
        return False
    result = api(f"repos/{project['repository']}/contents/.github/workflows/{quote(filename,safe='')}?ref={quote(revision,safe='')}")
    if result.get('encoding') != 'base64' or result.get('type') != 'file':
        return False
    content = result.get('content')
    if not isinstance(content,str) or len(content) > 360000:
        return False
    try:
        raw = base64.b64decode(''.join(content.split()),validate=True)
    except (ValueError,TypeError):
        return False
    return len(raw) <= 256000 and hashlib.sha256(raw).hexdigest() == policy['workflow_sha256'][filename]

def public_workflows_approved(project, repo, api):
    policy = project['public_owner_prs']
    if repo.get('default_branch') != policy['base_branch']:
        return False
    listing = api(f"repos/{project['repository']}/actions/workflows?per_page=100")
    if listing.get('total_count',101) > 100 or not isinstance(listing.get('workflows'),list):
        return False
    active = [w.get('path') for w in listing['workflows'] if w.get('state') == 'active']
    allowed = ['.github/workflows/'+name for name in project['workflows']]
    if sorted(active) != sorted(allowed):
        return False
    return all(approved_workflow(project,name,policy['base_branch'],api) for name in project['workflows'])

"""Read-only queued-job discovery. A job can request a configured label, not host code."""
from dataclasses import dataclass
from urllib.parse import quote
import re
from public_policy import approved_workflow

@dataclass(frozen=True)
class Demand:
    project: str
    platform: str
    run_id: int
    job_id: int
    attempt: int

    @property
    def key(self):
        return f'{self.project}:{self.run_id}:{self.attempt}:{self.job_id}'

def authorized_run(project, run, api):
    if run.get('event') not in project['events'] or run.get('actor',{}).get('login') != project['owner']:
        return False
    if run.get('triggering_actor',{}).get('login',project['owner']) != project['owner']:
        return False
    if run.get('event') == 'pull_request_target':
        prs = run.get('pull_requests', [])
        public = project.get('public_owner_prs')
        if public:
            if not isinstance(prs,list) or len(prs) != 1 or not re.fullmatch(r'[a-f0-9]{40}',str(run.get('head_sha',''))):
                return False
            filename = run.get('path','').removeprefix('.github/workflows/')
            if run.get('path') != '.github/workflows/'+filename or filename not in project['workflows']:
                return False

        # GitHub returns [] for pull_request_target runs (confirmed against the
        # existing workflow). The owner/triggering-actor checks still apply;
        # trusted workflow YAML and repository policy enforce the fork boundary.
        for ref in prs:
            number = ref.get('number')
            if type(number) is not int or number <= 0: return False
            pr = api(f"repos/{project['repository']}/pulls/{number}")
            if pr.get('user',{}).get('login') != project['owner'] or pr.get('head',{}).get('repo',{}).get('full_name') != project['repository']:
                return False
            if public:
                revision = ref.get('base',{}).get('sha','')
                if pr.get('state') != 'open' or pr.get('head',{}).get('sha') != run['head_sha'] or pr.get('base',{}).get('ref') != public['base_branch'] or pr.get('base',{}).get('repo',{}).get('full_name') != project['repository']:
                    return False
                if not re.fullmatch(r'[a-f0-9]{40}',revision) or not approved_workflow(project,filename,revision,api):
                    return False
    if project.get('public_owner_prs') and run.get('event') != 'pull_request_target':
        return False
    return True

def discover(project, api):
    pending = []
    seen = set()
    for workflow in project['workflows']:
        # Filter at the server, so older queued runs cannot be hidden by a page
        # of completed runs. Bound each response and fail closed on truncation.
        for state in ('queued','in_progress','waiting','pending'):
            listing = api(f"repos/{project['repository']}/actions/workflows/{quote(workflow)}/runs?status={state}&per_page=100")
            if listing.get('total_count',0) > 100: raise ValueError('Workflow backlog exceeds discovery bound')
            for run in listing.get('workflow_runs',[]):
                run_id = run.get('id')
                if type(run_id) is not int or run_id in seen: continue
                seen.add(run_id)
                if not authorized_run(project,run,api): continue
                jobs = api(f"repos/{project['repository']}/actions/runs/{run_id}/jobs?filter=latest&per_page=100")
                if jobs.get('total_count',0) > 100: raise ValueError('Job backlog exceeds discovery bound')
                for job in jobs.get('jobs',[]):
                    if job.get('status') != 'queued' or type(job.get('id')) is not int: continue
                    requested = {label.lower() for label in job.get('labels',[])}
                    for platform, lane in project['platforms'].items():
                        supplied = {'self-hosted','arm64', 'macos' if platform == 'macos' else 'linux', lane['label'].lower()}
                        if lane['label'].lower() in requested and 'self-hosted' in requested and requested <= supplied:
                            pending.append(Demand(project['id'],platform,run_id,job['id'],run.get('run_attempt',1)))
    return sorted(pending,key=lambda d:(d.run_id,d.job_id))

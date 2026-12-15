#!/usr/bin/env python3
"""Owned one-job Tart VM lifecycle for explicitly configured owner-only repositories."""
import hashlib
import json
import os
from pathlib import Path
from public_policy import public_workflows_approved
from golden import check_image, record_clone
from demand import authorized_run
import re
import shutil
import subprocess
import threading
import time
import urllib.request
import uuid

VERSION = '2.337.0'
ASSETS = {
    'macos': ('osx', '5a2cd92908a93d7276a194e1de6008099f3e7946f3f8e14aa7a1a7b4a31fdec2'),
    'linux': ('linux', '9b1dc70626422526e3c94767cf024896beb15da5342a3f4819bf2feac13e0393'),
}
SCRIPT_DIR = Path(__file__).resolve().parent
PATH = '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin'

# Registration data enters only stdin, never command arguments or a shared file.
# Suppress config output; retain only temporary runner credentials inside the VM.
REGISTER = r'''
import json, os, pathlib, shutil, subprocess, sys
p=json.load(sys.stdin)
repository=p.pop('repository')
os.chdir('/tmp/local-ci-actions-runner')
env=dict(os.environ, ACTIONS_RUNNER_INPUT_TOKEN=p.pop('token'),
         PATH='/tmp/local-ci-runner-tools/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin')
result=subprocess.run(['./config.sh','--unattended','--ephemeral','--disableupdate',
    '--url','https://github.com/'+repository,'--name',p['name'],
    '--labels',p['label'],'--work','_work'],env=env,stdin=subprocess.DEVNULL,
    stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=120)
env.pop('ACTIONS_RUNNER_INPUT_TOKEN',None)
shutil.rmtree('_diag',ignore_errors=True)
sys.exit(result.returncode)
'''


class LifecycleError(RuntimeError):
    pass


def require_policy(project, repo, collaborators, fork_policy, workflow_policy):
    """Labels are insufficient: require sole ownership and an approved visibility policy."""
    if repo.get('full_name') != project['repository'] or type(repo.get('private')) is not bool or (not repo['private'] and not project.get('public_owner_prs')):
        raise LifecycleError('Repository identity/private boundary changed')
    if {c.get('login') for c in collaborators} != {project['owner']}:
        raise LifecycleError('Repository collaborators changed')
    if repo['private'] and any(fork_policy.get(k, True) for k in (
        'run_workflows_from_fork_pull_requests', 'send_write_tokens_to_workflows',
        'send_secrets_and_variables')):
        raise LifecycleError('Fork execution/credential policy changed')
    if workflow_policy.get('default_workflow_permissions') != 'read':
        raise LifecycleError('Workflow default token permissions changed')


class Service:
    def __init__(self, project, state, options):
        self.project = project
        self.repository = project['repository']
        self.options = options
        self.state = Path(state)
        self.vm_pattern = re.compile(r'lci-'+re.escape(project['id'])+r'-(?:macos|linux)-[0-9a-f]{16}')
        self.stop = threading.Event()
        self.print_lock = threading.Lock()
        self.state_lock = threading.Lock()

    def log(self, message):
        with self.print_lock:
            print(time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), message, flush=True)

    def call(self, arguments, *, data=None, timeout=120):
        # Captured output is never interpolated into errors (may contain a token).
        read_api = arguments[:4] == ['gh','api','--method','GET']
        attempts = 3 if read_api else 1
        if read_api:
            timeout = min(timeout,15)
        for attempt in range(attempts):
            try:
                result = subprocess.run(arguments, input=data, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, timeout=timeout,
                                        env=dict(os.environ, PATH=PATH, TART_NO_AUTO_PRUNE='1', TART_HOME=str(Path.home()/'.tart')))
            except subprocess.TimeoutExpired:
                if attempt + 1 == attempts:
                    raise
                if self.stop.wait(attempt+1):
                    raise LifecycleError('Stopping')
                continue
            if not result.returncode:
                return result.stdout
            diagnostic = result.stderr.decode('utf8',errors='replace')
            status = re.search(r'HTTP ([0-9]{3})',diagnostic)
            transient = status and (status.group(1) == '429' or status.group(1).startswith('5'))
            if not status:
                transient = re.search(r'could not resolve|failed to connect|connection reset|TLS handshake timeout|i/o timeout|network is unreachable',diagnostic,re.I)
            if read_api and transient and attempt+1 < attempts:
                if self.stop.wait(attempt+1):
                    raise LifecycleError('Stopping')
                continue
            # Coarse status only: captured stderr may contain tokens or private URLs.
            detail = ' (HTTP '+status.group(1)+')' if status else ''
            raise LifecycleError('Operation failed: '+arguments[0]+' '+arguments[1]+detail)

    def api(self, route, method='GET'):
        # Queries and captured subprocess diagnostics can contain private data.
        endpoint = route.split('?', 1)[0]
        if not re.fullmatch(r'repos/[A-Za-z0-9_./-]+', endpoint):
            endpoint = 'request'
        try:
            output = self.call(['gh', 'api', '--method', method, route])
        except subprocess.TimeoutExpired:
            raise LifecycleError('GitHub API '+method+' deadline exceeded: '+endpoint) from None
        except LifecycleError as error:
            raise LifecycleError(str(error)+' at '+method+' '+endpoint) from None
        return json.loads(output) if output.strip() else None

    def check_policy(self):
        repo = self.api('repos/'+self.repository)
        private = repo.get('private') is True
        require_policy(self.project, repo,
            self.api('repos/'+self.repository+'/collaborators?per_page=100'),
            self.api('repos/'+self.repository+'/actions/permissions/fork-pr-workflows-private-repos') if private else None,
            self.api('repos/'+self.repository+'/actions/permissions/workflow'))
        if not private and not public_workflows_approved(self.project,repo,self.api):
            raise LifecycleError('Public trusted workflow boundary changed')
        return not private

    def require_public_demand(self, demand):
        if demand is None:
            raise LifecycleError('Public registration requires an approved PR demand')
        run = self.api(f'repos/{self.repository}/actions/runs/{demand.run_id}')
        if run.get('run_attempt') != demand.attempt or not authorized_run(self.project,run,self.api):
            raise LifecycleError('Public PR demand changed or is unauthorized')

    def artifact(self, platform):
        os_name, expected = ASSETS[platform]
        name = f'actions-runner-{os_name}-arm64-{VERSION}.tar.gz'
        cache = self.state/'downloads'
        cache.mkdir(mode=0o700, parents=True, exist_ok=True)
        destination = cache/name
        if not destination.exists():
            temporary = cache/(name+'.partial-'+uuid.uuid4().hex)
            try:
                url = f'https://github.com/actions/runner/releases/download/v{VERSION}/{name}'
                with urllib.request.urlopen(url, timeout=60) as source, temporary.open('xb') as target:
                    shutil.copyfileobj(source, target)
                if hashlib.sha256(temporary.read_bytes()).hexdigest() != expected:
                    raise LifecycleError('Official runner digest mismatch')
                temporary.replace(destination)
            finally:
                temporary.unlink(missing_ok=True)
        if hashlib.sha256(destination.read_bytes()).hexdigest() != expected:
            raise LifecycleError('Cached runner digest mismatch')
        return destination

    def write_record(self, run, record):
        # Metadata only: never tokens or credential-bearing environment variables.
        temporary = run/'record.partial'
        temporary.write_text(json.dumps(record)+'\n')
        temporary.replace(run/'record.json')

    def remove_runner(self, name):
        if not self.vm_pattern.fullmatch(name):
            raise LifecycleError('Refusing cleanup of an unrelated runner')
        listing = self.api('repos/'+self.repository+'/actions/runners?per_page=100')
        if listing.get('total_count', 0) > 100:
            raise LifecycleError('Runner listing exceeded cleanup bound')
        for runner in listing['runners']:
            if runner['name'] == name:
                self.api('repos/'+self.repository+'/actions/runners/'+str(runner['id']), 'DELETE')

    def cleanup(self, record):
        vm = record['vm']
        if (record.get('repository') != self.repository or not self.vm_pattern.fullmatch(vm)
                or vm in {lane['base'] for lane in self.project['platforms'].values()}):
            raise LifecycleError('Invalid owned VM record')
        if record.get('clone_created'):
            check_image(Path.home()/'.tart', vm, cleanup=True)
            root = Path.home()/'.tart/vms'/vm
            try:
                self.call(['tart', 'stop', vm], timeout=30)
            except (LifecycleError, subprocess.TimeoutExpired):
                pass # Already stopped/missing; delete takes the VM lock itself.
            try:
                self.call(['tart', 'delete', vm], timeout=30)
            except LifecycleError:
                if root.exists(): raise
            if root.exists():
                raise LifecycleError('VM files remain after cleanup: '+vm)
        if record.get('registration_started'):
            self.remove_runner(vm)

    def recover(self, exclude_demands=()):
        # Only records written by this controller; never broad VM/runner pruning.
        runs = self.state/'runs'
        runs.mkdir(mode=0o700, parents=True, exist_ok=True)
        for record_path in sorted(runs.glob('*/record.json')):
            record = json.loads(record_path.read_text())
            if record.get('vm') != record_path.parent.name:
                raise LifecycleError('Ownership record path mismatch')
            if not record.get('cleaned') and record.get('demand') not in exclude_demands:
                self.cleanup(record)
                record['cleaned'] = True
                self.write_record(record_path.parent, record)

    def prune_logs(self):
        with self.state_lock:
            self._prune_logs()

    def _prune_logs(self):
        # Downloads stay cached once; each retired clone's duplicate archive is
        # removed. Keep at most 30 cleaned run logs per lane for at most 14 days.
        for platform in self.project['platforms']:
            records = []
            for path in (self.state/'runs').glob('*/record.json'):
                record = json.loads(path.read_text())
                if (record.get('repository') == self.repository and record.get('platform') == platform
                        and record.get('cleaned') and self.vm_pattern.fullmatch(record.get('vm', ''))):
                    bootstrap = path.parent/'bootstrap'
                    if bootstrap.exists():
                        shutil.rmtree(bootstrap)
                    records.append(path)
            records.sort(key=lambda p: p.stat().st_mtime, reverse=True)
            for index, path in enumerate(records):
                if index >= 30 or time.time()-path.stat().st_mtime > 14*86400:
                    shutil.rmtree(path.parent)

    def runner_is_busy(self, name):
        if not self.vm_pattern.fullmatch(name):
            raise LifecycleError('Invalid owned runner name')
        listing = self.api('repos/'+self.repository+'/actions/runners?per_page=100')
        if listing.get('total_count', 0) > 100:
            raise LifecycleError('Runner listing exceeded monitoring bound')
        return any(r['name'] == name and r.get('busy', False) for r in listing['runners'])

    def wait_command(self, args, logfile, *, timeout, monitor_policy=True, runner_name=None):
        with logfile.open('wb') as log:
            process = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=log,
                                       stderr=subprocess.STDOUT, env=dict(os.environ, PATH=PATH, TART_NO_AUTO_PRUNE='1', TART_HOME=str(Path.home()/'.tart')))
            deadline, next_policy = time.monotonic()+timeout, time.monotonic()+60
            idle_deadline = time.monotonic()+self.options['idle_seconds']
            started_job = False
            try:
                while process.poll() is None:
                    if self.stop.wait(1):
                        raise LifecycleError('Stopping')
                    if time.monotonic() > deadline:
                        raise LifecycleError('Operation deadline exceeded')
                    if runner_name and time.monotonic() >= next_policy:
                        # The listener writes this before executing workflow code.
                        # Once a job has started, busy telemetry adds no information.
                        started_job = started_job or any(
                            re.fullmatch(r'\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}Z: Running job: .+', line)
                            for line in logfile.read_text(errors='replace').splitlines())
                        started_job = started_job or self.runner_is_busy(runner_name)
                        if not started_job and time.monotonic() > idle_deadline:
                            raise LifecycleError('No job assigned within idle deadline')
                    if monitor_policy and time.monotonic() >= next_policy:
                        self.check_policy()
                        next_policy = time.monotonic()+60
                if process.returncode:
                    raise LifecycleError('Guest operation failed; inspect private local log')
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()

    def cycle(self, platform, *, prepare_only=False, demand=None):
        public = self.check_policy()
        if public and not prepare_only:
            self.require_public_demand(demand)
        lane = self.project['platforms'][platform]
        base = lane['base']
        check_image(Path.home()/'.tart', base)
        info = json.loads(self.call(['tart', 'get', base, '--format', 'json']))
        expected = 'darwin' if platform == 'macos' else 'linux'
        if info['Running'] or info['OS'] != expected:
            raise LifecycleError('Base must be stopped and match the selected OS')
        memory_limit = 4096
        if info.get('CPU', 9999) > 4 or info.get('Memory', 99999) > memory_limit:
            raise LifecycleError('Base exceeds approved CPU/memory bounds')
        archive = self.artifact(platform)
        vm = 'lci-'+self.project['id']+'-'+platform+'-'+uuid.uuid4().hex[:16]
        run = self.state/'runs'/vm
        run.mkdir(mode=0o700, parents=True)
        bootstrap = run/'bootstrap'
        bootstrap.mkdir(mode=0o700)
        for file in (SCRIPT_DIR/'profiles'/lane['profile']).glob('*.sh'):
            shutil.copyfile(file, bootstrap/file.name)
        shutil.copyfile(archive, bootstrap/'runner.tar.gz')
        record = {'repository': self.repository, 'vm': vm, 'platform': platform,
                  'demand': demand.key if demand else None, 'created_at': time.time(),
                  'clone_created': False, 'registration_started': False, 'cleaned': False}
        self.write_record(run, record)
        process = None
        try:
            # Record ownership before cloning, including partial clone failures.
            record['clone_created'] = True
            self.write_record(run, record)
            self.call(['tart', 'clone', base, vm], timeout=120)
            record_clone(Path.home()/'.tart/vms'/vm, base)
            arguments = ['tart', 'run', '--no-graphics', '--no-clipboard', '--no-audio',
                         '--dir=bootstrap:'+str(bootstrap)+':ro']
            if lane.get('rosetta'):
                arguments.append('--rosetta=rosetta')
            with (run/'tart.log').open('wb') as log:
                process = subprocess.Popen(arguments+[vm], stdout=log, stderr=subprocess.STDOUT,
                                           env=dict(os.environ, PATH=PATH, TART_NO_AUTO_PRUNE='1', TART_HOME=str(Path.home()/'.tart')))
            deadline = time.monotonic()+240
            while True:
                try:
                    self.call(['tart', 'exec', vm, '/usr/bin/true'], timeout=5)
                    break
                except (LifecycleError, subprocess.TimeoutExpired):
                    if self.stop.wait(2) or time.monotonic() > deadline or process.poll() is not None:
                        raise LifecycleError('Guest readiness failed')
            if platform == 'macos':
                guest = ['/bin/bash', '/Volumes/My Shared Files/bootstrap/runner-bootstrap.sh']
                python = lane['python']
            else:
                guest = ['/bin/bash', '-c', 'set -e; if test -d /mnt/kiln; then mountpoint -q /mnt/kiln || sudo -n /usr/bin/mount -t virtiofs com.apple.virtio-fs.automount /mnt/kiln; exec /bin/bash /mnt/kiln/bootstrap/runner-bootstrap.sh; fi; sudo -n mkdir -p /mnt/shared; mountpoint -q /mnt/shared || sudo -n mount -t virtiofs com.apple.virtio-fs.automount /mnt/shared; exec /bin/bash /mnt/shared/bootstrap/runner-bootstrap.sh']
                python = lane['python']
            self.wait_command(['tart', 'exec', vm, *guest], run/'bootstrap.log', timeout=1800)
            if prepare_only:
                self.log(platform+' bootstrap verified; no credential created')
                return
            if self.check_policy() != public:
                raise LifecycleError('Repository visibility changed during bootstrap')
            if public:
                self.require_public_demand(demand)
            if demand:
                job = self.api(f'repos/{self.repository}/actions/jobs/{demand.job_id}')
                if job.get('status') != 'queued':
                    self.log(platform+' demand ended before registration')
                    return
            if self.stop.is_set():
                raise LifecycleError('Stopping before registration')
            record['registration_started'] = True
            self.write_record(run, record)
            response = self.api('repos/'+self.repository+'/actions/runners/registration-token', 'POST')
            token = response.pop('token')
            data = json.dumps({'token': token, 'name': vm,
                               'label': lane['label'], 'repository': self.repository}).encode()
            del token, response
            try:
                self.call(['tart', 'exec', '-i', vm, python, '-c', REGISTER], data=data, timeout=180)
            finally:
                del data
            self.log(platform+' ephemeral repository runner ready')
            command = 'cd /tmp/local-ci-actions-runner; export PATH=/tmp/local-ci-runner-tools/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin; exec ./run.sh'
            self.wait_command(['tart', 'exec', vm, '/bin/bash', '-c', command],
                              run/'runner.log', timeout=self.options['job_seconds'], runner_name=vm)
            self.log(platform+' one-job runner exited')
        except Exception as error:
            # Cleanup can itself fail (for example a busy runner cannot yet be
            # deleted). Preserve the original sanitized cause before cleanup.
            detail = str(error) if isinstance(error, LifecycleError) else type(error).__name__
            record['failure'] = detail
            self.write_record(run, record)
            self.log(platform+' primary failure: '+detail)
            raise
        finally:
            try:
                self.cleanup(record)
                record['cleaned'] = True
                record['finished_at'] = time.time()
                self.write_record(run, record)
                self.prune_logs()
            finally:
                if process and process.poll() is None:
                    try:
                        process.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        process.terminate()
                        process.wait(timeout=10)

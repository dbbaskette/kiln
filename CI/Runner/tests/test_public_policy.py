"""Public owner-only abuse/registration fixtures: no real credentials or jobs."""
import base64
import copy
import hashlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from demand import Demand
import controller as service
from test_controller import FakeService, FakeProcess, PROJECT

class PublicService(FakeService):
    def __init__(self,state):
        super().__init__(state)
        self.project=copy.deepcopy(PROJECT)
        self.content=b'reviewed target workflow fixture'
        self.project['public_owner_prs']['workflow_sha256']={'verify-tart.yml':hashlib.sha256(self.content).hexdigest()}
        self.boundary[0].update(private=False,default_branch='main')
        self.run={'id':17,'run_attempt':1,'event':'pull_request_target','actor':{'login':'dbbaskette'},'triggering_actor':{'login':'dbbaskette'},'head_sha':'a'*40,'path':'.github/workflows/verify-tart.yml','pull_requests':[{'number':73,'base':{'sha':'b'*40}}]}
        self.pr={'state':'open','user':{'login':'dbbaskette'},'head':{'sha':'a'*40,'repo':{'full_name':self.repository}},'base':{'ref':'main','repo':{'full_name':self.repository}}}
        self.active=[{'path':'.github/workflows/verify-tart.yml','state':'active'}]
        self.change_after_bootstrap=False
    def api(self,route,method='GET'):
        if '/actions/workflows?' in route:
            self.requests.append((route,method));return {'total_count':len(self.active),'workflows':self.active}
        if '/contents/' in route:
            self.requests.append((route,method));return {'encoding':'base64','type':'file','content':base64.b64encode(self.content).decode()}
        if '/actions/runs/17' in route:return self.run
        if '/pulls/73' in route:return self.pr
        if '/actions/jobs/21' in route:return {'status':'queued'}
        return super().api(route,method)
    def wait_command(self,args,logfile,**kwargs):
        super().wait_command(args,logfile,**kwargs)
        if self.change_after_bootstrap:self.pr['head']['sha']='c'*40

class PublicPolicyTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.runner=PublicService(Path(self.tmp.name)/'state')
        self.mock=patch.object(service.subprocess,'Popen',FakeProcess);self.mock.start();self.addCleanup(self.mock.stop)
        self.demand=Demand('blog-studio','macos',17,21,1)
    def test_public_owner_pr_registers_once_without_private_fork_endpoint_and_cleans(self):
        self.runner.cycle('macos',demand=self.demand)
        self.assertEqual(sum(method=='POST' for _,method in self.runner.requests),1)
        self.assertFalse(any('/fork-pr-workflows-private-repos' in route for route,_ in self.runner.requests))
        self.assertIn(['tart','delete',self.runner.vm],self.runner.calls)
    def test_no_opt_in_no_generic_public_registration(self):
        with self.assertRaisesRegex(service.LifecycleError,'approved PR demand'):self.runner.cycle('macos')
        self.runner.project.pop('public_owner_prs')
        with self.assertRaises(service.LifecycleError):self.runner.cycle('macos',demand=self.demand)
        self.assertFalse(self.runner.calls)
        self.assertFalse(any(method=='POST' for _,method in self.runner.requests))
    def test_changed_workflow_or_extra_active_workflow_fails_before_allocation(self):
        self.runner.content=b'changed code'
        with self.assertRaises(service.LifecycleError):self.runner.cycle('macos',demand=self.demand)
        self.runner.content=b'reviewed target workflow fixture'
        self.runner.active.append({'path':'.github/workflows/foreign.yml','state':'active'})
        with self.assertRaises(service.LifecycleError):self.runner.cycle('macos',demand=self.demand)
        self.assertFalse(self.runner.calls)
    def test_foreign_actor_fork_and_stale_head_fail_before_allocation(self):
        for mutate in [lambda r:r.run['actor'].update(login='stranger'),lambda r:r.pr['head']['repo'].update(full_name='stranger/fork'),lambda r:r.pr['head'].update(sha='c'*40),lambda r:r.run.update(run_attempt=2)]:
            runner=PublicService(Path(self.tmp.name)/'other');mutate(runner)
            with self.assertRaises(service.LifecycleError):runner.cycle('macos',demand=self.demand)
            self.assertFalse(runner.calls)
    def test_head_change_during_bootstrap_cleans_without_credentials(self):
        self.runner.change_after_bootstrap=True
        with self.assertRaisesRegex(service.LifecycleError,'unauthorized'):self.runner.cycle('macos',demand=self.demand)
        self.assertFalse(any(method=='POST' for _,method in self.runner.requests))
        self.assertIn(['tart','delete',self.runner.vm],self.runner.calls)
    def test_wrong_base_or_write_default_token_is_rejected(self):
        self.runner.boundary[0]['default_branch']='other'
        with self.assertRaises(service.LifecycleError):self.runner.cycle('macos',demand=self.demand)
        self.runner.boundary[0]['default_branch']='main'
        self.runner.boundary[3]['default_workflow_permissions']='write'
        with self.assertRaises(service.LifecycleError):self.runner.cycle('macos',demand=self.demand)
        self.assertFalse(self.runner.calls)

if __name__=='__main__':unittest.main()

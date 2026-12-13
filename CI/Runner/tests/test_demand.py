import copy
import base64
import hashlib
import json
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
from configuration import load
from demand import discover
from service import Scheduler

CONFIG=load(Path(__file__).with_name('config.json'))

class Queue:
    def __init__(self,project):
        self.project=project
        self.run={'id':5,'run_attempt':1,'event':'pull_request_target','actor':{'login':'dbbaskette'},'triggering_actor':{'login':'dbbaskette'},'pull_requests':[]}
        self.jobs=[{'id':8,'status':'queued','labels':['self-hosted','blog-studio-tart-macos']}]
        self.empty=False
        self.content=b'fixture reviewed target workflow'
        self.project['public_owner_prs']['workflow_sha256']['verify-tart.yml']=hashlib.sha256(self.content).hexdigest()
        self.run.update(head_sha='a'*40,path='.github/workflows/verify-tart.yml',pull_requests=[{'number':73,'base':{'sha':'b'*40}}])
        self.pr={'state':'open','user':{'login':'dbbaskette'},'head':{'repo':{'full_name':self.project['repository']},'sha':'a'*40},'base':{'ref':'main','repo':{'full_name':self.project['repository']}}}
    def api(self,route,method='GET'):
        assert method=='GET'
        if '/jobs?' in route:return {'total_count':len(self.jobs),'jobs':self.jobs}
        if '/runs?' in route:return {'total_count':0 if self.empty else 1,'workflow_runs':[] if self.empty else [self.run]}
        if '/pulls/' in route:return self.pr
        if '/contents/' in route:return {'encoding':'base64','type':'file','content':base64.b64encode(self.content).decode()}
        raise AssertionError(route)

class FakeService:
    instances=[]
    def __init__(self,project,state,config):
        self.project,self.state=project,Path(state)
        self.stop=threading.Event();self.queue=Queue(project);self.queue.empty=True
        self.calls=[];self.recovery_error=False
        self.instances.append(self)
    def api(self,*args):return self.queue.api(*args)
    def check_policy(self):pass
    def log(self,*args):pass
    def recover(self,**kwargs):
        if self.recovery_error:raise RuntimeError('owned VM remains')
    def prune_logs(self):pass
    def cycle(self,platform,**kwargs):self.calls.append((platform,kwargs))

class DemandTests(unittest.TestCase):
    def setUp(self):self.project=copy.deepcopy(CONFIG['projects'][0]);self.queue=Queue(self.project)
    def test_empty_queue_allocates_nothing(self):
        self.queue.empty=True;self.assertEqual(discover(self.project,self.queue.api),[])
    def test_approved_public_target_event_and_duplicate_runs(self):
        jobs=discover(self.project,self.queue.api)
        self.assertEqual(len(jobs),1);self.assertEqual(jobs[0].key,'blog-studio:5:1:8')
    def test_public_missing_metadata_stale_head_fork_and_foreign_author_fail_closed(self):
        for mutate in [lambda q:q.run.update(pull_requests=[]),lambda q:q.run.update(head_sha='c'*40),lambda q:q.run.update(path='.github/workflows/other.yml'),lambda q:q.pr['head']['repo'].update(full_name='stranger/fork'),lambda q:q.pr['user'].update(login='stranger'),lambda q:q.pr.update(state='closed'),lambda q:q.pr['base'].update(ref='other'),lambda q:setattr(q,'content',b'changed workflow')]:
            queue=Queue(copy.deepcopy(self.project));mutate(queue)
            self.assertEqual(discover(queue.project,queue.api),[])
    def test_private_default_retains_target_event_without_pr_metadata(self):
        self.project.pop('public_owner_prs');self.queue.run['pull_requests']=[]
        self.assertEqual(len(discover(self.project,self.queue.api)),1)
    def test_public_configuration_requires_pins_and_target_event_only(self):
        for mutate in [lambda p:p.update(events=['push']),lambda p:p['public_owner_prs']['workflow_sha256'].clear(),lambda p:p['public_owner_prs'].update(base_branch='../main'),lambda p:p['public_owner_prs']['workflow_sha256'].update({'verify-tart.yml':'bad'})]:
            c=copy.deepcopy(CONFIG);mutate(c['projects'][0])
            with tempfile.TemporaryDirectory() as d:
                file=Path(d)/'config.json';file.write_text(json.dumps(c))
                with self.assertRaises(ValueError):load(file)
    def test_foreign_actor_event_and_labels_do_not_create_demand(self):
        for change in [{'actor':{'login':'stranger'}},{'triggering_actor':{'login':'stranger'}},{'event':'pull_request'}]:
            original=copy.deepcopy(self.queue.run);self.queue.run.update(change)
            self.assertEqual(discover(self.project,self.queue.api),[]);self.queue.run=original
        for labels in [['self-hosted','unrelated'],['self-hosted','blog-studio-tart-macos','x64']]:
            self.queue.jobs[0]['labels']=labels;self.assertEqual(discover(self.project,self.queue.api),[])
    def test_running_and_finished_jobs_are_not_demand(self):
        for status in ['in_progress','completed','waiting']:
            self.queue.jobs[0]['status']=status;self.assertEqual(discover(self.project,self.queue.api),[])
    def test_invalid_configuration_rejected_before_side_effects(self):
        for mutate in [lambda c:c.update(max_vms=30),lambda c:c['projects'][0]['platforms']['macos'].update(base='../base'),lambda c:c['projects'][0]['platforms']['macos'].update(profile='../../other')]:
            c=copy.deepcopy(CONFIG);mutate(c)
            with tempfile.TemporaryDirectory() as d:
                file=Path(d)/'config.json';file.write_text(json.dumps(c))
                with self.assertRaises(ValueError):load(file)

class SchedulerTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        FakeService.instances=[]
        self.scheduler=Scheduler(CONFIG,self.temp.name,factory=FakeService)
        self.addCleanup(self.scheduler.close)
        self.service=FakeService.instances[0]
    def test_idle_service_never_starts_vm(self):
        self.scheduler.tick();self.scheduler.tick()
        self.assertEqual(self.service.calls,[])
        self.assertEqual(json.loads((Path(self.temp.name)/'status.json').read_text())['active'],[])
    def test_one_queued_job_starts_once_with_global_limit_and_cooldown(self):
        self.service.queue.empty=False
        self.service.queue.jobs.append({'id':9,'status':'queued','labels':['self-hosted','blog-studio-tart-linux']})
        self.scheduler.tick()
        self.assertEqual(len(self.scheduler.active),1)
        for _,future in self.scheduler.active.values():future.result()
        self.scheduler.tick()
        self.assertEqual(len(self.scheduler.active),1)
        for _,future in self.scheduler.active.values():future.result()
        self.scheduler.tick();self.assertEqual(len(self.service.calls),2)
        self.assertEqual(self.scheduler.active,{})
    def test_unresolved_cleanup_prevents_further_vm_allocation(self):
        self.service.queue.empty=False;self.service.recovery_error=True
        self.scheduler.tick();self.assertEqual(self.service.calls,[])
        self.assertIn('Cleanup pending',self.scheduler.last_error)
    def test_second_project_routes_to_its_own_service(self):
        c=copy.deepcopy(CONFIG);p=copy.deepcopy(c['projects'][0]);p['id']='another';p['repository']='dbbaskette/another';c['projects'].append(p)
        scheduler=Scheduler(c,Path(self.temp.name)/'second',factory=FakeService)
        try:
            scheduler.services['another'].queue.empty=False
            scheduler.tick()
            for _,future in scheduler.active.values():future.result()
            self.assertEqual(scheduler.services['blog-studio'].calls,[])
            self.assertEqual(len(scheduler.services['another'].calls),1)
        finally:scheduler.close()

if __name__=='__main__':unittest.main()

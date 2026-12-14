#!/usr/bin/env python3
"""On-demand Tart CI. Default invocation validates and prints a plan only."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import fcntl
import json
from pathlib import Path
import signal
import threading
import time

from configuration import load, missing
from controller import Service
from demand import discover

DEFAULT_STATE = Path.home()/'.local/share/local-ci-service/state'

class Scheduler:
    def __init__(self, config, state, factory=Service):
        self.config, self.state = config, Path(state)
        self.services = {p['id']: factory(p,self.state/p['id'],config) for p in config['projects']}
        self.stop = threading.Event()
        self.active = {}
        self.cooldown = {}
        self.executor = ThreadPoolExecutor(max_workers=config['max_vms'])
        self.last_error = None

    def recover(self):
        for service in self.services.values():
            service.recover()
            service.prune_logs()

    def snapshot(self):
        value = {'updated_at':time.time(), 'active':[d.__dict__ for d,_ in self.active.values()],
                 'max_vms':self.config['max_vms'], 'error':self.last_error,
                 'projects':list(self.services), 'stopping':self.stop.is_set()}
        self.state.mkdir(parents=True,exist_ok=True)
        temp = self.state/'status.partial'
        temp.write_text(json.dumps(value,indent=2)+'\n')
        temp.replace(self.state/'status.json')

    def tick(self):
        self.last_error = None
        for key, (demand, future) in list(self.active.items()):
            if future.done():
                del self.active[key]
                self.cooldown[key] = time.monotonic()+120
                try: future.result()
                except Exception as error:
                    self.last_error = type(error).__name__+': '+str(error)
                    self.services[demand.project].log('run failed: '+self.last_error)
        if self.stop.is_set(): return
        # Recovery must finish before new allocation. Never recover a record
        # whose demand is still executing in this process.
        try:
            for service in self.services.values(): service.recover(exclude_demands=set(self.active))
        except Exception as error:
            self.last_error = 'Cleanup pending: '+type(error).__name__+': '+str(error)
            self.snapshot()
            return
        free = self.config['max_vms']-len(self.active)
        if free > 0:
            for project in self.config['projects']:
                service = self.services[project['id']]
                try:
                    # Repository policy is checked even when no jobs are queued.
                    service.check_policy()
                    jobs = discover(project,service.api)
                    for demand in jobs:
                        if free == 0: break
                        if demand.key in self.active or self.cooldown.get(demand.key,0) > time.monotonic(): continue
                        future = self.executor.submit(service.cycle,demand.platform,demand=demand)
                        self.active[demand.key] = (demand,future)
                        free -= 1
                except Exception as error:
                    self.last_error = type(error).__name__+': '+str(error)
                    service.log('discovery refused: '+self.last_error)
                if free == 0: break
        self.snapshot()

    def close(self):
        self.stop.set()
        for service in self.services.values(): service.stop.set()
        self.executor.shutdown(wait=True,cancel_futures=True)
        self.active.clear()
        self.snapshot()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command',nargs='?',choices=['plan','once','serve','status','prepare'],default='plan')
    parser.add_argument('--config',type=Path,default=Path(__file__).with_name('config.json'))
    parser.add_argument('--state',type=Path,default=DEFAULT_STATE)
    parser.add_argument('--project')
    parser.add_argument('--platform',choices=['macos','linux'],default='macos')
    args = parser.parse_args()
    if not args.config.is_file(): parser.error(missing(args.config))
    config = load(args.config)
    if args.command == 'plan':
        print(json.dumps({'mode':'on-demand','idle_vms':0,'state':str(args.state),'config':config},indent=2));return
    if args.command == 'status':
        file = args.state/'status.json'
        print(file.read_text() if file.exists() else '{"status":"not started"}')
        return
    import os
    os.umask(0o077)
    args.state.mkdir(parents=True,exist_ok=True)
    with (args.state/'service.lock').open('w') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        scheduler = Scheduler(config,args.state)
        for sig in (signal.SIGINT,signal.SIGTERM):
            signal.signal(sig,lambda *_: (scheduler.stop.set(),[s.stop.set() for s in scheduler.services.values()]))
        try:
            scheduler.recover()
            if args.command == 'prepare':
                if args.project not in scheduler.services: parser.error('Choose a configured --project')
                service = scheduler.services[args.project]
                if args.platform not in service.project['platforms']: parser.error('Platform not configured')
                service.cycle(args.platform,prepare_only=True)
                return
            while not scheduler.stop.is_set():
                scheduler.tick()
                if args.command == 'once':
                    # One discovery pass, then let those jobs finish normally.
                    for _, future in scheduler.active.values(): future.result()
                    break
                scheduler.stop.wait(config['poll_seconds'])
        finally:
            scheduler.close()

if __name__ == '__main__': main()

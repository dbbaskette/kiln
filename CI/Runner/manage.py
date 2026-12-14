#!/usr/bin/env python3
"""Install/start/stop the user's on-demand launch agent. Never creates a warm VM pool."""
import argparse
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
from configuration import load, missing

LABEL = 'com.dbbaskette.local-ci-service'
ROOT = Path(__file__).resolve().parent
INSTALL = Path.home()/'.local/share/local-ci-service/app'
PLIST = Path.home()/'Library/LaunchAgents'/f'{LABEL}.plist'
CONFIG = Path.home()/'.local/share/local-ci-service/config.json'
DOMAIN = f'gui/{os.getuid()}'
TARGET = f'{DOMAIN}/{LABEL}'

def launch(*args,check=True):
    return subprocess.run(['launchctl',*args],check=check)

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command',choices=['install','start','stop','status'])
    args=parser.parse_args()
    if args.command=='stop':
        launch('disable',TARGET)
        launch('bootout',TARGET,check=False)
        print('Service disabled. Owned active VMs are cleaned up during shutdown.')
    elif args.command=='start':
        if not PLIST.exists(): parser.error('Run install first')
        launch('enable',TARGET)
        launch('bootstrap',DOMAIN,str(PLIST))
    elif args.command=='status':
        launch('print',TARGET,check=False)
        subprocess.run([sys.executable,str(INSTALL/'service.py'),'status'],check=True)
    else:
        config = CONFIG if CONFIG.is_file() else INSTALL/'config.json'
        if not config.is_file(): parser.error(missing(CONFIG))
        load(config)
        # Refuse replacing a live controller. Stop explicitly so active work is visible.
        live=subprocess.run(['launchctl','print',TARGET],capture_output=True).returncode==0
        if live: parser.error('Stop the service before updating its installed code')
        os.umask(0o077)
        INSTALL.mkdir(parents=True,exist_ok=True)
        for name in ['service.py','controller.py','golden.py','configuration.py','demand.py','public_policy.py']:
            shutil.copyfile(ROOT/name,INSTALL/name)
        if config != INSTALL/'config.json': shutil.copyfile(config,INSTALL/'config.json')
        shutil.copytree(ROOT/'profiles',INSTALL/'profiles',dirs_exist_ok=True)
        logs=Path.home()/'Library/Logs/Local CI Service'
        logs.mkdir(parents=True,exist_ok=True)
        PLIST.parent.mkdir(parents=True,exist_ok=True)
        value={'Label':LABEL,'ProgramArguments':[sys.executable,str(INSTALL/'service.py'),'serve'],
               'RunAtLoad':True,'KeepAlive':True,'ThrottleInterval':60,'ExitTimeOut':180,
               'EnvironmentVariables':{'PATH':'/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin'},
               'StandardOutPath':str(logs/'service.log'),'StandardErrorPath':str(logs/'service-error.log')}
        PLIST.write_bytes(plistlib.dumps(value))
        launch('disable',TARGET) # Installation alone must not enable next-login startup.
        print('Installed. Run manage.py start to enable queue monitoring; idle VM count stays zero.')

if __name__=='__main__':main()

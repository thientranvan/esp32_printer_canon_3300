#!/usr/bin/python3
"""Install all three Ubuntu 22.04/24.04 CUPS printers. sudo python3 install_ubuntu.py"""
import argparse
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import urllib.request

# Assets come from this fixed commit, never main, so digests cannot drift from source.
# Bump commit and ASSETS together; check_ubuntu.py verifies both against git.
BASE='https://raw.githubusercontent.com/thientranvan/esp32_printer_canon_3300/189add4197b852b7507b648d13acff37244d8b8d/'
ASSETS = {'ubuntu/filter.py': '33973ff9855f712ea4ce891e1c08e6ee2ca3f1c0956292b0760c82cbdb231655', 'ubuntu/esp32-lbp3300.ppd': '518f8341cd55f3228e2f1908a3727bb38a4c2d1497e29fb2d07652538895092d', 'mac_backend.pl': 'a7e4a2357d08b30cd38aef5503f78c19f74645b32206d5b930ef5d614b0c4505', 'server-renderer/render.py': '7ee565a3bb81ceaedf3e18481dff18b1a544f056be7a56f77d913f9b62403bd9', 'server-renderer/build.sh': 'c3881a5d89ad271ab66217ec2563cd101cefc364c3d2b859db1f380315eb7c36', 'server-renderer/compress.c': 'd67bf57f7c133c73d74767d9a4dc54563a67c3daf1ba8c9f5082e8c30b9f2ecf', 'server-renderer/check.py': '665b0b30830db487f2412f8313c84ef1f13460a707794fca332c555ab19b3eba'}  # ASSET_MANIFEST
TARGET=Path('/usr/lib/cups/filter/esp32printer')


def run(*args, **kwargs):
    return subprocess.run(args,check=True,**kwargs)


def fetch(url,limit):
    with urllib.request.urlopen(url,timeout=30) as response:data=response.read(limit+1)
    if len(data)>limit:raise ValueError('Download too large')
    return data


def profile(host):
    host=str(ipaddress.IPv4Address(host))
    # Local station data is untrusted. Never turn it into shell text or a path.
    opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open('http://'+host+'/setup/profile.json',timeout=15) as r:data=r.read(4097)
    if len(data)>4096:raise ValueError('Profile too large')
    p=json.loads(data)
    if p.get('schema')!=1 or p.get('model')!='LBP3300' or p.get('ip')!=host or not re.fullmatch(r'esp32-[0-9a-f]{12}',p.get('id','')) or p['id']=='esp32-000000000000':
        raise ValueError('Invalid station identity')
    return host,p


def valid_name(name):
    return isinstance(name,str) and 0<len(name.encode('utf8'))<=192 and not any(ord(c)<32 or ord(c)==127 or c in '\\/";' for c in name)


def linux_backend(source):
    replacements={
        "my $cache = '/Library/Application Support/ESP32Printer';":"my $cache = '/var/lib/esp32printer';",
        "return 'mac-'.substr($digest->hexdigest,0,56);": "return 'linux-'.substr($digest->hexdigest,0,56);",
        "client_os=>'macos'":"client_os=>'linux'",
        'X-Print-Client-OS: macos':'X-Print-Client-OS: linux',
        "sub canon_duplex { return $_[0] =~ /(?:^|\\s)CNDuplex(?:=True)?(?:\\s|$)/i; }":
        "sub canon_duplex { return $_[0] =~ /(?:^|\\s)(?:CNDuplex(?:=True)?|Duplex=Duplex(?:NoTumble|Tumble)|sides=two-sided-(?:long|short)-edge)(?:\\s|$)/i; }",
    }
    for old,new in replacements.items():
        if source.count(old)!=1:raise ValueError('Backend source changed; update installer')
        source=source.replace(old,new)
    return source


APPARMOR_RULE='/usr/lib/cups/filter/esp32pdf Uxr,'
def allow_filter_apparmor(profiles=Path('/etc/apparmor.d'),enabled=Path('/sys/module/apparmor/parameters/enabled')):
    # cupsd//third_party has no mount rule, so bwrap inside esp32pdf is DENIED (25/12).
    # ponytail: unconfined filter (still runs as lp; bwrap sandboxes Poppler). Narrower:
    # own Px profile with mount/pivot_root/userns once tested on 22.04 and 24.04.
    profile=profiles/'usr.sbin.cupsd';local=profiles/'local/usr.sbin.cupsd'
    try:active=enabled.read_text().strip()=='Y'
    except OSError:active=False
    if not active or not profile.is_file() or (profiles/'disable/usr.sbin.cupsd').exists() or not shutil.which('apparmor_parser'):return False
    if '#include <local/usr.sbin.cupsd>' not in profile.read_text():
        print('Warning: cupsd AppArmor profile has no local include; add '+APPARMOR_RULE+' manually.');return False
    text=local.read_text() if local.exists() else ''
    if APPARMOR_RULE not in (line.strip() for line in text.splitlines()):
        with local.open('a') as f:f.write(('\n' if text and not text.endswith('\n') else '')+'# ESP32 printer: bwrap needs mount namespaces\n'+APPARMOR_RULE+'\n')
    run('apparmor_parser','-r',str(profile))
    return True

def queue_stopped(queue):
    # A stopped queue runs no backend: its held jobs resume through the new one,
    # which waits for or archives an old cloud receipt and never resends it.
    state=subprocess.run(['lpstat','-p',queue],capture_output=True,text=True,env={**os.environ,'LC_ALL':'C'})
    return state.returncode==0 and re.search(r'\bdisabled\b',state.stdout) is not None

def migrate_state(legacy,folder):
    # A cloud receipt migrates with its credential; the backend asks the server.
    for path in (legacy,folder):
        if (path/'pending.txt').exists():
            raise ValueError('Unresolved job; state not migrated')
    if not folder.exists() and legacy.is_dir():
        folder.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
        with tempfile.TemporaryDirectory(prefix='.state-migrate-',dir=folder.parent) as work:
            staged=Path(work)/'station'
            shutil.copytree(legacy,staged,copy_function=shutil.copy2)
            staged.chmod(0o700)
            for name in ('cloud.json','enrollment.json'):
                if (staged/name).exists():(staged/name).chmod(0o600)
            staged.rename(folder)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cloud-config',type=Path);parser.add_argument('--all',action='store_true');parser.add_argument('--single',action='store_true');parser.add_argument('--remote-id');parser.add_argument('ip',nargs='?');parser.add_argument('name',nargs='?');args=parser.parse_args()
    if os.geteuid()!=0:raise ValueError('Run with sudo python3 install_ubuntu.py')
    stations={'esp32-98c377a136b0':('192.168.1.199','Máy 1'),'esp32-1051db78a8fc':('192.168.1.200','Máy 2'),'esp32-1051db786a34':('192.168.1.201','Máy 3')}
    if args.all or (not args.single and not args.remote_id):
        failures=[]
        for station,(host,name) in stations.items():
            if subprocess.run([sys.executable,str(Path(__file__).resolve()),'--remote-id',station,host,name]).returncode:failures.append(name)
        if failures:raise ValueError('Installation incomplete: '+', '.join(failures))
        return
    release=dict(line.split('=',1) for line in Path('/etc/os-release').read_text().splitlines() if '=' in line)
    if release.get('ID','').strip('"')!='ubuntu' or release.get('VERSION_ID','').strip('"') not in ('22.04','24.04'):
        raise ValueError('Supported: Ubuntu 22.04 / 24.04 desktop, CUPS 2.x')
    if args.remote_id:
        if args.remote_id not in stations or args.ip!=stations[args.remote_id][0]:raise ValueError('Unknown remote station')
        host=args.ip;p={'id':args.remote_id,'name':stations[args.remote_id][1]}
    else:host,p=profile(args.ip)
    name=args.name or p['name']
    if args.name is None and os.isatty(0):name=input('Printer name ['+name+']: ').strip() or name
    if not valid_name(name):raise ValueError('Invalid printer name')
    station=p['id'];queue='ESP32_'+station.replace('-','');uri=f'esp32capt://{host}:9100/{station}'
    cache=Path('/var/lib/esp32printer')/station
    roots=[Path('/var/lib/esp32printer'),Path('/var/cache/cups/esp32printer')]
    if any(next(root.glob('*/pending.txt'),None) for root in roots):raise ValueError('Previous result uncertain. Inspect pending.txt; no automatic reprint or deletion.')
    if shutil.which('lpstat'):
        jobs=subprocess.run(['lpstat','-W','not-completed','-o'],capture_output=True,text=True)
        if any(not queue_stopped(q) for q in {line.split()[0].rsplit('-',1)[0] for line in jobs.stdout.splitlines() if line.startswith('ESP32_esp32')}):raise ValueError('Resolve queued jobs before reinstalling; nothing deleted')
        old=subprocess.run(['lpstat','-v',queue],capture_output=True,text=True)
        if old.returncode==0 and not old.stdout.strip().endswith('/'+station):raise ValueError('Queue belongs to another device')
    migrate_state(Path('/var/cache/cups/esp32printer')/station,cache)
    print('Installing:',name,host,station,flush=True)
    # A dead third-party repo (e.g. 404) must not block; install below still fails loudly.
    if subprocess.run(['apt-get','update']).returncode:print('Warning: apt-get update failed; using cached package lists.',flush=True)
    run('apt-get','install','-y','cups','cups-client','cups-filters','cups-ipp-utils','python3',
        'poppler-utils','python3-pil','bubblewrap','build-essential','curl','perl','ca-certificates')
    with tempfile.TemporaryDirectory(prefix='esp32-install-') as temp:
        work=Path(temp)
        for relative,digest in ASSETS.items():
            data=fetch(BASE+relative,2*1024*1024)
            if hashlib.sha256(data).hexdigest()!=digest:raise ValueError('SHA-256 mismatch: '+relative)
            dest=work/relative;dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(data)
        backend=work/'ubuntu/backend.pl';backend.write_text(linux_backend((work/'mac_backend.pl').read_text()))
        run('perl',str(backend),'--self-test')
        # Build as nobody; downloaded upstream archive is pinned and SHA-256 checked.
        run('chown','-R','nobody:nogroup',str(work));work.chmod(0o755)
        run('runuser','-u','nobody','--','sh',str(work/'server-renderer/build.sh'))
        renderer=work/'server-renderer'
        shutil.copyfile(work/'ubuntu/filter.py',renderer/'filter.py')
        run('runuser','-u','nobody','--','python3',str(renderer/'check.py'))
        TARGET.mkdir(parents=True,exist_ok=True)
        for file in renderer.iterdir():
            if file.name=='__pycache__':continue
            dest=TARGET/file.name
            if file.is_dir():
                shutil.copytree(file,dest,dirs_exist_ok=True)
            else:shutil.copyfile(file,dest)
        # The renderer/source tree must not remain writable by build user.
        run('chown','-R','root:root',str(TARGET));run('chmod','-R','go-w',str(TARGET))
        (TARGET/'capt-compress').chmod(0o755);(TARGET/'filter.py').chmod(0o755)
        shutil.copyfile(backend,TARGET/'backend.pl');(TARGET/'backend.pl').chmod(0o644)
        shutil.copyfile(work/'ubuntu/esp32-lbp3300.ppd',TARGET/'printer.ppd');(TARGET/'printer.ppd').chmod(0o644)
        wrapper=Path('/usr/lib/cups/backend/esp32capt')
        wrapper.write_text('#!/bin/sh\nexec /usr/bin/perl /usr/lib/cups/filter/esp32printer/backend.pl "$@"\n');wrapper.chmod(0o700)
        pdf=Path('/usr/lib/cups/filter/esp32pdf')
        pdf.write_text('#!/bin/sh\nexec /usr/bin/python3 /usr/lib/cups/filter/esp32printer/filter.py "$@"\n');pdf.chmod(0o755)
        allow_filter_apparmor()
        cache.mkdir(parents=True,exist_ok=True);cache.chmod(0o700)
        # Old cloud receipt: ask the server with the credential that uploaded it.
        # Ended jobs are archived (never resent); a running one is left to the backend.
        unresolved=(cache/'cloud-job.json').exists() and subprocess.run(['perl',str(TARGET/'backend.pl'),'--resolve-cloud',station,'120']).returncode!=0
        cloud_config=args.cloud_config or Path(__file__).resolve().parent/(station+'.cloud.json')
        if args.cloud_config and not cloud_config.is_file():raise ValueError('Cloud configuration file not found')
        if cloud_config.exists():
            # Installer is standalone; validate without importing repo-only helpers.
            raw=cloud_config.read_bytes()
            if len(raw)>4096:raise ValueError('Cloud configuration too large')
            c=json.loads(raw)
            if c.get('schema')!=1 or c.get('station_id')!=station or not re.fullmatch(r'[A-Za-z0-9_-]{32,256}',c.get('token','')):raise ValueError('Invalid cloud configuration')
            if unresolved and (cache/'cloud.json').exists():print('Warning: previous cloud job still unresolved; kept current cloud credential. Printing resolves it automatically.',flush=True)
            else:
                fd=os.open(cache/'cloud.json',os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600)
                with os.fdopen(fd,'w') as f:json.dump(c,f)
                (cache/'cloud.json').chmod(0o600)
        enrollment=subprocess.run(['perl',str(TARGET/'backend.pl'),'--enroll-cloud' if args.remote_id else '--enroll',host,station])
        if args.remote_id and enrollment.returncode:raise ValueError('Remote enrollment failed; rerun installer after server update')
        if enrollment.returncode:
            print('LAN installed. Cloud enrollment unavailable; rerun installer after station/server update.')
        run('cupstestppd','-q',str(TARGET/'printer.ppd'))
        run('systemctl','enable','--now','cups')
        run('lpadmin','-p',queue,'-v',uri,'-P',str(TARGET/'printer.ppd'),'-D',name,
            '-L','ESP32 '+host,'-o','printer-is-shared=false','-o','printer-error-policy=stop-printer')
        run('cupsaccept',queue);run('cupsenable',queue)
    print('Installed:',name,'('+host+')')
    print('Select A4 / Cassette 1. Duplex, layout and orientation: application print dialog.')
    print('Live ESP status: http://'+host+' ; local queue: lpstat -p '+queue+' -l')
    print('If interrupted after submission: inspect printer/ESP before resuming. No automatic resend.')


if __name__=='__main__':
    try:main()
    except (ValueError,OSError,subprocess.SubprocessError,KeyError) as error:
        raise SystemExit('Installation stopped: '+str(error))

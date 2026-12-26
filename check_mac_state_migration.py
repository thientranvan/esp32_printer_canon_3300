"""Run production migration/guards with real files and spaces, without root."""
import os,subprocess,tempfile,json
from pathlib import Path
source=Path('install_mac.sh').read_text()
assert 'cache_dir="/Library/Application Support/ESP32Printer"' in source
block=source[source.index('if [ -n "$active" ]'):source.index('current_uri=$(')]
with tempfile.TemporaryDirectory() as work:
 root=Path(work);old=root/'Caches/ESP32Printer/station';new=root/'Application Support/ESP32Printer/station'
 old.mkdir(parents=True,mode=0o700)
 for name,data in {'cloud.json':'{"token":"test-only"}','enrollment.json':'{"client_id":"existing"}','cloud-completed.json':'{"id":"previous"}'}.items():
  f=old/name;f.write_text(data);f.chmod(0o600)
 env={**os.environ,'active':'','cache_dir':str(new),'legacy_cache_dir':str(old)}
 (old/'pending.txt').write_text('uncertain LAN job')
 assert subprocess.run(['/bin/sh','-ec',block],env=env,capture_output=True).returncode!=0
 assert not new.exists(),'Migrated while LAN job unresolved'
 (old/'pending.txt').unlink()
 # A cloud receipt migrates with its credential; the backend asks the server.
 (old/'cloud-job.json').write_text('{"id":"receipt"}');(old/'cloud-job.json').chmod(0o600)
 subprocess.run(['/bin/sh','-ec',block],env=env,check=True)
 for name in ['cloud.json','enrollment.json','cloud-completed.json','cloud-job.json']:
  assert (new/name).read_bytes()==(old/name).read_bytes()
  assert (new/name).stat().st_mode&0o777==0o600
 (new/'cloud.json').write_text('keep persistent identity')
 subprocess.run(['/bin/sh','-ec',block],env=env,check=True)
 assert (new/'cloud.json').read_text()=='keep persistent identity','Merged stale legacy secrets'
 assert '/Library/Application Support/ESP32Printer' in Path('mac_backend.pl').read_text()
 assert '/Library/Application Support/ESP32Printer' in Path('configure_cloud.py').read_text()
# Held jobs block only a running queue: a stopped one resumes through the new backend.
loop=source[source.index('active=\n'):source.index('if [ -n "$active" ]')]
with tempfile.TemporaryDirectory() as work:
 fake=Path(work)/'lpstat';fake.write_text('#!/bin/sh\ncase "$2" in ESP32_esp32a*) echo "printer $2 disabled since now -";; *) echo "printer $2 is idle.  enabled since now";; esac\n');fake.chmod(0o700)
 script=loop.replace('/usr/bin/lpstat',str(fake))+'printf %s "$active"'
 def active(jobs):return subprocess.run(['/bin/sh','-ec',script],env={**os.environ,'jobs':jobs},capture_output=True,text=True,check=True).stdout
 assert active('')=='' and active('ESP32_esp32aa-12 user 1024 now\n')==''
 assert active('ESP32_esp32aa-12 user 1 now\nESP32_esp32bb-13 user 1 now\n')=='1'
print('PASS: legacy migration preserves identities, receipts and permissions; uncertain LAN job blocks migration, cloud receipt migrates; existing persistent state wins')

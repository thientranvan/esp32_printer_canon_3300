"""python3 check_ubuntu.py; add --render on Ubuntu with Poppler/Pillow/bwrap/compressor."""
import hashlib
import importlib.util
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT/'server-renderer'))
def load(name,path):
 spec=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
installer=load('installer',ROOT/'install_ubuntu.py');renderer=load('cups_renderer',ROOT/'ubuntu/filter.py')
# Download source is a fixed commit: its blobs must match the pins (25/12 main drift).
commit=re.fullmatch(r'https://raw\.githubusercontent\.com/thientranvan/esp32_printer_canon_3300/([0-9a-f]{40})/',installer.BASE)[1]
subprocess.run(['git','merge-base','--is-ancestor',commit,'HEAD'],cwd=ROOT,check=True)
for name,digest in installer.ASSETS.items():
 pinned=subprocess.run(['git','show',commit+':'+name],cwd=ROOT,capture_output=True,check=True).stdout
 assert hashlib.sha256(pinned).hexdigest()==digest,'Pin differs from BASE commit: '+name
 assert hashlib.sha256((ROOT/name).read_bytes()).hexdigest()==digest,'Asset changed; commit it, then bump BASE and pin: '+name
assert installer.valid_name('Máy 2') and not installer.valid_name('bad\nname') and not installer.valid_name('../printer')
for opts,mode in (('PageSize=A4 Duplex=DuplexTumble','short'),('sides=two-sided-short-edge','short'),
                  ('PageSize=A4 Duplex=DuplexNoTumble','long'),('sides=two-sided-long-edge','long'),('Duplex=None','')):
 assert renderer.options(opts)==mode,opts
assert "'1',sys.argv[5],'input.pdf'" in (ROOT/'ubuntu/filter.py').read_text()
assert 'application/pdf 0 esp32pdf' in (ROOT/'ubuntu/esp32-lbp3300.ppd').read_text()
for opts in ('PageSize=Letter','Duplex=bad','sides=bad'):
 try:renderer.options(opts)
 except ValueError:pass
 else:raise AssertionError(opts)
# Small valid PDF, page i reads "PAGE i", generated without external dependencies.
def text_pdf(count):
 objects=[b'<< /Type /Catalog /Pages 2 0 R >>',b'<< /Type /Pages /Kids ['+b' '.join(b'%d 0 R'%(4+2*i) for i in range(count))+b'] /Count %d >>'%count,
          b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>']
 for i in range(count):
  content=b'BT /F1 24 Tf 72 720 Td (PAGE %d) Tj ET'%(i+1)
  objects+=[b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595.276 841.89] /Resources << /Font << /F1 3 0 R >> >> /Contents %d 0 R >>'%(5+2*i),
            b'<< /Length %d >>\nstream\n'%len(content)+content+b'\nendstream']
 data=bytearray(b'%PDF-1.4\n');offsets=[]
 for i,obj in enumerate(objects,1):offsets.append(len(data));data+=b'%d 0 obj\n'%i+obj+b'\nendobj\n'
 xref=len(data);data+=b'xref\n0 %d\n0000000000 65535 f \n'%(len(objects)+1)
 for offset in offsets:data+=b'%010d 00000 n \n'%offset
 return bytes(data+b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n'%(len(objects)+1,xref))
backend=installer.linux_backend((ROOT/'mac_backend.pl').read_text())
assert "client_os=>'linux'" in backend and "'/var/lib/esp32printer'" in backend
# Real migration: keep identity/receipt, refuse unresolved state, never overwrite target.
with tempfile.TemporaryDirectory() as tmp:
 old=Path(tmp)/'cache';new=Path(tmp)/'lib';old.mkdir()
 (old/'cloud.json').write_text('credential');(old/'enrollment.json').write_text('identity')
 (old/'cloud-completed.json').write_text('receipt');(old/'cloud-job.json').write_text('cloud receipt migrates; backend asks server')
 (old/'pending.txt').touch()
 try:installer.migrate_state(old,new)
 except ValueError:pass
 else:raise AssertionError('Migrated unresolved job')
 assert not new.exists();(old/'pending.txt').unlink()
 installer.migrate_state(old,new)
 for name in ('cloud.json','enrollment.json','cloud-completed.json','cloud-job.json'):assert (new/name).read_bytes()==(old/name).read_bytes()
 assert (new/'cloud.json').stat().st_mode&0o777==0o600 and new.stat().st_mode&0o777==0o700
 (new/'cloud.json').write_text('keep existing');installer.migrate_state(old,new)
 assert (new/'cloud.json').read_text()=='keep existing'
 failed=Path(tmp)/'copy-failed'
 original=installer.shutil.copy2
 def broken(*args,**kwargs):raise OSError('Simulated copy failure')
 installer.shutil.copy2=broken
 try:
  try:installer.migrate_state(old,failed)
  except OSError:pass
  else:raise AssertionError('Copy error ignored')
 finally:installer.shutil.copy2=original
 assert not failed.exists(),'Published partial state'
 installer.migrate_state(old,failed)
 assert (failed/'enrollment.json').read_text()=='identity'

# AppArmor: append rule once, reload each time; skip when off/disabled/no profile.
with tempfile.TemporaryDirectory() as tmp:
 root=Path(tmp);(root/'local').mkdir();(root/'disable').mkdir();on=root/'enabled';on.write_text('Y\n')
 (root/'usr.sbin.cupsd').write_text('/usr/sbin/cupsd {\n  #include <local/usr.sbin.cupsd>\n}\n');(root/'local/usr.sbin.cupsd').write_text('# site')
 calls=[];run,which=installer.run,installer.shutil.which
 installer.run=lambda *a,**k:calls.append(a);installer.shutil.which=lambda name:'/sbin/'+name
 try:
  assert installer.allow_filter_apparmor(root,on) and installer.allow_filter_apparmor(root,on)
  assert (root/'local/usr.sbin.cupsd').read_text().splitlines().count(installer.APPARMOR_RULE)==1
  assert (root/'local/usr.sbin.cupsd').read_text().startswith('# site\n')
  assert calls==[('apparmor_parser','-r',str(root/'usr.sbin.cupsd'))]*2
  (root/'disable/usr.sbin.cupsd').touch();assert not installer.allow_filter_apparmor(root,on);(root/'disable/usr.sbin.cupsd').unlink()
  on.write_text('N\n');assert not installer.allow_filter_apparmor(root,on)
  assert not installer.allow_filter_apparmor(root,root/'missing') and len(calls)==2
 finally:installer.run,installer.shutil.which=run,which

compressed=bytes(8)+struct.pack('<II',1,3)+b'abc'
page=renderer.page_stream(compressed)
assert not page[9]&8,'bit 0x08 made E1A9 refuse cassette 1 (Máy 2, 26/12)'
for bad in (b'',compressed[:-1],compressed+b'x'):
 try:renderer.page_stream(bad)
 except ValueError:pass
 else:raise AssertionError('Invalid band accepted')
with tempfile.TemporaryDirectory() as tmp:
 folder=Path(tmp);b=folder/'backend.pl';b.write_text(backend)
 subprocess.run(['perl',str(b),'--self-test'],check=True)
 # Feed production parser exactly the bytes emitted by Ubuntu filter.
 start=backend.index('sub pages {');end=backend.index('# CUPS serializes',start)
 harness='use strict; use warnings; sub fail { die $_[0]; } sub packet {return pack("vv",$_[0],length($_[1]//"")+4).($_[1]//"");}\n'+backend[start:end]+'''\nlocal $/;my $job=<STDIN>;my @p=pages($job);die 'count' unless @p==1;'''
 subprocess.run(['perl','-e',harness],input=b'dBMpM`obED|~|000ccp0'+page+renderer.packet(3),check=True)
 if '--render' in sys.argv:
  # Real Ubuntu GS/Poppler/sandbox/compression path. No printer/network access.
  pdf=folder/'sample.pdf'
  pdf.write_bytes(text_pdf(1))
  if os.environ.get('ESP32_PDFTOPDF'):
   pair=folder/'pair.pdf';laid_out=folder/'layout.pdf'
   subprocess.run(['pdfunite',str(pdf),str(pdf),str(pair)],check=True)
   with laid_out.open('wb') as output:
    subprocess.run([os.environ['ESP32_PDFTOPDF'],'1','nobody','CUPS layout test','1',
                    'PageSize=A4 number-up=2 orientation-requested=4 Duplex=DuplexTumble',str(pair)],
                   env={**os.environ,'PPD':str(ROOT/'ubuntu/esp32-lbp3300.ppd')},stdout=output,check=True)
   pdf=laid_out
  spool=renderer.stream(pdf)
  subprocess.run(['perl','-e',harness],input=spool,check=True)
  # Same page x3: long edge rotates only side 2 (back of sheet 1), never 1/3.
  triple=folder/'triple.pdf';subprocess.run(['pdfunite',str(pdf),str(pdf),str(pdf),str(triple)],check=True)
  original=renderer.page_stream
  seen={}
  for mode in ('','short','long'):
   sides=seen[mode]=[];renderer.page_stream=lambda c:sides.append(c) or original(c)
   try:renderer.stream(triple,mode)
   finally:renderer.page_stream=original
  plain=seen[''];assert plain[0]==plain[1]==plain[2] and seen['short']==plain
  assert seen['long'][0]==seen['long'][2]==plain[0]!=seen['long'][1],'long edge must rotate only side 2'
  if Path('/usr/bin/cupstestppd').exists():subprocess.run(['cupstestppd','-q',str(ROOT/'ubuntu/esp32-lbp3300.ppd')],check=True)
# CUPS passes number-up/page-ranges in argv[5]; the filter's own pdftopdf applies
# them (26/12: 17 pages, number-up=2 -> 9 sides). page-ranges counts laid-out sides.
if Path('/usr/lib/cups/filter/pdftopdf').exists() and shutil.which('bwrap') and shutil.which('pdftotext'):
 with tempfile.TemporaryDirectory() as tmp:
  folder=Path(tmp);shutil.copy(ROOT/'ubuntu/filter.py',folder/'filter.py');shutil.copy(ROOT/'ubuntu/esp32-lbp3300.ppd',folder/'printer.ppd')
  layout=load('layout_filter',folder/'filter.py');(folder/'in.pdf').write_bytes(text_pdf(8))
  for opts,want in (('number-up=2',[[1,2],[3,4],[5,6],[7,8]]),('page-ranges=2-3',[[2],[3]]),
                    ('number-up=2 page-ranges=2',[[3,4]]),('Duplex=DuplexTumble number-up=2 page-ranges=1-2',[[1,2],[3,4]])):
   seen=[];layout.stream=lambda source,mode:seen.append(subprocess.run(['pdftotext',str(source),'-'],capture_output=True,check=True).stdout.decode()) or b''
   argv=sys.argv;sys.argv=['esp32pdf','1','user','title','1',opts,str(folder/'in.pdf')]
   try:layout.main()
   finally:sys.argv=argv
   got=[[int(n) for n in re.findall(r'PAGE (\d+)',side)] for side in seen[0].split('\f') if side.strip()]
   assert got==want,(opts,got)
 print('PASS: filter pdftopdf applies number-up and page-ranges (laid-out sides)')
print('PASS: Ubuntu manifest, options, input rejection, Linux backend and CAPT stream parser')

#!/usr/bin/env python3
"""Fetch the exact official evaluation ISO used by this local qualification."""
import hashlib,json,os,pathlib,shutil,time,urllib.request
BASE=pathlib.Path(__file__).resolve().parents[2]/'.local/WindowsQualification'
URL='https://software-static.download.prss.microsoft.com/sg/download/888969d5-f34g-4e03-ac9d-1f9786c66749/SERVER_EVAL_x64FRE_en-us.iso'
SIZE=5044094976
SHA256='3e4fa6d8507b554856fc9ca6079cc402df11a8b79344871669f0251535255325'
def main():
    if os.getuid()==0: raise RuntimeError('Ordinary user only')
    os.umask(0o077);BASE.mkdir(mode=0o700,parents=True,exist_ok=True)
    out=BASE/'SERVER_EVAL_x64FRE_en-us.iso';partial=out.with_suffix('.iso.partial')
    if out.exists() or partial.exists(): raise RuntimeError('Existing download retained; refusing overwrite')
    if shutil.disk_usage(BASE).free<SIZE+8*1024**3: raise RuntimeError('8 GiB reserve unavailable')
    digest=hashlib.sha256();count=0
    with urllib.request.urlopen(URL,timeout=60) as response,partial.open('xb') as f:
        if response.url!=URL or int(response.headers['Content-Length'])!=SIZE: raise RuntimeError('Official response identity changed')
        headers=dict(response.headers)
        while block:=response.read(4*1024**2):
            count+=len(block)
            if count>SIZE or shutil.disk_usage(BASE).free<8*1024**3: raise RuntimeError('Download size/space limit')
            f.write(block);digest.update(block)
        f.flush();os.fsync(f.fileno())
    if count!=SIZE or digest.hexdigest()!=SHA256: raise RuntimeError('Downloaded bytes differ from pinned local artifact')
    partial.rename(out)
    (BASE/'server2022-download.json').write_text(json.dumps({'sourcePage':'https://www.microsoft.com/en-us/evalcenter/download-windows-server-2022','resolvedURL':URL,'responseHeaders':headers,'bytes':count,'sha256':SHA256,'finishedAt':time.time()},indent=2)+'\n')
if __name__=='__main__':main()

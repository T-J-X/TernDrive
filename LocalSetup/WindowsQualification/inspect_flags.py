#!/usr/bin/env python3
"""Read only the bounded $Volume metadata of a cleanly exited owned guest case.
This diagnostic is not a provider health/admission policy.
"""
import argparse,importlib.util,json,pathlib,struct
spec=importlib.util.spec_from_file_location('owned_windows',pathlib.Path(__file__).with_name('owned_windows.py'));w=importlib.util.module_from_spec(spec);spec.loader.exec_module(w)
p=argparse.ArgumentParser();p.add_argument('--case',required=True);a=p.parse_args();case=w.case_path(a.case)
m=json.loads((case/'case.json').read_text())
if m['state']!='clean-exit' or m['phase']!='flag-experiment':raise RuntimeError('Need cleanly completed independent flag experiment')
path=case/'fixture.raw';w.regular(path,m['fixture'])
if w.sha(path)!=m['fixtureSHA256']:raise RuntimeError('Exited image changed')
with path.open('rb') as f:
    mbr=f.read(512)
    entries=[mbr[446+i*16:462+i*16] for i in range(4)]
    used=[e for e in entries if e[4]]
    if mbr[510:]!=b'\x55\xaa' or len(used)!=1 or used[0][4]!=7:raise RuntimeError('Unexpected MBR')
    lba,sectors=struct.unpack_from('<II',used[0],8);offset=lba*512;length=sectors*512
    if offset!=1048576 or length!=1071644672:raise RuntimeError('Unexpected partition extent')
    f.seek(offset);boot=f.read(512)
    bps=struct.unpack_from('<H',boot,11)[0];cluster=bps*boot[13];record_code=struct.unpack_from('<b',boot,64)[0]
    if boot[3:11]!=b'NTFS    ' or bps!=512 or cluster!=4096 or record_code!=-10:raise RuntimeError('Unexpected NTFS geometry')
    mft=struct.unpack_from('<Q',boot,48)[0]*cluster
    if mft+4*1024>length:raise RuntimeError('MFT record outside owned extent')
    f.seek(offset+mft+3*1024);record=bytearray(f.read(1024))
    if record[:4]!=b'FILE' or struct.unpack_from('<I',record,44)[0]!=3:raise RuntimeError('Not the bounded volume record')
    usa,count=struct.unpack_from('<HH',record,4)
    if count!=3 or usa<48 or usa+count*2>1024:raise RuntimeError('Bad update sequence array')
    for n in range(1,count):
        tail=n*bps-2
        if record[tail:tail+2]!=record[usa:usa+2]:raise RuntimeError('Torn MFT record')
        record[tail:tail+2]=record[usa+n*2:usa+n*2+2]
    cursor=struct.unpack_from('<H',record,20)[0];limit=struct.unpack_from('<I',record,24)[0];found=[]
    if not 48<=cursor<limit<=1024:raise RuntimeError('Invalid attribute bounds')
    while cursor+8<=limit:
        kind,size=struct.unpack_from('<II',record,cursor)
        if kind==0xffffffff:break
        if size<24 or cursor+size>limit:raise RuntimeError('Invalid attribute size')
        if kind==0x70:
            value_size=struct.unpack_from('<I',record,cursor+16)[0];value_offset=struct.unpack_from('<H',record,cursor+20)[0]
            if record[cursor+8]!=0 or value_size!=12 or value_offset<24 or value_offset+12>size:raise RuntimeError('Unexpected volume information')
            value=record[cursor+value_offset:cursor+value_offset+12]
            found.append({'major':value[8],'minor':value[9],'volumeFlags':struct.unpack_from('<H',value,10)[0]})
        cursor+=size
    if len(found)!=1:raise RuntimeError('Expected one volume information attribute')
result={'case':m['case'],'nonce':m['nonce'],'wholeSHA256':m['fixtureSHA256'],'offset':offset,'length':length,'readOnlyDiagnostic':True,**found[0]}
w.write_json(case/'raw-volume-flags.json',result);print(json.dumps(result,indent=2))

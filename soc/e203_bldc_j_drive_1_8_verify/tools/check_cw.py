"""Offline check of this particular CW release. No serial or programmer access."""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# Independent expected conducting pins during the high part of PWM, bit 0 is U.
# Ordered from the observed CBA cycle, looking at the protruding shaft.
SECTORS = [(5,2,1), (4,4,1), (6,4,2), (2,1,2), (3,1,4), (1,2,4)]

def require(ok, why):
    if not ok:
        raise ValueError(why)

def read_table(path, name):
    text=(ROOT/'firmware/base/src'/path).read_text(encoding='utf8')
    text=re.sub(r'/\*.*?\*/|//[^\n]*','',text,flags=re.S)
    hit=re.findall(r'\b'+name+r'\[8\]\s*=\s*\{([^}]+)\}',text)
    require(len(hit)==1, name+' must be unique')
    return bytes(int(x.strip(),0) for x in hit[0].split(','))

def check():
    fw=ROOT/'firmware/base/build'
    image=(fw/'e203_bldc_soc.bin').read_bytes()
    words=(fw/'ram.hex').read_text(encoding='ascii').splitlines()
    require(len(words)==2048 and all(len(w)==16 for w in words),'ITCM size')
    require(b''.join(bytes.fromhex(w)[::-1] for w in words)==image.ljust(16384,b'\0'),'ITCM contents')
    require(b'FW=J-DRIVE-1.8-VERIFY BOARD=19 PWM=GUARDED PP=' in image,'CW identifier')
    actual=read_table('main.c','action')
    nxt=read_table('motor_control.c','next')
    for name,arr in [('action',actual),('next',nxt)]:
        require(len(arr)==8 and arr[0]==arr[7]==0,'invalid code in '+name)
        require(image.count(arr)==1,'expected one compiled table for '+name)
        print(name,'image offset',hex(image.index(arr)))
    watch=[]
    for l in (ROOT/'verification/hall_cw.txt').read_text(encoding='utf8').splitlines():
        m=re.fullmatch(r'HALL ([01]{3}) H([1-6]) N([0-9]{4})',l)
        require(m and int(m[1],2)==int(m[2]),'bad CBA line')
        pair=(int(m[2]),int(m[3]))
        if not watch or pair!=watch[-1]:watch.append(pair)
    require(watch==list(zip([5,4,6,2,3,1,5],range(23,30))),'expected measured sequential CW events')
    print('CBA next  action HIN LIN   source return open')
    for i,(h,hi,lo) in enumerate(SECTORS):
        after=watch[i+1][0]
        require(watch[i][0]==h and nxt[h]==after and h^after in (1,2,4),'wrong successor')
        expected=sum((1 if hi&(1<<j) else 3 if lo&(1<<j) else 0)<<(2*j) for j in range(3))
        require(actual[h]==expected and hi&lo==0,'wrong sector '+str(h))
        require(SECTORS[(i+3)%6][1:]==(lo,hi),'opposite sector')
        src,sink,off=['UVW'[x.bit_length()-1] for x in (hi,lo,7^hi^lo)]
        print(f'{h:03b} H{after}    0x{expected:02x}    {hi:03b} {lo:03b}     {src}      {sink}      {off}')
    print('PASS measured CW order, six provisional source/sink pairs, H0/H7, BIN and ITCM')
if __name__=='__main__':
    subprocess.run([sys.executable,'-B',str(ROOT/'tools/check_board.py')],check=True)
    check()

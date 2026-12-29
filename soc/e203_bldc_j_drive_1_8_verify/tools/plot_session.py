"""Export the offline C control model CSV as a GTKWave session and a static chart."""
from pathlib import Path
from decimal import Decimal
import argparse
import csv

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('csv', type=Path, nargs='?', default=Path('sim/build/model/model_online.csv'))
path = parser.parse_args().csv
with path.open(encoding='utf-8',newline='') as f:
    rows=list(csv.DictReader(f))
states=['IDLE','CHECK','STARTUP','RAMP','RUN','FAULT']
handover=next(i for i,r in enumerate(rows) if r['pi_on']=='1')
if not handover or rows[handover-1]['ccr']!=rows[handover]['ccr']:
    raise SystemExit('Check the PI handover. CCR changed.')
times=[round(Decimal(r['time_ms'])*10000) for r in rows]
if any(b<=a for a,b in zip(times,times[1:])):
    raise SystemExit('Samples must be in increasing time order.')
series=[('startup',1),('ramp',1),('run',1),('pi_on',1),('valid',1),('target',16),
        ('reference',16),('hall_rpm',16),('model_rpm',0),('ccr',16),('duty_pct',0),
        ('p_ccr',0),('i_ccr',0),('p_q8',0),('i_q8',0),('edges',32)]
vcd=path.with_suffix('.vcd')
layout=['[dumpfile] "'+vcd.name+'"','[timestart] 0']
with vcd.open('w',encoding='ascii') as f:
    print('$comment J-DRIVE-1.8-VERIFY synthetic feedback, sampled per control tick. $end',
          '$timescale 100ns $end','$scope module model $end',sep='\n',file=f)
    for j,(name,w) in enumerate(series):
        kind='wire' if w else 'real'
        extent=f' [{w-1}:0]' if w>1 else ''
        print(f'$var {kind} {w or 1} s{j} {name}{extent} $end',file=f)
        layout.extend(['@24' if w>1 else '@28','model.'+name+extent.strip()])
    print('$upscope $end\n$enddefinitions $end',file=f)
    for t,r in zip(times,rows):
        if r['state'] not in states[2:5]:
            raise SystemExit('Unexpected control state '+r['state'])
        print(f'#{t}',file=f)
        if not t: print('$dumpvars',file=f)
        for state in states[2:5]:
            r[state.lower()]=int(r['state']==state)
        for letter in 'pi':
            r[letter+'_ccr']=int(r[letter+'_q8'])/256
        for j,(name,w) in enumerate(series):
            x=r[name]
            if w and not (0<=int(x)<(1<<w)):
                raise ValueError(name)
            prefix=f'{x}' if w==1 else f'b{int(x):b} ' if w else f'r{x} '
            print(prefix+'s'+str(j),file=f)
        if not t:print('$end',file=f)
path.with_suffix('.gtkw').write_text('\n'.join(layout)+'\n',encoding='ascii')

out=['<svg xmlns="http://www.w3.org/2000/svg" width="1160" height="960" viewBox="0 0 1160 960">',
     '<rect width="1160" height="960" fill="#fbfcfe"/>',
     '<style>text{font-family:"Microsoft YaHei","Noto Sans CJK SC",sans-serif}</style>']
def label(x,y,s,size=15,c='#2a465c',weight=400,anchor='start'):
    out.append(f'<text x="{x}" y="{y}" fill="{c}" font-size="{size}" font-weight="{weight}" text-anchor="{anchor}">{s}</text>')
def line(x,y,u,v,color='#d8e1eb',width=1):
    out.append(f'<path d="M{x},{y} L{u},{v}" stroke="{color}" stroke-width="{width}"/>')
blue,green,orange,gray='#165da9','#00816c','#bb4921','#61778e'
label(36,45,'J-DRIVE-1.8-VERIFY   /   软启动与在线调速',28,'#143652',700)
label(1120,44,'C 控制器仿真   ·   合成 Hall 反馈',17,orange,600,'end')
label(36,78,'1.8 控制器与虚拟电机。CCR 表示占空比请求，图中未接入实物。',16)
def panel(y,title,keys,limit,yticks,ticks,unit,until):
    x=lambda us: 94 + 1008*us/until
    h=lambda value:y+192-158*value/limit
    label(38,y,title,19,'#143652',600)
    for i,(_,legend,color) in enumerate(keys):
        a=604+i*168
        line(a,y-6,a+25,y-6,color,3)
        label(a+33,y,legend,15,color,600)
    for v in yticks:
        line(94,h(v),1102,h(v))
        label(80,h(v)+5,str(v),13,gray,400,'end')
    for v in ticks:
        a=x(v*(10000 if unit=='ms' else 10000000))
        line(a,y+34,a,y+192,'#e8edf2')
        label(a,y+213,str(v),13,gray,400,'middle')
    label(1121,y+213,unit,13,gray)
    marks=[handover] if unit=='ms' else [i for i in range(1,len(rows)) if rows[i]['target']!=rows[i-1]['target']]
    for i in marks:
        a=x(times[i])
        line(a,y+34,a,y+192,'#da9567',1.4)
    for key,_,color in keys:
        points=[]
        last=None
        for r,t in zip(rows,times):
            if t>until:break
            value=float(r[key])
            if key in ('target','ccr') and last is not None and value!=last:
                points.append(f'{x(t):.2f},{h(last):.2f}')
            points.append(f'{x(t):.2f},{h(value):.2f}')
            last=value
        out.append('<polyline stroke="'+color+'" fill="none" stroke-linejoin="round" stroke-width="2.1" points="'+' '.join(points)+'"/>')
panel(127,'01   参考与反馈转速  /  rpm',[('target','目标',gray),('reference','参考',blue),('hall_rpm','Hall 反馈',green)],1350,[0,400,800,1200],range(0,23,2),'s',times[-1])
panel(402,'02   PI 接管前后  /  CCR',[('ccr','请求值',blue)],400,[0,100,200,300,400],range(0,301,30),'ms',3000000)
label(94,648,f"接管发生在 {times[handover]/10000:.4f} ms。接管前后 CCR 均为 {rows[handover]['ccr']}，下一拍为 {rows[handover+1]['ccr']}。",15,orange,600)
panel(695,'03   闭环调速  /  CCR',[('ccr','请求值',blue),('i_ccr','积分项',green)],1500,[0,500,1000,1500],range(0,23,2),'s',times[-1])
label(38,940,'橙色竖线标记 PI 接管或目标变更。模型未按实物拟合，曲线仅供核对程序行为。',15)
out.append('</svg>')
path.with_suffix('.svg').write_text('\n'.join(out)+'\n',encoding='utf8')
print('Exported',len(rows),'model samples to',vcd,'+ GTKWave layout + SVG')

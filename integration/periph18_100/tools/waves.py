#!/usr/bin/env python3
"""Extract measured event windows from the two Icarus traces. No third-party packages."""
from pathlib import Path
from html import escape
from bisect import bisect_right
import hashlib, json, argparse

def parse(path):
    text=path.read_text()
    if '1ps' not in text.split('$enddefinitions')[0]:
        raise ValueError('Expected 1 ps VCD')
    ids={}; data={}; t=0
    for line in text.splitlines():
        if line.startswith('$var '):
            _,_,width,key,name,*_=line.split()
            if name in data: raise ValueError('Ambiguous signal '+name)
            ids[key]=name
            data[name]=[]
        elif line.startswith('#'):
            t=int(line[1:])
        elif line and line[0] in 'b01xz':
            bits,key=line[1:].split() if line[0]=='b' else (line[0],line[1:])
            if key in ids:
                data[ids[key]].append((t,int(bits,2) if set(bits)<=set('01') else -1))
    return data

def find(data,name,value,after=0):
    return next(t for t,v in data[name] if t>after and v==value)

vectors={'hall','hi','lo','accept_seq','applied_seq','rate_q','pending_q','seq','ticks','fault_q','flags'}
def label(name,v):
    if v<0:return 'X'
    if name in ('hi','lo','hall'): return format(v,'03b')
    if name in ('pending_q','fault_q','flags'):return hex(v)
    return str(v)

def panel(n,d,title,note,at,before,after,names):
    start=at-before; end=at+after
    rows=names.split()
    h=38+len(rows)*34
    def x(t):return 186+950*(t-start)/(end-start)
    svg=[f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1160 {h}">']
    for k in range(6):
        t=start+(end-start)*k/5
        svg.append(f'<path d="M{x(t)} 31V{h}" stroke="#304056"/><text y="20" x="{x(t)}" text-anchor="middle">{(t-at)/1000:+g}</text>')
    svg.append('<text y="20" x="16">相对时间 / ns</text>')
    for k,name in enumerate(rows):
        y=52+k*34
        color='#55cfbc' if name.startswith(('m_','irq_motor','rst_m','rate','hi','lo','seq','period','ticks','phase','pending')) or name=='m' else '#92c5ff'
        if name in ['brake','fault_q','mrst','hall']:color='#f6bb68'
        svg.append(f'<text x="16" y="{y+4}" fill="{color}">{name}</text>')
        svg.append(f'<path d="M180 {y+16}H1140" stroke="#213148"/>')
        events=d[name]
        i=bisect_right(events,(start,1<<128))-1
        if i<0:raise ValueError(name+' not initialized')
        a=[(start,events[i][1])]+[(t,v) for t,v in events[i+1:] if t<end]+[(end,0)]
        path=[]
        for j,((t,v),(u,_)) in enumerate(zip(a,a[1:])):
            l=x(t);r=x(u)
            if name in vectors:
                dx=min(3,(r-l)*0.3)
                path.append(f'M{l:.3f} {y}l{dx:.3f} -9H{r-dx:.3f}L{r:.3f} {y}l{-dx:.3f} 9H{l+dx:.3f}Z')
                s=label(name,v)
                if r-l>len(s)*8+8:
                    svg.append(f'<text x="{(l+r)/2:.1f}" y="{y+4}" text-anchor="middle">{s}</text>')
            else:
                path.append(('M' if not j else 'L')+f'{l:.3f} {y+8-16*v}H{r:.3f}')
        svg.append(f'<path fill="none" stroke="{color}" stroke-width="1.6" d="{" ".join(path)}"/>')
    svg.append(f'<path stroke="#f58477" stroke-width="2" stroke-dasharray="4 4" d="M{x(at)} 29V{h}"/></svg>')
    return f'<section id="p{n}"><small>0{n}　/　t₀ = {at/1e6:.6f} µs</small><h2>{escape(title)}</h2><p>{escape(note)}</p><div>{"".join(svg)}</div></section>'

def main():
    p=argparse.ArgumentParser()
    p.add_argument('--dir',type=Path,default=Path(__file__).resolve().parents[1]/'verification')
    root=p.parse_args().dir
    result=json.loads((root/'summary.json').read_text(encoding='utf-8'))
    if result['status']!='PASS':raise ValueError('Run the tests first')
    for name in ['peripheral.vcd','reset.vcd']:
        if hashlib.sha256((root/name).read_bytes()).hexdigest()!=result['evidence'][name]:
            raise ValueError('Run --waves again')
    d=parse(root/'peripheral.vcd'); r=parse(root/'reset.vcd')
    a=find(d,'accept_seq',2)
    b=find(d,'rate_q',3750,a)
    c=find(d,'applied_seq',2,b)
    q=find(d,'irq_motor',1,b)
    irq=find(d,'irq',1,q)
    update=find(d,'hall',3)
    br=find(d,'brake',1)
    stop=find(d,'s_stop_req',1)
    reset=find(r,'mrst',0,1000000)
    if find(d,'period_evt',1,b)-b!=100000000 or find(d,'period_evt',1,a)!=b:
        raise ValueError('Unexpected PWM event')
    sections=[
      panel(1,d,'从 ICB 提交到电机域接收','第 2 笔配置冻结。请求经两级同步到达电机域，busy 会一直保持到完整应答返回。',a,80000,320000,
            'b m accept_seq cfg_busy s_cfg_valid req_q req_sync m_cfg_valid rate_q applied_seq'),
      panel(2,d,'帧边界应用与应答返回',f'从总线提交到 K 生效用了 {(b-a)/1e6:.6f} µs，APPLIED 晚 {(c-b)/1000:.3f} ns 更新。电机 IRQ 到总线 IRQ 相隔 {(irq-q)/1000:.3f} ns。',b,75000,475000,
            'b rate_q period_evt m_cfg_done irq_motor irq ack_q ack_sync s_cfg_done cfg_busy applied_seq'),
      panel(3,d,'Hall 连续跳变与测速','先确认 011，再确认 010。第二次跳变读出 120 tick，即 1.2 µs。相位授权撤销，等待新的 SET_PHASE。',update,160000,1540000,
            'hall seq phase_valid_q hi lo ticks pending_q irq_motor irq'),
      panel(4,d,'停钟时的 Break','外部高脉冲持续 3 ns。电机时钟暂停期间两组输出归零，时钟恢复后故障原因和中断先后可见。',br,55000,370000,
            'm brake hi lo running fault_q pending_q irq_motor irq'),
      panel(5,d,'STOP 独立握手','源端维持停止请求直到目标确认、在途事务收尾，随后双方回零。',stop,220000,2140000,
            's_stop_req m_stop_req m_stop_ack s_stop_ack cfg_busy stopping flags'),
      panel(6,r,'电机端复位与重连','电机时钟已暂停。两端复位异步拉低，各自在本域恢复。总线等待两端都就绪后才允许下一笔操作。',reset,400000,1500000,
            'b men mrst rst_b_n rst_m_n link_up accept_seq cfg_busy s_stop_req irq hi lo')]
    nav=''.join(f'<a href="#p{i}">{name}</a>' for i,name in enumerate(['提交','帧边界','Hall','Break','STOP','复位'],1))
    page="""<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>BLDC 双时钟波形</title><style>
*{box-sizing:border-box}body{background:#eff3f6;color:#152a40;font:16px/1.65 system-ui,"Microsoft YaHei";margin:0}
main,nav{max-width:1140px;padding:0 18px;margin:auto}header{background:#122237;color:#f4f9ff;padding:36px 0 28px}
h1,h2,p{margin:6px 0 12px}h1{font-size:clamp(24px,4vw,36px)}h2{font-size:22px}small{font:bold 13px/1.5 monospace;color:#05756c}header small{color:#68d8c5}
nav{position:sticky;top:0;display:flex;flex-wrap:wrap;gap:6px;background:#eff3f6;padding-block:10px}
a{background:white;border:1px solid #cad6df;color:#155579;border-radius:7px;padding:5px 12px;text-decoration:none}a:hover{background:#c5f2e7}
section{scroll-margin-top:100px;background:white;border:1px solid #dbe3eb;margin:12px 0 24px;padding:20px;border-radius:12px}
section div{background:#101e30;overflow:auto;border-radius:8px;padding:8px}
svg{display:block;min-width:850px;width:100%;fill:#deebf6;font:13px Consolas,monospace}
</style><header><main><small>BLDC　/　STAGE 05　·　18 MHz + 100 MHz</small><h1>从配置提交到中断返回</h1>
由 Icarus 的两份 VCD 直接生成，时钟初相偏移 1.7 ns。红色虚线为每一段的时间零点。数值对应本次仿真。</main></header>
<nav>"""+nav+"</nav><main>"+''.join(sections)+"</main></html>"
    (root/'waves.html').write_text(page,encoding='utf-8')
    print(f'PASS wave windows=6; accepted={a} applied={b} visible={c} ps; IRQ delay={irq-q} ps')
if __name__=='__main__':
    main()

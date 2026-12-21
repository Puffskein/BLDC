#!/usr/bin/env python3
"""Build the local standalone viewer from both archived Icarus waveform windows."""
from pathlib import Path
import json, bisect, hashlib
root=Path(__file__).resolve().parents[1]/'verification/pll_pwm'
def waves(model):
    events={}
    names={}
    start=None;loss=None
    vcd=root/model/'pll_pwm.vcd'
    for l in vcd.read_text().splitlines():
        if l.startswith('$var '):
            _,_,width,code,name,*_=l.split()
            names[code]=name
            events[name]=[]
        elif l.startswith('#'):t=int(l[1:])
        elif l.startswith(('0','1','b')):
            if l.startswith('b'):s,c=l[1:].split()
            else:s,c=l[0],l[1:]
            if 'x' in s:continue
            name=names[c]
            val=int(s,2)
            events[name].append((t,val))
            if name=='running' and val and start is None:start=t
            if name=='raw_lock' and val==0:loss=t
    def window(left,right,descr,keys,zero):
        rows=[]
        for key in keys:
            n,_,b=key.partition('.')
            v=events[n];i=bisect.bisect_right(v,(left,9))-1
            assert i>=0
            data=[]
            for t,val in v[i:]:
                if t>right:break
                if b: val=(val>>int(b))&1
                if not data or data[-1][1]!=val:data.append([max(left,t)-zero,val])
            rows.append([n+(' / '+'UVW'[int(b)] if b else ''),data])
        return [left-zero,right-zero,descr,rows]
    assert start and loss
    a=start+100000000
    fall=a+25000000
    return {'file':model+'/pll_pwm.vcd','hash':hashlib.sha256(vcd.read_bytes()).hexdigest(), 'windows':[
        window(a,a+200000000,'两帧各 100 μs。U、V、W 的比较占空比分别为 25%、50%、75%。横轴从第二帧起点计算。',
               ['hi.0','lo.0','hi.1','lo.1','hi.2','lo.2'],a),
        window(fall-50000,fall+100000,'U 相原始比较量翻转后，死区模块在下一拍采样。上管撤销到下管导通相隔 3 拍，即 30 ns。',
               ['motor','raw.0','hi.0','lo.0'],fall),
        window(a,a+200000,'50 MHz 参考周期 20 ns，18 MHz 周期约 55.556 ns，100 MHz 周期 10 ns。',
               ['refclk','sys','motor'],a),
        window(loss-(30000 if model=='fault' else 1000),loss+100000,
               ('三路时钟已暂停。LOCK 拉低 2 ns，复位立即有效。恢复时钟后等待重新锁定。' if model=='fault' else '厂商模型的时钟继续运行。仅在两次电机时钟沿间强制 LOCK 为低 2 ns。')+' 图中同时变化表示 RTL 事件顺序，不代表物理延迟。',
               ['refclk','sys','motor','raw_lock','qualified','sys_n','motor_n','trip','running','hi.0','hi.1','hi.2'],loss)
    ]}
data={m:waves(m) for m in ('vendor','fault')}

html = """<!doctype html>
<html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>PLL 与 PWM 仿真波形</title>
<style>
body{margin:0;background:#f4f7fa;color:#18374b;font:16px/1.65 system-ui,"Microsoft YaHei",sans-serif}main{max-width:1180px;margin:auto;padding:24px 3vw}h1{margin:0 0 16px;font-size:27px}header,nav{display:flex;flex-wrap:wrap;gap:8px;align-items:baseline;justify-content:space-between}button,select{font:inherit;color:inherit;background:white;border:1px solid #aec2cf;border-radius:8px;padding:6px 12px;cursor:pointer}nav{justify-content:flex-start}button.active{background:#0d615c;border-color:#0d615c;color:white}p{min-height:3em;margin-bottom:0}section{background:white;padding:8px 12px;border-radius:12px;overflow:auto}svg{width:100%;min-width:840px;display:block;touch-action:pan-y}text{font:16px ui-monospace,monospace;fill:#18374b}#time{margin:8px 0;color:#0d615c;font-weight:bold}a{color:#185a88}small{color:#486379}
</style>
<main><header><h1>双输出 PLL 与 PWM 仿真波形</h1>
<select id="model" aria-label="模型"><option value="vendor">Gowin PLLA</option><option value="fault">停钟与失锁注入</option></select></header>
<nav><button>三相互补</button><button>U 相死区</button><button>时钟周期</button><button>失锁关断</button></nav>
<p id="desc"></p><section><svg id="plot" aria-label="数字仿真波形"></svg></section><div id="time"></div>
<small>移动指针查看时间和电平。显示的是逻辑使能，非驱动器引脚电平。数据来自本次仿真 <a id="source">VCD</a>。</small>
</main><script>
const data=DATASET, el=id=>document.getElementById(id), svg=el('plot');
let mode=0;
function draw(){
  const info=data[el('model').value], [left,right,desc,rows]=info.windows[mode];
  el('source').href=info.file; el('source').title=info.hash;
  el('desc').textContent=desc;
  document.querySelectorAll('button').forEach((b,i)=>b.classList.toggle('active',mode===i));
  const h=rows.length*49+60, x=t=>164+(t-left)*920/(right-left), unit=mode===0?1000000:1000;
  const fmt=t=>Number((t/unit).toFixed(3))+(mode===0?' μs':' ns');
  svg.setAttribute('viewBox','0 0 1140 '+h);
  let out='';
  for(let j=0;j<=8;j++){
    const t=left+j*(right-left)/8;
    out+='<path stroke="#d7e1e7" d="M'+x(t)+' 16 V'+(h-40)+'"/><text x="'+x(t)+'" y="'+(h-11)+'" text-anchor="middle">'+fmt(t)+'</text>';
  }
  rows.forEach(([name,steps],i)=>{
    const y=42+i*49, color=name.startsWith('lo')?'#7557ad':name==='raw_lock'||name==='trip'?'#bd4835':name.startsWith('hi')?'#006e60':'#12669b';
    let d='M164 '+(y-23*steps[0][1]);
    for(const [t,v] of steps.slice(1))d+=' H'+x(t)+' V'+(y-v*23);
    out+='<text x="10" y="'+(y-5)+'">'+name+'</text><text id="r'+i+'" x="136" y="'+(y-5)+'"></text><path stroke="'+color+'" fill="none" stroke-width="2.5" d="'+d+' H1084"/>';
  });
  svg.innerHTML=out+'<path id="cursor" d="M0 10 V'+(h-39)+'" stroke="#d99111" stroke-width="2"/>';
  function cursor(t){
    el('cursor').setAttribute('transform','translate('+x(t)+' 0)');
    el('time').textContent='相对时间  '+fmt(t);
    rows.forEach(([name,steps],i)=>{let val=steps[0][1];for(const [a,v] of steps)if(a<=t)val=v;el('r'+i).textContent=val});
  }
  svg.onpointermove=e=>{const b=svg.getBoundingClientRect();cursor(Math.max(left,Math.min(right,left+((e.clientX-b.left)*1140/b.width-164)*(right-left)/920)))};
  cursor([0,20000,0,1000][mode]);
}
el('model').onchange=draw;
document.querySelectorAll('button').forEach((b,i)=>b.onclick=()=>{mode=i;draw()});draw();
</script></html>"""
(root/'waves.html').write_text(html.replace('DATASET',json.dumps(data,ensure_ascii=False)),encoding='utf-8')
for m,d in data.items():print(m,'deadtime',d['windows'][1][-1][2:],'fault',d['windows'][3][-1][3])

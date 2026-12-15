"""Build GTKWave and offline teaching views from the actual Icarus VCDs."""
from pathlib import Path
from math import log2
import json
import csv

HERE=Path(__file__).resolve().parent
HEX=set(('cmd_addr cmd_wdata cmd_wmask rsp_addr rsp_rdata timing hall_cfg hall_mask flags '
         'status offset write_data read_data cause snap0 snap1 read_snap0 read_snap1 '
         'pending irq_enable clear_mask irq_clear mcause mepc snapshot_pending faults valid_mask').split())
BINARY=set('hall hall_pin hall_raw hall_sync hall_state outputs hi lo'.split())


class Trace:
    """Only scalar and binary vectors from the four single-scope benches, 1 ps."""
    def __init__(self,path):
        self.file=path.name
        self.scope={}
        self.width={}
        self.changes={}
        t=0
        scope=[]
        ids={}
        content=path.read_text(encoding='ascii')
        if '1ps' not in ''.join(content.split('$enddefinitions')[0].split()):
            raise ValueError('These testbenches use 1 ps resolution.')
        for line in content.splitlines():
            s=line.strip()
            if s.startswith('$scope '):
                scope.append(s.split()[2])
            elif s.startswith('$upscope'):
                scope.pop()
            elif s.startswith('$var '):
                _,_,width,key,name,*rest=s.split()
                self.scope[name]='.'.join([*scope,name])+(''.join(rest[:-1]) if int(width)>1 else '')
                self.width[name]=int(width)
                self.changes[name]=[]
                ids.setdefault(key,[]).append(name)
            elif s.startswith('#'):
                t=int(s[1:])
            elif s and s[0] in 'b01xz' and ids:
                if s[0]=='b':
                    value,key=s[1:].split()
                else:
                    key,value=s[1:],s[0]
                v=value.upper() if set(value)-{'0','1'} else int(value,2)
                for name in ids[key]:
                    # A zero-delay combinational reevaluation can re-emit
                    # the same value in VCD. Do not draw it as a new edge.
                    seq=self.changes[name]
                    if seq and seq[-1][0]==t:
                        seq.pop()
                    if not seq or seq[-1][1]!=v:
                        seq.append([t,v])
        self.end=t

    def when(self,name,val=1,number=1):
        return [t for t,v in self.changes[name] if v==val][number-1]

    def val(self,name,t):
        xs=self.changes[name]
        return next((v for tm,v in reversed(xs) if tm<=t),'X')

    def labels(self,n):
        w=self.width[n]
        radix=2 if w==1 or n in BINARY else 16 if n in HEX else 10
        return radix,w

    def save(self,out,key,signals,lo,hi,marks):
        # GTKWave's default base is 2, with 200 px per major division.
        # A viewport that would extend past EOF opens at time 0 in GTKWave 3.
        zoom=-log2((hi-lo)/(3.92 if hi==self.end else 3.6))
        times=[str(t) for t,_ in marks]
        lines=['[*] GTKWave Analyzer','[dumpfile] "'+self.file+'"',
               '[timestart] '+str(lo),'[size] 1350 800','[pos] -1 -1',
               '*'+f'{zoom:.6f} -1 '+' '.join(times+['-1']*(26-len(times))),
               '[sst_width] 185','[signals_width] 310','[sst_expanded] 0']
        for j,(t,tag) in enumerate(marks):
            lines.append('[markername] '+chr(65+j)+tag)
        for name in signals:
            radix,w=self.labels(name)
            lines.extend([{2:'@28',16:'@22',10:'@24'}[radix],self.scope[name]])
        lines.extend(['[pattern_trace] 1','[pattern_trace] 0'])
        (out/(key+'.gtkw')).write_text('\n'.join(lines)+'\n',encoding='ascii')
        cmd='@echo off\r\ncd /d "%~dp0"\r\nwhere gtkwave.exe >nul 2>&1\r\nif errorlevel 1 set "PATH=C:\\iverilog\\bin;%PATH%"\r\ngtkwave.exe "'+self.file+'" "'+key+'.gtkw"\r\nif errorlevel 1 pause\r\n'
        (out/(key+'.cmd')).write_bytes(cmd.encode('ascii'))


def make_views(out,cases,gap,filter_n):
    views=[]
    data={}
    labels={}
    def add(key,title,desc,names,lo,hi,marks):
        names=names.split()
        lo=max(0,int(lo))
        hi=min(tr.end,int(hi))
        assert 0<=lo<hi and all(lo<=t<=hi for t,_ in marks),(key,lo,hi,marks)
        tr.save(out,key,names,lo,hi,marks)
        for n in names:
            data[case][n]=tr.changes[n]
            labels[case][n]=tr.labels(n)
        views.append(dict(id=key,case=case,title=title,desc=desc,names=names,
                          start=lo,end=hi,marks=marks,limit=tr.end))
    for case in cases:
        tr=Trace(out/(case+'.vcd'))
        data[case]={}
        labels[case]={}
        get=tr.when
        if case=='config':
            add('01_config','配置提交与拒绝',
                'A 组生效后，影子 ARR 改为 1999，活动值先保持 999。第二次提交后活动 U/V/W 一起变为 400/800/1200。第三次 U=2001 越界，结果码为 1，生效序号停在 2。',
                'stage shadow_arr active_arr shadow_u active_u active_v active_w active_filter commit apply cfg_done accept_seq done_seq applied_seq cfg_result icb_err run',
                get('shadow_arr',999)-650000,tr.end,
                [(get('active_arr',999),'A_OK'),(get('shadow_arr',1999),'SHADOW'),
                 (get('active_arr',1999),'B_OK'),(get('cfg_result',1),'REJECT')])
        if case=='cpu':
            # Tag acknowledged reads with their captured address. VCD values
            # at the active edge are post-NBA, so sample handshake inputs 1 ps before.
            with (out/'icb.csv').open('w',encoding='ascii',newline='') as f:
                writer=csv.writer(f)
                writer.writerow(['time_us','phase','rw','addr_hex','data_hex','error'])
                for t,v in tr.changes['clk_bus']:
                    if v!=1: continue
                    for prefix in ['rsp','cmd']:
                        if tr.val(prefix+'_fire',t-1)!=1: continue
                        rw=tr.val(prefix+'_read',t-1)
                        addr=tr.val(prefix+'_addr',t-1)
                        dataword=tr.val('cmd_wdata' if prefix=='cmd' else 'rsp_rdata',t-1)
                        hasdata=(prefix=='cmd')!=bool(rw)
                        writer.writerow([f'{t/1e6:.6f}',prefix,'read' if rw else 'write',
                                         f'0x{addr:08X}',f'0x{dataword:08X}' if hasdata else '',
                                         tr.val('rsp_err',t-1) if prefix=='rsp' else ''])
            add('02_icb','ICB 写入与跨域生效',
                '在 clk_bus 上升沿，cmd_valid 与 cmd_ready 同为 1 才接收请求。0x10040024 写 0x007E0004，0x10040028 写 1。检查 cfg_apply 后 active_arr=9999、filter_ticks=4，最后 applied_seq=1。独立于第 01 项的固件。',
                'clk_bus cmd_valid cmd_ready cmd_read cmd_addr cmd_wdata cmd_wmask rsp_valid rsp_ready rsp_err timing hall_cfg cfg_commit cfg_busy cfg_apply active_arr filter_ticks applied_seq',
                get('timing',0x270f0000)-260000,get('applied_seq')+470000,
                [(get('timing',0x270f0000),'TIMING'),(get('hall_cfg',0x7e0004),'HALL_CFG'),
                 (get('cfg_busy'),'COMMIT'),(get('active_arr',9999),'APPLY')])
            # First useful speed sample = third snapshot including boot.
            t0=get('snap_req',1,3)
            t1=get('read_speed',1)
            ticks=tr.val('read_ticks',t1)
            word=tr.val('read_snap0',t1)
            add('03_read','CPU 读取状态快照',
                f'第 2 次 Hall 中断。先写 0x10040034，再等快照完成并确认有效。四次读回依次为 0x{word:08X}、2、{ticks}、1。已读结果和缓存相同。连续两次结果相同不一定有跳变，须同时检查应答握手。',
                'clk_bus snap_req snap_busy m_snap_valid m_snap_done snap_done snap_ok flags rsp_fire rsp_read rsp_addr rsp_rdata snap0 read_snap0 read_snap1 read_ticks read_speed',
                t0-230000,t1+380000,
                [(t0,'REQ'),(get('snap_ok',1,3),'VALID'),(get('read_snap0',word),'SNAP0'),(t1,'SPEED')])
            add('04_hall_irq','Hall 通知与中断清除',
                'Hall 011 → 010，pending=2。CPU 以原因 0x8000000B 进入中断，领取 40，读状态，清除 2，外设 IRQ 降低后完成 40。mret 后第一条提交的指令地址与保存的 PC 一致才会出现 resume。',
                'hall_pin hall hall_seq hall_evt period_ticks speed_ok pending irq_motor irq_bus plic_ext_irq trap cause claim_id snap_req snap_done clear_mask irq_clear complete_id mret resume',
                get('hall_pin',2)-560000,get('resume',1,2)+380000,
                [(get('hall_pin',2),'HALL'),(get('trap',1,2),'TRAP'),(get('claim_id',40,2),'CLAIM'),
                 (get('clear_mask',2,3),'CLEAR'),(get('complete_id',40,2),'COMPLETE'),(get('resume',1,2),'RESUME')])
        if case=='events':
            period=get('period_event')
            br=get('break_pin')
            add('05_irq','周期与刹车中断全流程',
                '向空闲定时器输出注入 1 拍事件，再在外部 Break 输入施加 3 ns 脉冲。两次领取值均为 40，外设原因分别为 1 和 4。清源、完成、mret 后 resume 必须拉高。Break 故障锁存继续保持。',
                'period_event break_pin break_latched pending irq_motor irq_bus plic_pending40 plic_irq trap mcause claim_id snapshot_pending clear_mask clear_done complete_id mret resume outputs',
                period-600000,tr.end,[(period,'PERIOD'),(get('resume'),'RET1'),(br,'BREAK'),(get('resume',1,2),'RET2')])
            add('06_break','3 ns 刹车脉冲局部放大',
                'Break 在两个 100 MHz 时钟沿之间出现，3 ns 后恢复。检查 break_latched 仍为 1，随后 pending=4。这里验证数字逻辑捕获，不代表实物最短脉宽。',
                'break_pin break_latched faults pending irq_motor irq_bus plic_pending40 plic_irq outputs',
                br-10000,br+300000,[(br,'BREAK'),(get('pending',4),'PENDING'),(get('irq_bus',1,2),'IRQ')])
        if case=='hall':
            add('07_filter','Hall 同步与毛刺过滤',
                f'合法码掩码 0x7E，要求连续稳定 {filter_n} 拍。输入一段 {filter_n-1} 拍的 111 毛刺，观察同步后的变化。确认码维持 001，序号保持 1，没有新增 hall_evt。',
                'clk_motor rst_motor_n cfg_apply filter_ticks valid_mask hall_raw hall_sync stable_count hall_state sample_valid code_valid hall_seq hall_evt hall_invalid',
                0,get('stage',1)+(2*filter_n+5)*10000,
                [(get('cfg_apply'),'CONFIG'),(get('hall_state',1),'SAMPLE'),(get('hall_raw',7),'GLITCH')])
            add('08_speed','六步相位与两档测速',
                f'001 → 011 → 010 → 110 → 100 → 101 → 001。首跳只记起点，第二跳的下一拍才有有效间隔。每拍 10 ns，读数应为 {gap} → {2*gap} → {gap}。间隔翻倍，对应转速减半。',
                'stage gap_ticks hall_raw hall_sync hall_state code_valid hall_evt hall_seq period_ticks speed_valid speed_timeout',
                get('stage',2)-120000,get('stage',3)-10000,
                [(get('hall_seq',2),'EDGE1'),(get('hall_seq',3),'EDGE2'),(get('speed_valid'),'FIRST_TICKS'),
                 (get('period_ticks',2*gap),'SLOW'),(get('period_ticks',gap,2),'FAST')])
            add('09_recover','非法码、超时与重新测速',
                '稳定 000 时 code_valid 变低，hall_invalid 拉高，下一拍测速失效。恢复后，保持位置 512 拍触发仿真超时。随后两次有效跳变才会再次得到有效间隔。',
                'stage hall_raw hall_state sample_valid code_valid hall_invalid hall_evt hall_seq period_ticks speed_valid speed_timeout',
                get('stage',3)-150000,tr.end,
                [(get('hall_invalid'),'INVALID'),(get('speed_valid',1,2),'VALID'),(get('speed_timeout'),'TIMEOUT'),(get('speed_valid',1,3),'RECOVER')])
    payload=json.dumps(dict(views=views,data=data,labels=labels),ensure_ascii=False,separators=(',',':'))
    template=(HERE/'viewer.html').read_text(encoding='utf-8')
    (out/'index.html').write_text(template.replace('/*LAB_DATA*/null',payload),encoding='utf-8')
    return views

"""Standalone ring test, no device access."""
import subprocess
import os
from pathlib import Path

out = Path(__file__).resolve().parents[1]/"sim/build/history"
out.mkdir(exist_ok=True,parents=True)
env = dict(os.environ, TEMP=".", TMP=".", TMPDIR=".")
subprocess.run(["iverilog","-g2012","-I../../../rtl/bldc","-s","tb_history","-o","history.vvp",
                "../../../rtl/bldc/bldc_regs.sv","../../../sim/tb_history.sv"],
               input=b"",check=True,cwd=out,env=env)
p=subprocess.run(["vvp","-N","history.vvp"],input=b"",cwd=out,env=env,stdout=subprocess.PIPE)
log=p.stdout.decode().replace("\r\n","\n")
(out/"run.log").write_text(log,encoding="utf8")
print(log)
p.check_returncode()
assert log.count('PASS ')==4
groups=['arm stop trip crossed busy late a_hit b_hit','seq a_count a_mark b_count b_mark','sel idx read_seq']
waves=['[dumpfile] "history.vcd"']
signals={}
for line in (out/"history.vcd").read_text().splitlines():
    if '$enddefinitions' in line:break
    if '$var ' in line:
        f=line.split()
        signals[f[4]]=''.join(f[4:-1])
for n,g in enumerate(groups):
    waves.append('@28' if n==0 else '@24')
    waves.extend("tb_history."+signals[k] for k in g.split())
(out/"history.gtkw").write_text("\n".join(waves)+"\n",encoding="ascii")



#!/usr/bin/env python3
"""Check the biased-residue recurrence in isolation. This is arithmetic, not RTL."""
from pathlib import Path

def main():
    cases = 0
    for k in range(2500,5001):
        skip = 5000-k
        b = (-skip) & 0x3fff
        count = 0
        for index in range(1,10001):
            if (b & 0x2000) == 0:
                count += 1
                b = (b - skip) & 0x3fff
            else:
                b = (b + k) & 0x3fff
            if count != index*k//5000:
                raise ValueError(f'K={k} step {index} gave {count}')
        if count!=2*k or b!=(-skip & 0x3fff):
            raise ValueError(f'frame mismatch K={k}')
        cases+=1
    output = Path(__file__).resolve().parents[1]/'verification'/'math.log'
    output.parent.mkdir(parents=True,exist_ok=True)
    msg = f'PASS arithmetic: {cases} K values x 10000 clocks, 14-bit wrap, steps=floor(i*K/5000)'
    output.write_text(msg+'\n',encoding='utf-8')
    print(msg)
if __name__=='__main__':
    main()

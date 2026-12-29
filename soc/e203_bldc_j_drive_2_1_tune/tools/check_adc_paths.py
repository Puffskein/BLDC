"""Read the actual timing paths for the three ADC CDC signals, drive permit and ADC pins."""
from check_pnr import BASE, PNR, tables, require
from pathlib import Path
import html
import re

def main():
    report = (PNR / (BASE + '_tr_content.html')).read_text(encoding='utf8')
    for mode in ['Setup', 'Hold']:
        part = report.split('name="' + mode + '_Analysis_Exceptions"')[1].split('name=')[0]
        found = set()
        pads = set()
        for block in part.split('Timing Path Constraint[')[1:]:
            title = html.unescape(block.split('</h4>')[0])
            if 'adc_' not in title and 'u_drive_sync' not in title:
                continue
            t = list(tables(block))
            column = lambda key: [row[1] for row in t if row[0] == key and len(row) > 1]
            slack = [float(x) for x in column('Slack')]
            require(slack and min(slack) >= 0, mode + ' missing or failing ' + title)
            dest = re.search(r'(u_adc_sync/u_(?:evt|beat|fault)|u_drive_sync)/meta_q', title)
            if dest:
                name = dest.group(1)
                src, dst = ('sys20', 'motor100') if name.endswith('u_beat') else ('motor100', 'sys20')
                for key, expected in [('To', name + '/meta_q'), ('Launch Clk', src + ':[R]'), ('Latch Clk', dst + ':[R]')]:
                    values = column(key)
                    require(len(values)==len(slack) and all(expected in v for v in values), 'Review ' + key + ' of ' + name + ' ' + str(values[:2]))
                print(mode, name, src, '->', dst, 'min', min(slack), 'ns')
                require(name not in found, 'duplicate '+name)
                found.add(name)
            else:
                field = 'From' if 'adc_din_i' in title else 'To'
                values = column(field)
                group = {re.sub(r'\[(\d+)\]', r'_\1', v.rsplit('/',1)[-1]) for v in values}
                print(mode, field, sorted(group), 'min', min(slack), 'ns')
                pads.update(group)
        require(found == {'u_adc_sync/u_evt','u_adc_sync/u_fault','u_adc_sync/u_beat','u_drive_sync'}, 'CDC groups ' + str(found))
        require(pads == {'adc_din_i_0_ibuf','adc_din_i_1_ibuf','adc_din_i_2_ibuf','adc_nsel_o_obuf','adc_sck_o_obuf'}, 'pad group ' + str(pads))
    print('PASS: four synchronization inputs and five ADC pins in Setup and Hold exceptions')
if __name__ == '__main__':
    main()


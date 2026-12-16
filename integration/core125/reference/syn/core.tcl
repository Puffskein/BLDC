# Standalone motor endpoint, no I/O placement or bitstream.
open_project core.gprj
set_option -top_module bldc_core
set_option -verilog_std sysv2017
set_option -frequency 100
set_option -output_base_name core
run syn
exit

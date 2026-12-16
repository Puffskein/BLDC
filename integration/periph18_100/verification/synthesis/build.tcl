open_project periph.gprj
set_option -top_module bldc_icb
set_option -verilog_std sysv2017
set_option -output_base_name periph
run syn
exit

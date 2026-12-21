open_project pwm_25k.gprj
set_option -top_module bldc_pwm_25k_timing_top
set_option -verilog_std sysv2017
set_option -frequency 100
set_option -output_base_name pwm_25k
set_option -use_cpu_as_gpio 1
set_option -timing_driven 1
set_option -correct_hold_violation 0
set_option -gen_text_timing_rpt 1
set_option -gen_sdf 1
run all

# Standalone clock intent; NOT a complete board/PLL or post-route constraint set.
# Gowin run syn uses set_option -frequency 100, NOT this implementation SDC.
create_clock -name clk_motor -period 10.000 [get_ports {clk_motor_i}]
# Top-level payload/control ports stand for internal same-domain core registers.
# Real source/destination flops and input/output budgets require integration.

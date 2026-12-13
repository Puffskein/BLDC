# Characterization fixture: hypothetical external 100 MHz clock, NOT board PLL.
create_clock -name clk_motor -period 10.000 [get_ports {clk_motor_i}]
set_clock_uncertainty -setup 0.200 -from [get_clocks {clk_motor}]
set_clock_uncertainty -hold 0.100 -from [get_clocks {clk_motor}]
set_input_delay -clock clk_motor -max 2.000 [get_ports {shift_i serial_i}]
set_input_delay -clock clk_motor -min 0.200 [get_ports {shift_i serial_i}]
set_output_delay -clock clk_motor -max 2.000 [get_ports {observe_o}]
set_output_delay -clock clk_motor -min 0.200 [get_ports {observe_o}]
# ONLY external asynchronous reset is excepted. This run does not certify
# reset recovery/removal or the production reset synchronizer integration.
set_false_path -from [get_ports {rst_motor_ni}]

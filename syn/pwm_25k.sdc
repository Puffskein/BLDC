# Timing fixture only. Clocks share the board reference. No blanket clock cuts.
create_clock -name ref50 -period 20.000 [get_ports {clk50_i}]
create_generated_clock -name sys18 -source [get_ports {clk50_i}] -multiply_by 9 -divide_by 25 [get_pins {dut/u_clk/pll/CLKOUT0}]
create_generated_clock -name motor100 -source [get_ports {clk50_i}] -multiply_by 2 -divide_by 1 [get_pins {dut/u_clk/pll/CLKOUT1}]
set_clock_uncertainty -setup 0.200 -from [get_clocks {motor100}]
set_clock_uncertainty -hold 0.100 -from [get_clocks {motor100}]
set_input_delay -clock motor100 -max 2.000 [get_ports {shift_i serial_i}]
set_input_delay -clock motor100 -min 0.200 [get_ports {shift_i serial_i}]
set_output_delay -clock motor100 -max 2.000 [get_ports {observe_o}]
set_output_delay -clock motor100 -min 0.200 [get_ports {observe_o}]
# The RTC divider is only observed at an output pad in this fixture.
set_output_delay -clock sys18 -max 2.000 [get_ports {rtc_o}]
set_output_delay -clock sys18 -min 0.200 [get_ports {rtc_o}]
set_false_path -from [get_ports {reset_btn}]

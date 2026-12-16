create_clock -name clk50 -period 20.000 [get_ports {clk50}]
create_generated_clock -name sys18 -source [get_ports {clk50}] -multiply_by 9 -divide_by 25 [get_pins {u_soc/clk_unit/pll/CLKOUT0}]
create_generated_clock -name motor100 -source [get_ports {clk50}] -multiply_by 2 [get_pins {u_soc/clk_unit/pll/CLKOUT1}]
# Use the surviving SoC clock net; synthesis renames the divider register.
create_generated_clock -name rtc35k -source [get_pins {u_soc/clk_unit/pll/CLKOUT0}] -divide_by 512 [get_nets {u_soc/lfextclk}]

# Reset and UART RX are asynchronous external inputs. Internal
# synchronization stages and ALL system/RTC paths remain timed.
set_false_path -from [get_ports {reset_btn uart_rx}]
# Asynchronous UART TX does not connect to a synchronous external receiver.
set_false_path -to [get_ports {uart_tx}]

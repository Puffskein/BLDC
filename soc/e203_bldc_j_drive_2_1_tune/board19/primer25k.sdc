create_clock -name clk50 -period 20.000 [get_ports {clk50}]
create_generated_clock -name sys20 -source [get_ports {clk50}] -multiply_by 2 -divide_by 5 [get_pins {u_soc/clk_unit/pll/CLKOUT0}]
create_generated_clock -name motor100 -source [get_ports {clk50}] -multiply_by 2 [get_pins {u_soc/clk_unit/pll/CLKOUT1}]
# Use the surviving SoC clock net; synthesis renames the divider register.
create_generated_clock -name rtc39k -source [get_pins {u_soc/clk_unit/pll/CLKOUT0}] -divide_by 512 [get_nets {u_soc/lfextclk}]

# S2 is an asynchronous trip. Do not hide its fanout or the internal
# release/recovery paths with a broad exception. Pad latency needs separate review.
# Reset and UART RX are asynchronous external inputs. Internal
# synchronization stages and ALL system/RTC paths remain timed.
set_false_path -from [get_ports {reset_btn uart_rx}]
# Asynchronous UART TX does not connect to a synchronous external receiver.
set_false_path -to [get_ports {uart_tx}]

# BEGIN BLDC CDC
# Timing4 budgets for profile board19. Units ns. Pre-route budgets, NOT timing sign-off.
# Verify the matched pins and coverage against the new netlist after every build.
# Only the remote clock to first-stage D. Leave meta_q -> sync_q fully timed.
set_max_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cfg/u_req_sync/meta_q_s*/D}] 10.000
set_min_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cfg/u_req_sync/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cmd/u_req_sync/meta_q_s*/D}] 10.000
set_min_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cmd/u_req_sync/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_snap/u_req_sync/meta_q_s*/D}] 10.000
set_min_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_snap/u_req_sync/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_stop_req/meta_q_s*/D}] 10.000
set_min_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_stop_req/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_bus_up/meta_q_s*/D}] 10.000
set_min_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_bus_up/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cfg/u_ack_sync/meta_q_s*/D}] 50.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cfg/u_ack_sync/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cmd/u_ack_sync/meta_q_s*/D}] 50.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cmd/u_ack_sync/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_snap/u_ack_sync/meta_q_s*/D}] 50.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_snap/u_ack_sync/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_stop_ack/meta_q_s*/D}] 50.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_stop_ack/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_motor_up/meta_q_s*/D}] 50.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_motor_up/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_irq_cdc/meta_q_s*/D}] 50.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_irq_cdc/meta_q_s*/D}] 0.000
# GPIO diagnostics only. Verify these first-stage D pins after fitting.
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_8_s0/D}] 10.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_8_s0/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_9_s0/D}] 10.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_9_s0/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_10_s0/D}] 10.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_10_s0/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_11_s0/D}] 10.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_11_s0/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_12_s0/D}] 10.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_12_s0/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_13_s0/D}] 10.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_sirv_gpio_top/u_sirv_gpio/T_3256_13_s0/D}] 0.000
# Held Q to capture D only. No PWM logic or reset/Break pins are excepted.
# cfg
set_max_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_regs/cfg_data_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cfg/*data_q_*_s*/D}] 10.000
set_min_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_regs/cfg_data_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cfg/*data_q_*_s*/D}] 0.000
# cmd
set_max_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_regs/cmd_arg_o_*_s*/Q u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_regs/cmd_opcode_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cmd/*data_q_*_s*/D}] 10.000
set_min_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_regs/cmd_arg_o_*_s*/Q u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_regs/cmd_opcode_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cmd/*data_q_*_s*/D}] 0.000
# cfg_result
set_max_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_core/cfg_result_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cfg/s_result_o_*_s*/D}] 50.000
set_min_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_core/cfg_result_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cfg/s_result_o_*_s*/D}] 0.000
# cmd_result
set_max_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_core/cmd_result_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cmd/s_result_o_*_s*/D}] 50.000
set_min_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_core/cmd_result_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_cmd/s_result_o_*_s*/D}] 0.000
# snapshot
set_max_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_core/snap_data_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_snap/s_result_o_*_s*/D}] 50.000
set_min_delay -from [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_core/snap_data_o_*_s*/Q}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_cdc/u_snap/s_result_o_*_s*/D}] 0.000
# Physical Hall pads are not driven by sys20. Keep external S2 and reset checks.
# END BLDC CDC
# ADC diagnostic port-to-register and register-to-port ROUTING budgets.
# No new fabric clock. Never false-path these nets. These limits account
# for internal timing only, not propagation through external electronics.
# Check all 5 port matches in post-route STA and the round-trip on hardware.
set_max_delay -from [get_ports {adc_din_i*}] -to [get_clocks {sys20}] 30.000
set_min_delay -from [get_ports {adc_din_i*}] -to [get_clocks {sys20}] 0.000
set_max_delay -from [get_clocks {sys20}] -to [get_ports {adc_nsel_o adc_sck_o}] 30.000
set_min_delay -from [get_clocks {sys20}] -to [get_ports {adc_nsel_o adc_sck_o}] 0.000
# ADC pretrigger, phase fault and conversion-complete toggles. Only first stages.
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_adc_sync/u_evt/meta_q_s*/D}] 10.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_adc_sync/u_evt/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_adc_sync/u_fault/meta_q_s*/D}] 10.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_adc_sync/u_fault/meta_q_s*/D}] 0.000
set_max_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_adc_sync/u_beat/meta_q_s*/D}] 10.000
set_min_delay -from [get_clocks {sys20}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_adc_sync/u_beat/meta_q_s*/D}] 0.000
# Motor-domain drive permission readback. First synchronizer stage only.
set_max_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_drive_sync/meta_q_s*/D}] 50.000
set_min_delay -from [get_clocks {motor100}] -to [get_pins {u_soc/e203_soc_ins/u_e203_subsys_top/u_e203_subsys_main/u_e203_subsys_perips/u_bldc/u_drive_sync/meta_q_s*/D}] 0.000
# Report per-domain and cross-domain paths.
report_timing -setup -max_paths 650
report_timing -setup -from_clock [get_clocks {motor100}] -to_clock [get_clocks {motor100}] -max_paths 450
report_timing -setup -from_clock [get_clocks {sys20}] -to_clock [get_clocks {sys20}] -max_paths 5
report_timing -setup -from_clock [get_clocks {motor100}] -to_clock [get_clocks {sys20}] -max_paths 5
report_timing -recovery -max_paths 100
report_timing -removal -max_paths 100
report_timing -hold -max_paths 100
report_timing -setup -from_clock [get_clocks {sys20}] -to_clock [get_clocks {motor100}] -max_paths 50

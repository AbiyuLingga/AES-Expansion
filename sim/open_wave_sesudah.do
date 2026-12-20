# Buka waveform AES-Sesudah dengan DOM di antarmuka Questa: vsim -do sim/open_wave_sesudah.do
catch {quit -sim}
cd fpga_sesudah
if {[file exists work]} {vdel -lib work -all}
vlib work
vcom -93 aes_masked_pkg.vhd lfsr_prng.vhd dom_sbox.vhd dom_sbox_ctrl.vhd aes128_keyexp_ws.vhd tb_vectors_pkg.vhd tb_aes128_keyexp_ws.vhd
vsim -t 1ns work.tb_aes128_keyexp_ws
add wave -divider "Control"
add wave sim:/tb_aes128_keyexp_ws/clk sim:/tb_aes128_keyexp_ws/rst sim:/tb_aes128_keyexp_ws/start sim:/tb_aes128_keyexp_ws/mask_en sim:/tb_aes128_keyexp_ws/valid sim:/tb_aes128_keyexp_ws/done sim:/tb_aes128_keyexp_ws/busy
add wave -divider "Masked Round Key & Shares"
add wave -hex sim:/tb_aes128_keyexp_ws/round_index
add wave -hex sim:/tb_aes128_keyexp_ws/round_key
add wave -hex sim:/tb_aes128_keyexp_ws/share0_out
add wave -hex sim:/tb_aes128_keyexp_ws/share1_out
add wave -divider "DOM Masked S-Box Shares"
add wave sim:/tb_aes128_keyexp_ws/dut/state
add wave -hex sim:/tb_aes128_keyexp_ws/dut/sb_x0
add wave -hex sim:/tb_aes128_keyexp_ws/dut/sb_x1
add wave -hex sim:/tb_aes128_keyexp_ws/dut/sb_y0
add wave -hex sim:/tb_aes128_keyexp_ws/dut/sb_y1
run -all
wave zoom full

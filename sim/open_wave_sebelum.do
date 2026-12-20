# Buka waveform AES-Sebelum di antarmuka Questa: vsim -do sim/open_wave_sebelum.do
catch {quit -sim}
cd fpga_sebelum
if {[file exists work]} {vdel -lib work -all}
vlib work
vcom -93 aes128_keyexp_pkg.vhd aes128_keyexp.vhd tb_vectors_pkg.vhd tb_aes128_keyexp.vhd
vsim -t 1ns work.tb_aes128_keyexp
add wave -divider "Control"
add wave sim:/tb_aes128_keyexp/clk sim:/tb_aes128_keyexp/rst sim:/tb_aes128_keyexp/start sim:/tb_aes128_keyexp/valid sim:/tb_aes128_keyexp/done sim:/tb_aes128_keyexp/busy
add wave -divider "Unmasked Datapath"
add wave sim:/tb_aes128_keyexp/dut/state
add wave -hex sim:/tb_aes128_keyexp/round_index
add wave -hex sim:/tb_aes128_keyexp/key_in
add wave -hex sim:/tb_aes128_keyexp/round_key
add wave -hex sim:/tb_aes128_keyexp/dut/sbox_reg
run -all
wave zoom full

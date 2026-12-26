# The template defines the reference, system, audio and HDMI clocks.
# DAFB uses a separate, reconfigurable PLL and the second VRAM port.
set_clock_groups -asynchronous -group [get_clocks {sys_top|emu|pllv|*|divclk}]
set_false_path -to [get_keepers {*fb_base_meta* *stride_meta* *mode_meta*}]
set_false_path -to [get_keepers {*vidrst_meta* *vbl_meta* *mon_meta*}]

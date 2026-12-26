// Functional PLL substitutes. The raster test measures output in dot clocks.
// Fitter reports and TimeQuest cover physical clock placement and speed.
module pll(input refclk, rst, output outclk_0, outclk_1, locked);
    assign outclk_0 = refclk;
    assign outclk_1 = 0;
    assign locked = 1;
endmodule
module pll_video(input refclk, rst, input [63:0] reconfig_to_pll,
                 output [63:0] reconfig_from_pll, output outclk_0, locked);
    assign outclk_0 = refclk;
    assign locked = 1;
    assign reconfig_from_pll = 0;
endmodule
module pll_cfg_hdmi(input mgmt_clk, mgmt_reset, mgmt_write, input [5:0] mgmt_address,
    input [31:0] mgmt_writedata, input [63:0] reconfig_from_pll,
    output [63:0] reconfig_to_pll, output mgmt_waitrequest);
    assign reconfig_to_pll = 0;
    assign mgmt_waitrequest = 0;
endmodule
module boot(
    input clk, reset, fp, uio, strobe,
    input [15:0] word,
    output waiting, loaded, running, overlay, de, vs, pixel, fault,
    output [1:0] cfg,
    output reg [31:0] counter = 0,
    input busy, ready,
    input [63:0] dout,
    output [63:0] din,
    output [7:0] be, count,
    output [28:0] addr,
    output rd, wr
);
    wire [45:0] hb;
    assign hb[35:33] = {fp,uio,strobe};
    assign hb[31:16] = word;
    assign waiting = hb[37];
    emu dut(
        .CLK_50M(clk), .CLK_AUDIO(clk), .RESET(reset), .HPS_BUS(hb),
        .UART_RXD(1'b1), .UART_CTS(1'b1), .USER_IN('1), .OSD_STATUS(1'b0),
        .DDRAM_BUSY(busy), .DDRAM_DOUT(dout), .DDRAM_DOUT_READY(ready),
        .DDRAM_DIN(din), .DDRAM_BE(be), .DDRAM_BURSTCNT(count),
        .DDRAM_ADDR(addr), .DDRAM_RD(rd), .DDRAM_WE(wr),
        .CE_PIXEL(pixel), .VGA_VS(vs), .VGA_DE(de),
        .HDMI_WIDTH(12'd1280), .HDMI_HEIGHT(12'd720)
    );
    assign fault = dut.machine.debug_fault | dut.machine.debug_halted;
    assign running = !dut.reset;
    assign loaded = dut.rom_loaded;
    assign overlay = dut.machine.dbg_overlay;
    assign cfg = dut.ram_cfg;
    always @(posedge clk) begin
        if (dut.pixcfg_write && dut.pixcfg_address == 5)
            counter <= dut.pixcfg_data;
        if (!dut.PSRAM_CE_N || !dut.PSRAM2_CE_N || dut.PSRAM_SIO_OE || dut.PSRAM2_SIO_OE)
            $fatal(1,"PSRAM driven");
    end
endmodule

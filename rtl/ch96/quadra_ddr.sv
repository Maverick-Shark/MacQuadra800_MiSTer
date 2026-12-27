// Chameleon96 ram1, clocked in the Quadra bus domain. The HPS port takes
// 64-bit WORD addresses. See CH96.md for the required Linux reservation.
module quadra_ddr (
    input clk, cold_reset, reset,
    input req, we, rom,
    input [26:2] addr,
    input [3:0] be,
    input [31:0] wdata,
    output reg ack = 0,
    output reg [31:0] rdata,

    input wp_valid,
    input [26:2] wp_addr,
    input [3:0] wp_be,
    input [31:0] wp_data,
    output wq_room,
    output reg line_valid = 0,
    output reg [26:4] line_tag,
    output reg [127:0] line_data,
    output reg rom_valid = 0,
    output reg [19:4] rom_tag,
    output reg [127:0] rom_data,

    input download, ioctl_wr,
    input [26:0] ioctl_addr,
    input [15:0] ioctl_dout,
    output reg ioctl_wait = 0,

    input [11:0] eth_addr,
    input eth_rd, eth_we,
    input [63:0] eth_wdata,
    output reg eth_accept = 0,
    output eth_rvalid,

    input busy, ready,
    input [63:0] dout,
    output reg [28:0] ddr_addr,
    output reg [7:0] burstcnt,
    output reg [7:0] ddr_be,
    output reg [63:0] din,
    output reg rd = 0, wr = 0
);
localparam [28:0] RAM_BASE = 29'h10000000 >> 3;
localparam [28:0] ROM_BASE = 29'h18000000 >> 3;
localparam [28:0] ETH_BASE = 29'h1ff00000 >> 3;

// Preserve the machine's posted, byte-masked direct writes, including the
// consecutive halves of an unaligned store. Reserve two slots plus one for
// a push already in the pipeline. Normal bus writes use the same FIFO.
// Concurrent read and write addresses only coincide while the FIFO is
// empty, when the head is ignored. No read-during-write bypass is needed.
(* ramstyle = "MLAB, no_rw_check" *) reg [60:0] fifo [0:7];
reg [3:0] head = 0, tail = 0;
wire [3:0] used = tail - head;
assign wq_room = used <= 4'd5;
wire [26:2] q_addr;
wire [31:0] q_data;
wire [3:0] q_be;
assign {q_addr, q_data, q_be} = fifo[head[2:0]];
wire bus_write = req && !ack && we && !wp_valid && !reset;
wire push = !reset && (wp_valid || (bus_write && !rom && used < 8));

always @(posedge clk) begin
    if (push) begin
        fifo[tail[2:0]] <= wp_valid ? {wp_addr, wp_data, wp_be} : {addr, wdata, be};
        tail <= tail + 1'b1;
    end
    if (cold_reset) tail <= 0;
end

// Every read finishes before another command issues. A soft reset cancels
// the consumer but must still drain the old response, even between beats.
localparam [1:0] IDLE = 0, RAM = 1, ROM = 2, ETH = 3;
reg [1:0] reader = IDLE;
reg [1:0] word_sel;
reg second, cancelled, dirty;
reg [63:0] first;
wire [63:0] pair = {dout[31:0], dout[63:32]};
assign eth_rvalid = reader == ETH && ready && !cancelled && !reset;

reg [19:1] file_addr;
reg [15:0] file_data;
reg file_write = 0;
reg eth_turn = 0;
wire eth_req = (eth_rd || eth_we) && !eth_accept && !reset;

always @(posedge clk) begin
    ack <= bus_write && (rom || push); // djMEMC ignores writes to ROM
    eth_accept <= 0;
    if (download && ioctl_wr && ioctl_addr[26:20] == 0) begin
        file_addr <= ioctl_addr[19:1];
        file_data <= {ioctl_dout[7:0], ioctl_dout[15:8]};
        ioctl_wait <= 1;
    end

    // Hold all command fields stable while waitrequest is asserted.
    if (!busy) begin
        rd <= 0;
        wr <= 0;
        if (wr && file_write) begin
            ioctl_wait <= 0;
            file_write <= 0;
        end
    end

    if (reader != IDLE) begin
        if (push) dirty <= 1;
        if (ready) begin
            if (reader == ETH) reader <= IDLE;
            else if (!second) begin
                first <= pair;
                second <= 1;
            end else begin
                reader <= IDLE;
                if (!cancelled && !reset) begin
                    if (reader == ROM) begin
                        rom_data <= {first, pair};
                        rom_valid <= 1;
                    end else begin
                        line_data <= {first, pair};
                        line_valid <= !dirty && !push;
                    end
                    case (word_sel)
                        0: rdata <= first[63:32];
                        1: rdata <= first[31:0];
                        2: rdata <= dout[31:0];
                        3: rdata <= dout[63:32];
                    endcase
                    ack <= 1;
                end
            end
        end
    end else if (!wr && !rd && !cold_reset) begin
        burstcnt <= 1;
        ddr_be <= 8'hff;
        second <= 0;
        cancelled <= 0;
        dirty <= 0;

        if (ioctl_wait) begin
            // WIDE ioctl sends the first file byte in the low lane.
            ddr_addr <= ROM_BASE | {12'b0, file_addr[19:3]};
            din <= {4{file_data}};
            ddr_be <= file_addr[1] ? (file_addr[2] ? 8'h30 : 8'h03)
                                  : (file_addr[2] ? 8'hc0 : 8'h0c);
            wr <= 1;
            file_write <= 1;
        end else if (eth_req && (eth_turn || (used == 0 && !req))) begin
            ddr_addr <= ETH_BASE | {17'b0, eth_addr};
            din <= eth_wdata;
            wr <= eth_we;
            rd <= !eth_we;
            if (!eth_we) reader <= ETH;
            eth_accept <= 1;
            eth_turn <= 0;
        end else if (used != 0) begin
            // Transfer ownership of the head to the command registers.
            ddr_addr <= RAM_BASE | {5'b0, q_addr[26:3]};
            din <= {2{q_data}};
            ddr_be <= q_addr[2] ? {q_be, 4'b0} : {4'b0, q_be};
            wr <= 1;
            head <= head + 1'b1;
            eth_turn <= 1;
        end else if (req && !we && !ack && !reset && !wp_valid) begin
            // No outstanding writes. Return the requested longword only
            // once all four words can be published to the machine together.
            burstcnt <= 2;
            rd <= 1;
            word_sel <= addr[3:2];
            eth_turn <= 1;
            if (rom) begin
                ddr_addr <= ROM_BASE | {12'b0, addr[19:4], 1'b0};
                reader <= ROM;
                rom_valid <= 0;
                rom_tag <= addr[19:4];
            end else begin
                ddr_addr <= RAM_BASE | {5'b0, addr[26:4], 1'b0};
                reader <= RAM;
                line_valid <= 0;
                line_tag <= addr[26:4];
            end
        end
    end
    if (push) line_valid <= 0;
    if (reset) begin
        ack <= 0;
        line_valid <= 0;
        rom_valid <= 0;
        cancelled <= 1;
    end
    // The board's f2sdram_safe_terminator owns the port on a host reset.
    if (cold_reset) begin
        head <= 0;
        reader <= IDLE;
        rd <= 0;
        wr <= 0;
        file_write <= 0;
        ioctl_wait <= 0;
    end
end
endmodule

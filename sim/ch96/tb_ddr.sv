`timescale 1ns/1ps
module tb_ddr;
    bit clk, cold_reset = 1, reset = 1;
    always #5 clk = !clk;
    bit req, we, rom, wp_valid, download, ioctl_wr, eth_rd, eth_we;
    bit [26:2] addr, wp_addr;
    bit [3:0] be, wp_be;
    bit [31:0] wdata, wp_data;
    bit [26:0] ioctl_addr;
    bit [15:0] ioctl_dout;
    bit [11:0] eth_addr;
    bit [63:0] eth_wdata;
    wire ack, wq_room, line_valid, rom_valid, ioctl_wait, eth_accept, eth_rvalid;
    wire [31:0] rdata;
    wire [26:4] line_tag;
    wire [19:4] rom_tag;
    wire [127:0] line_data, rom_data;
    wire [28:0] ddr_addr;
    wire [7:0] burstcnt, ddr_be;
    wire [63:0] din;
    wire rd, wr;
    bit hold_busy;
    bit [31:0] randstate = 32'hbada5501;
    wire busy = hold_busy || randstate[3:2] != 0;
    bit ready;
    bit [63:0] dout;
    quadra_ddr dut(.*);

    // Independent sparse memory with a separate bank for each boundary.
    bit [63:0] mem[0:4095];
    bit [31:0] expected[0:511];
    function automatic integer slot(input [31:0] a);
        case (a[31:12])
            'h10000: slot = 0;
            'h11fff: slot = 512;
            'h13fff: slot = 1024;
            'h17fff: slot = 1536;
            'h18000: slot = 2048;
            'h180ff: slot = 2560;
            'h1ff00: slot = 3072;
            'h1ff07: slot = 3584;
            default: $fatal(1,"access outside test regions %h",a);
        endcase
        slot = slot + a[11:3];
    endfunction
    integer left, pos, stalls, reads, writes, cycles, i, j;
    bit stalled;
    bit [110:0] held;
    wire [110:0] cmd = {rd,wr,ddr_addr,burstcnt,ddr_be,din};
    wire [31:0] phys = {ddr_addr,3'b0};
    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (cycles > 200000) $fatal(1,"timeout");
        randstate <= {randstate[30:0],randstate[31]^randstate[21]^randstate[1]^randstate[0]};
        if (stalled && cmd !== held) $fatal(1,"command changed under waitrequest");
        stalled <= (rd || wr) && busy;
        held <= cmd;
        if (stalled) stalls <= stalls+1;
        ready <= 0;
        if (left != 0 && randstate[4]) begin
            ready <= 1;
            dout <= mem[pos];
            pos <= pos+1;
            left <= left-1;
        end
        if (dut.used > 8) $fatal(1,"FIFO overflow");
        if ((rd || wr) && !busy) begin
            if (left != 0 || (rd && wr)) $fatal(1,"overlap");
            if (rd) begin
                if (ddr_be !== 8'hff || burstcnt != (phys[31:16]=='h1ff0 ? 1:2))
                    $fatal(1,"bad read lanes or count");
                if (burstcnt==2 && phys[3]) $fatal(1,"unaligned fill");
                pos <= slot(phys);
                left <= burstcnt;
                reads <= reads+1;
            end else begin
                if (burstcnt != 1) $fatal(1,"bad write count");
                for (integer b=0;b<8;b=b+1)
                    if (ddr_be[b]) mem[slot(phys)][8*b+:8] <= din[8*b+:8];
                writes <= writes+1;
            end
        end
    end

    task automatic beat(input bit is_rom, write_en, input [26:0] a,
                        input [31:0] data, input [3:0] mask);
        begin
            req=1; rom=is_rom; addr=a>>2; we=write_en; wdata=data; be=mask;
            do @(negedge clk); while (!ack);
            if (!write_en && rdata !== data) $fatal(1,"read %h expected %h got %h",a,data,rdata);
            req=0; we=0;
            @(negedge clk);
            if (ack) $fatal(1,"ack held");
        end
    endtask
    task automatic upload(input [19:0] a,input [15:0] data);
        begin
            ioctl_wr=1; ioctl_addr=a; ioctl_dout=data;
            @(negedge clk);
            ioctl_wr=0;
            if (!ioctl_wait) $fatal(1,"no ioctl stall");
            while (ioctl_wait) @(negedge clk);
        end
    endtask
    task automatic post(input [26:0] a, input [31:0] data, input [3:0] mask);
        begin
            wp_valid=1; wp_addr=a>>2; wp_data=data; wp_be=mask;
            @(negedge clk);
            wp_valid=0;
            if (line_valid) $fatal(1,"retained stale RAM");
        end
    endtask
    task automatic mailbox(input [11:0] a, input [63:0] value);
        begin
            eth_addr=a; eth_wdata=value; eth_we=1;
            do @(negedge clk); while (!eth_accept);
            eth_we=0; eth_rd=1;
            do @(negedge clk); while (!eth_accept);
            eth_rd=0;
            do @(negedge clk); while (!eth_rvalid);
            if (dout !== value) $fatal(1,"wrong mailbox response");
            @(negedge clk);
        end
    endtask

    initial begin
        left=0; stalls=0; reads=0; writes=0; cycles=0;
        repeat(5) @(negedge clk);
        cold_reset=0; download=1;
        for (i=0;i<8;i=i+1) upload(2*i,16'h0100+16'h0202*i);
        upload('hffffe,16'hcdab);
        ioctl_addr='h100000; ioctl_wr=1;
        @(negedge clk);
        ioctl_wr=0; download=0; reset=0;
        for (i=0;i<4;i=i+1) beat(1,0,4*i,'h00010203+'h04040404*i,15);
        if (!rom_valid || rom_tag!=0 || rom_data!==128'h000102030405060708090a0b0c0d0e0f)
            $fatal(1,"ROM byte order");
        beat(1,1,'hffffc,'hffffffff,15);
        beat(1,0,'hffffc,'habcd,15);
        if (rom_tag!='hffff || writes!=9) $fatal(1,"ROM alias or write protection");
        for (i=0;i<4;i=i+1) begin
            addr = (i==0 ? 0 : (32'h1000000 << i)-4)>>2;
            beat(0,1,{addr,2'b0},32'h11223300+i,15);
        end
        for (i=0;i<4;i=i+1) begin
            addr = (i==0 ? 0 : (32'h1000000 << i)-4)>>2;
            beat(0,0,{addr,2'b0},32'h11223300+i,15);
            if (!line_valid || line_tag!==addr[26:4]) $fatal(1,"RAM tag");
        end
        // Push unaligned halves and mask combinations with the bus stalled.
        hold_busy=1;
        post(0,'haabbccdd,4'b0011);
        post(4,'heeff0000,4'b1100);
        post(8,'h12345678,15); post(12,'hdeadbeef,15);
        post(8,'h00bc00ef,5); post(12,'h12003400,10);
        post(16,123,15);
        if (wq_room) $fatal(1,"no backpressure");
        hold_busy=0;
        beat(0,0,0,'h1122ccdd,15);
        if (line_data!==128'h1122ccddeeff000012bc56ef12ad34ef) $fatal(1,"split write %h",line_data);
        // A direct write during an outstanding read poisons the retained line.
        fork
            beat(0,0,8,'h12bc56ef,15);
            begin wait(dut.second && dut.reader==1); @(negedge clk); post(8,42,15); end
        join
        if (line_valid) $fatal(1,"poisoned line published");
        beat(0,0,8,42,15);
        // Cancel between returned beats, request ROM immediately after reset.
        req=1; rom=0; addr=0;
        do @(negedge clk); while (!dut.second);
        req=0; reset=1;
        @(negedge clk); reset=0;
        beat(1,0,0,'h00010203,15);
        if (line_valid) $fatal(1,"stale reset response");

        fork
            begin
                for (j=0;j<90;j=j+1) mailbox(j[0]?4095:0,64'h987654321abcdef0+j);
            end
            begin
                for (i=0;i<1600;i=i+1) begin
                    random_store(i);
                end
                for (i=0;i<512;i=i+1) beat(0,0,2048+i*4,expected[i],15);
            end
        join
        if (mem[3072]!=64'h987654321abcdef0+88 || mem[4095]!=64'h987654321abcdef0+89)
            $fatal(1,"Ethernet map");
        $display("PASS DDR RAM/ROM/mailbox: %0d reads, %0d writes, %0d stall cycles",reads,writes,stalls);
        $finish;
    end
    task automatic random_store(input integer n);
        reg [31:0] data;
        integer k;
        reg [3:0] mask;
        begin
            k=$urandom%512; data=$urandom; mask=1+$urandom%15;
            if (n%4==0) beat(0,1,2048+4*k,data,mask);
            else begin
                while (!wq_room) @(negedge clk);
                post(2048+4*k,data,mask);
            end
            for (integer b=0;b<4;b=b+1)
                if (mask[b]) expected[k][8*b+:8]=data[8*b+:8];
            if (n%7==0) beat(0,0,2048+4*k,expected[k],15);
        end
    endtask
endmodule

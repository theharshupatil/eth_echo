`timescale 1ns/1ps
`default_nettype none
// =============================================================================
// eth_echo.v  -  Ethernet smoke test: UDP beacon + UDP echo + ARP reply (200 MHz)
//
// TX: every BEACON_CYCLES, a UDP broadcast to 255.255.255.255:UDP_PORT
//     with the text  "KC705 #XXXXXXXX\r\n"   (XXXXXXXX = hex counter)
// RX: good frame (FCS ok) that is
//     - an ARP request for LOCAL_IP          -> ARP reply
//     - UDP to LOCAL_IP:UDP_PORT (IHL = 5)   -> same payload sent back to the
//                                               sender's MAC/IP/port (max 64 B)
//     anything else is dropped. UDP checksum is sent as 0 (allowed in IPv4).
// While a reply is waiting/being sent, the RX FIFO is not read (simple).
// =============================================================================
module eth_echo #(
    parameter [47:0]  LOCAL_MAC     = 48'h02_00_00_00_00_01,
    parameter [31:0]  LOCAL_IP      = 32'hC0A8_89D2,       // 192.168.137.210
    parameter [15:0]  UDP_PORT      = 16'd5005,
    parameter integer BEACON_CYCLES = 20_000_000           // 100 ms
)(
    input  wire        clk,
    input  wire        rst,
    // RX FIFO (from mii_rx): {bad, last, byte}
    input  wire [9:0]  rx_data,
    input  wire        rx_empty,
    output reg         rx_rd,
    // TX FIFO (to mii_tx): {last, byte}
    output reg  [8:0]  tx_data,
    output reg         tx_wr,
    input  wire        tx_full,
    // 1-cycle event pulses (LEDs / debug)
    output reg         ev_beacon,
    output reg         ev_rx_good,
    output reg         ev_rx_bad,
    output reg         ev_echo,
    output reg         ev_arp
);
    // TX state (declared early, used by the RX side)
    localparam [1:0] T_IDLE = 2'd0, T_SUM = 2'd1, T_FOLD = 2'd2, T_STREAM = 2'd3;
    reg [1:0]  ts;
    reg [1:0]  kind;
    wire tx_take_reply;

    // ------------------------------------------------------------- RX side
    reg [7:0]  rbuf [0:127];          // first 128 bytes of the frame
    reg [10:0] rn;                    // bytes received in this frame
    reg        hold;                  // a reply is pending: stop reading RX
    reg        take_q;

    wire take = !rx_empty && !rx_rd && !hold;   // FWFT: data valid now

    // fields (valid once the frame is in rbuf)
    wire [47:0] f_dmac = {rbuf[0], rbuf[1], rbuf[2], rbuf[3], rbuf[4], rbuf[5]};
    wire [47:0] f_smac = {rbuf[6], rbuf[7], rbuf[8], rbuf[9], rbuf[10], rbuf[11]};
    wire [15:0] f_type = {rbuf[12], rbuf[13]};
    // ARP
    wire [15:0] a_op   = {rbuf[20], rbuf[21]};
    wire [31:0] a_spa  = {rbuf[28], rbuf[29], rbuf[30], rbuf[31]};
    wire [31:0] a_tpa  = {rbuf[38], rbuf[39], rbuf[40], rbuf[41]};
    // IPv4 / UDP (IHL must be 5)
    wire [31:0] i_src  = {rbuf[26], rbuf[27], rbuf[28], rbuf[29]};
    wire [31:0] i_dst  = {rbuf[30], rbuf[31], rbuf[32], rbuf[33]};
    wire [15:0] u_sp   = {rbuf[34], rbuf[35]};
    wire [15:0] u_dp   = {rbuf[36], rbuf[37]};
    wire [15:0] u_len  = {rbuf[38], rbuf[39]};

    wire mac_ok  = (f_dmac == LOCAL_MAC) || (f_dmac == 48'hFFFF_FFFF_FFFF);
    wire is_arp  = mac_ok && f_type == 16'h0806 && a_op == 16'd1 && a_tpa == LOCAL_IP;
    wire is_udp  = (f_dmac == LOCAL_MAC) && f_type == 16'h0800 && rbuf[14] == 8'h45 &&
                   rbuf[23] == 8'd17 && i_dst == LOCAL_IP && u_dp == UDP_PORT &&
                   u_len >= 16'd8 && ({5'd0, rn} >= 16'd42 + (u_len - 16'd8) + 16'd4);

    // pending reply (latched when a frame ends)
    localparam [1:0] K_BEACON = 2'd0, K_ECHO = 2'd1, K_ARP = 2'd2;
    reg        rp_valid;
    reg [1:0]  rp_kind;
    reg [47:0] rp_mac;
    reg [31:0] rp_ip;
    reg [15:0] rp_port;
    reg [6:0]  rp_len;

    wire [15:0] pl16 = u_len - 16'd8;

    always @(posedge clk) begin
        rx_rd      <= 1'b0;
        ev_rx_good <= 1'b0;
        ev_rx_bad  <= 1'b0;
        if (rst) begin
            rn <= 11'd0; rp_valid <= 1'b0; take_q <= 1'b0;
            rp_kind <= K_ECHO; rp_mac <= 48'd0; rp_ip <= 32'd0; rp_port <= 16'd0; rp_len <= 7'd0;
        end else begin
            if (take) begin
                rx_rd <= 1'b1;
                if (rn < 11'd128) rbuf[rn[6:0]] <= rx_data[7:0];
                if (rn != 11'h7FF) rn <= rn + 11'd1;
            end
            // decide one cycle after the last byte is in rbuf
            take_q <= take && rx_data[8];
            if (take && rx_data[8]) begin
                rn <= rn + 11'd1;                         // keep the count for the check
                if (rx_data[9]) begin
                    ev_rx_bad <= 1'b1;
                    take_q    <= 1'b0;
                    rn        <= 11'd0;
                end
            end
            if (take_q) begin
                ev_rx_good <= 1'b1;
                rn <= 11'd0;
                if (is_arp) begin
                    rp_valid <= 1'b1; rp_kind <= K_ARP;
                    rp_mac <= f_smac; rp_ip <= a_spa;
                end else if (is_udp) begin
                    rp_valid <= 1'b1; rp_kind <= K_ECHO;
                    rp_mac <= f_smac; rp_ip <= i_src; rp_port <= u_sp;
                    rp_len <= (pl16 > 16'd64) ? 7'd64 : pl16[6:0];
                end
            end
            if (tx_take_reply) rp_valid <= 1'b0;
        end
    end


    // ------------------------------------------------------------- TX side
    localparam integer BW = $clog2(BEACON_CYCLES + 1);
    localparam integer B_I = BEACON_CYCLES - 1;
    reg [BW-1:0] btimer;
    reg          beacon_due;
    reg [31:0]   bcount;

    reg [47:0] d_mac;
    reg [31:0] d_ip;
    reg [15:0] d_port;
    reg [6:0]  plen;
    reg [31:0] bnum;
    reg [15:0] ip_id;
    reg [19:0] sum;
    reg [15:0] csum;
    reg [6:0]  bi;
    reg [6:0]  flen;

    assign tx_take_reply = (ts == T_IDLE) && rp_valid;


    wire [15:0] ip_len  = 16'd28 + {9'd0, plen};
    wire [15:0] udp_len = 16'd8 + {9'd0, plen};

    function [7:0] hexc; input [3:0] v;
        hexc = (v < 4'd10) ? (8'h30 + {4'd0, v}) : (8'h37 + {4'd0, v});
    endfunction

    // payload byte k
    reg [7:0] pbyte;
    reg [6:0] k;
    always @* begin
        k = bi - 7'd42;
        if (kind == K_BEACON) begin
            case (k)
                7'd0: pbyte = "K";  7'd1: pbyte = "C";  7'd2: pbyte = "7";
                7'd3: pbyte = "0";  7'd4: pbyte = "5";  7'd5: pbyte = " ";
                7'd6: pbyte = "#";
                7'd7:  pbyte = hexc(bnum[31:28]); 7'd8:  pbyte = hexc(bnum[27:24]);
                7'd9:  pbyte = hexc(bnum[23:20]); 7'd10: pbyte = hexc(bnum[19:16]);
                7'd11: pbyte = hexc(bnum[15:12]); 7'd12: pbyte = hexc(bnum[11:8]);
                7'd13: pbyte = hexc(bnum[7:4]);   7'd14: pbyte = hexc(bnum[3:0]);
                7'd15: pbyte = 8'h0D;
                default: pbyte = 8'h0A;
            endcase
        end else begin
            pbyte = rbuf[bi];                 // echo: payload sits at the same offset
        end
    end

    // frame byte at index bi
    reg [7:0] fbyte;
    always @* begin
        fbyte = 8'h00;
        if (kind == K_ARP) begin
            case (bi)
                7'd0: fbyte = d_mac[47:40]; 7'd1: fbyte = d_mac[39:32]; 7'd2: fbyte = d_mac[31:24];
                7'd3: fbyte = d_mac[23:16]; 7'd4: fbyte = d_mac[15:8];  7'd5: fbyte = d_mac[7:0];
                7'd6: fbyte = LOCAL_MAC[47:40]; 7'd7: fbyte = LOCAL_MAC[39:32]; 7'd8: fbyte = LOCAL_MAC[31:24];
                7'd9: fbyte = LOCAL_MAC[23:16]; 7'd10: fbyte = LOCAL_MAC[15:8]; 7'd11: fbyte = LOCAL_MAC[7:0];
                7'd12: fbyte = 8'h08; 7'd13: fbyte = 8'h06;
                7'd14: fbyte = 8'h00; 7'd15: fbyte = 8'h01;          // HTYPE Ethernet
                7'd16: fbyte = 8'h08; 7'd17: fbyte = 8'h00;          // PTYPE IPv4
                7'd18: fbyte = 8'h06; 7'd19: fbyte = 8'h04;
                7'd20: fbyte = 8'h00; 7'd21: fbyte = 8'h02;          // reply
                7'd22: fbyte = LOCAL_MAC[47:40]; 7'd23: fbyte = LOCAL_MAC[39:32]; 7'd24: fbyte = LOCAL_MAC[31:24];
                7'd25: fbyte = LOCAL_MAC[23:16]; 7'd26: fbyte = LOCAL_MAC[15:8];  7'd27: fbyte = LOCAL_MAC[7:0];
                7'd28: fbyte = LOCAL_IP[31:24]; 7'd29: fbyte = LOCAL_IP[23:16];
                7'd30: fbyte = LOCAL_IP[15:8];  7'd31: fbyte = LOCAL_IP[7:0];
                7'd32: fbyte = d_mac[47:40]; 7'd33: fbyte = d_mac[39:32]; 7'd34: fbyte = d_mac[31:24];
                7'd35: fbyte = d_mac[23:16]; 7'd36: fbyte = d_mac[15:8];  7'd37: fbyte = d_mac[7:0];
                7'd38: fbyte = d_ip[31:24]; 7'd39: fbyte = d_ip[23:16];
                7'd40: fbyte = d_ip[15:8];  7'd41: fbyte = d_ip[7:0];
                default: fbyte = 8'h00;
            endcase
        end else begin
            case (bi)
                7'd0: fbyte = d_mac[47:40]; 7'd1: fbyte = d_mac[39:32]; 7'd2: fbyte = d_mac[31:24];
                7'd3: fbyte = d_mac[23:16]; 7'd4: fbyte = d_mac[15:8];  7'd5: fbyte = d_mac[7:0];
                7'd6: fbyte = LOCAL_MAC[47:40]; 7'd7: fbyte = LOCAL_MAC[39:32]; 7'd8: fbyte = LOCAL_MAC[31:24];
                7'd9: fbyte = LOCAL_MAC[23:16]; 7'd10: fbyte = LOCAL_MAC[15:8]; 7'd11: fbyte = LOCAL_MAC[7:0];
                7'd12: fbyte = 8'h08; 7'd13: fbyte = 8'h00;
                7'd14: fbyte = 8'h45; 7'd15: fbyte = 8'h00;
                7'd16: fbyte = ip_len[15:8]; 7'd17: fbyte = ip_len[7:0];
                7'd18: fbyte = ip_id[15:8];  7'd19: fbyte = ip_id[7:0];
                7'd20: fbyte = 8'h00; 7'd21: fbyte = 8'h00;          // no flags, no fragment
                7'd22: fbyte = 8'd64; 7'd23: fbyte = 8'd17;          // TTL 64, UDP
                7'd24: fbyte = csum[15:8]; 7'd25: fbyte = csum[7:0];
                7'd26: fbyte = LOCAL_IP[31:24]; 7'd27: fbyte = LOCAL_IP[23:16];
                7'd28: fbyte = LOCAL_IP[15:8];  7'd29: fbyte = LOCAL_IP[7:0];
                7'd30: fbyte = d_ip[31:24]; 7'd31: fbyte = d_ip[23:16];
                7'd32: fbyte = d_ip[15:8];  7'd33: fbyte = d_ip[7:0];
                7'd34: fbyte = UDP_PORT[15:8]; 7'd35: fbyte = UDP_PORT[7:0];
                7'd36: fbyte = d_port[15:8];   7'd37: fbyte = d_port[7:0];
                7'd38: fbyte = udp_len[15:8];  7'd39: fbyte = udp_len[7:0];
                7'd40: fbyte = 8'h00; 7'd41: fbyte = 8'h00;          // UDP checksum: none
                default: fbyte = (bi < 7'd42 + plen) ? pbyte : 8'h00;  // payload, then pad
            endcase
        end
    end

    always @* begin
        tx_wr   = (ts == T_STREAM) && !tx_full;
        tx_data = {(bi == flen - 7'd1), fbyte};
    end

    always @(posedge clk) begin
        ev_beacon <= 1'b0;
        ev_echo   <= 1'b0;
        ev_arp    <= 1'b0;
        if (rst) begin
            btimer <= {BW{1'b0}}; beacon_due <= 1'b0; bcount <= 32'd0;
            ts <= T_IDLE; kind <= K_BEACON; d_mac <= 48'd0; d_ip <= 32'd0; d_port <= 16'd0;
            plen <= 7'd0; bnum <= 32'd0; ip_id <= 16'd0; sum <= 20'd0; csum <= 16'd0;
            bi <= 7'd0; flen <= 7'd60;
        end else begin
            if (btimer == B_I[BW-1:0]) begin
                btimer <= {BW{1'b0}};
                beacon_due <= 1'b1;
            end else begin
                btimer <= btimer + 1'b1;
            end

            case (ts)
            T_IDLE: begin
                bi <= 7'd0;
                if (rp_valid) begin                       // replies first
                    kind   <= rp_kind;
                    d_mac  <= rp_mac;
                    d_ip   <= rp_ip;
                    d_port <= rp_port;
                    plen   <= (rp_kind == K_ARP) ? 7'd0 : rp_len;
                    flen   <= 7'd60;
                    ts     <= (rp_kind == K_ARP) ? T_STREAM : T_SUM;
                    if (rp_kind == K_ARP) ev_arp <= 1'b1; else ev_echo <= 1'b1;
                end else if (beacon_due) begin
                    beacon_due <= 1'b0;
                    kind   <= K_BEACON;
                    d_mac  <= 48'hFFFF_FFFF_FFFF;
                    d_ip   <= 32'hFFFF_FFFF;
                    d_port <= UDP_PORT;
                    plen   <= 7'd17;
                    bnum   <= bcount;
                    bcount <= bcount + 32'd1;
                    ts     <= T_SUM;
                    ev_beacon <= 1'b1;
                end
            end
            T_SUM: begin                                  // IP header checksum
                ip_id <= ip_id + 16'd1;
                sum <= 20'h4500 + {4'd0, ip_len} + {4'd0, ip_id + 16'd1} + 20'h4011 +
                       {4'd0, LOCAL_IP[31:16]} + {4'd0, LOCAL_IP[15:0]} +
                       {4'd0, d_ip[31:16]} + {4'd0, d_ip[15:0]};
                flen <= (plen > 7'd18) ? 7'd42 + plen : 7'd60;   // without FCS (mii_tx adds it); min 60
                ts <= T_FOLD;
            end
            T_FOLD: begin
                csum <= ~fold(sum);
                ts   <= T_STREAM;
            end
            T_STREAM: begin
                if (tx_wr) begin
                    if (bi == flen - 7'd1) ts <= T_IDLE;
                    bi <= bi + 7'd1;
                end
            end
            endcase
        end
    end

    // also hold while an echo streams: its payload is read straight out of rbuf
    always @* hold = rp_valid || take_q || (ts != T_IDLE && kind == K_ECHO);

    function [15:0] fold; input [19:0] s;
        reg [16:0] t;
        begin
            t = {1'b0, s[15:0]} + {13'd0, s[19:16]};
            fold = t[15:0] + {15'd0, t[16]};
        end
    endfunction
endmodule
`default_nettype wire

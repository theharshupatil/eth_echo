`timescale 1ns/1ps
`default_nettype none
// =============================================================================
// echo_top.v  -  KC705 Ethernet smoke test (beacon + UDP echo + ARP)
//   - PHY reset + MDIO (force 10/100 advertisement), MII 100 Mb/s
//   - eth_echo: UDP beacon every 100 ms, UDP echo on port 5005, ARP reply
// LEDs (each TOGGLES on its event, so steady traffic = blinking):
//   led0 beacon sent   led1 good frame received   led2 bad frame (FCS/err)
//   led3 echo sent     led4 ARP reply sent
// =============================================================================
module echo_top #(
    parameter integer RST_CYCLES      = 200_000,       // 1 ms
    parameter integer PHY_RST_CYCLES  = 4_000_000,     // 20 ms
    parameter integer PHY_WAKE_CYCLES = 1_000_000,     // 5 ms
    parameter integer MDC_DIV         = 40,            // 2.5 MHz MDC
    parameter integer BEACON_CYCLES   = 20_000_000,    // 100 ms
    parameter [47:0]  LOCAL_MAC       = 48'h02_00_00_00_00_01,
    parameter [31:0]  LOCAL_IP        = 32'hC0A8_89D2, // 192.168.137.210
    parameter [15:0]  UDP_PORT        = 16'd5005
)(
    input  wire       sysclk_p, sysclk_n,
    input  wire       phy_rx_clk,
    input  wire       phy_rx_dv,
    input  wire       phy_rx_er,
    input  wire [3:0] phy_rxd,
    input  wire       phy_tx_clk,
    output wire       phy_tx_en,
    output wire       phy_tx_er,
    output wire [3:0] phy_txd,
    output wire       phy_reset_n,
    output wire       phy_mdc,
    inout  wire       phy_mdio,
    output reg  [4:0] led
);
    wire clk;
    IBUFDS u_ibuf (.O(clk), .I(sysclk_p), .IB(sysclk_n));

    // ---------------- power-on reset, PHY reset, wake, MDIO ----------------
    localparam integer T_RST  = RST_CYCLES;
    localparam integer T_PHY  = RST_CYCLES + PHY_RST_CYCLES;
    localparam integer T_WAKE = RST_CYCLES + PHY_RST_CYCLES + PHY_WAKE_CYCLES;
    localparam integer SW = $clog2(T_WAKE + 2);
    // Initial values are intentional: they ARE the power-on reset
    // (the FPGA loads them at configuration). Newer Verilator flags this
    // as PROCASSINIT; the Makefile waives it when Verilator knows that warning.
    reg [SW-1:0] seq_cnt = {SW{1'b0}};
    reg rst = 1'b1, phy_rst_n_r = 1'b0, wake_done = 1'b0, wake_q = 1'b0;
    always @(posedge clk) begin
        if (!wake_done) seq_cnt <= seq_cnt + 1'b1;
        if (seq_cnt == T_RST[SW-1:0])  rst <= 1'b0;
        if (seq_cnt == T_PHY[SW-1:0])  phy_rst_n_r <= 1'b1;
        if (seq_cnt == T_WAKE[SW-1:0]) wake_done <= 1'b1;
        wake_q <= wake_done;
    end
    assign phy_reset_n = phy_rst_n_r;

    wire mdio_done;
    mdio_init #(.MDC_DIV(MDC_DIV)) u_mdio (
        .clk(clk), .rst(rst), .start(wake_done && !wake_q),
        .mdc(phy_mdc), .mdio(phy_mdio), .done(mdio_done));

    wire net_rst = rst | ~mdio_done;
    (* ASYNC_REG = "TRUE" *) reg [1:0] rxr = 2'b11, txr = 2'b11;
    always @(posedge phy_rx_clk) rxr <= {rxr[0], net_rst};
    always @(posedge phy_tx_clk) txr <= {txr[0], net_rst};

    // ---------------- RX: PHY -> mii_rx -> FIFO ----------------
    wire [9:0] rxf_wdata, rxf_rdata; wire rxf_wr, rxf_full, rxf_rd, rxf_empty;
    mii_rx u_mii_rx (.rx_clk(phy_rx_clk), .rst(rxr[1]),
        .rxd(phy_rxd), .rx_dv(phy_rx_dv), .rx_er(phy_rx_er),
        .fifo_data(rxf_wdata), .fifo_wr(rxf_wr), .fifo_full(rxf_full));
    async_fifo #(.WIDTH(10), .ADDR_W(8)) u_rxf (
        .wclk(phy_rx_clk), .wrst(rxr[1]), .wr_en(rxf_wr), .wdata(rxf_wdata), .full(rxf_full),
        .rclk(clk), .rrst(net_rst), .rd_en(rxf_rd), .rdata(rxf_rdata), .empty(rxf_empty));

    // ---------------- the test logic ----------------
    wire [8:0] txf_wdata, txf_rdata; wire txf_wr, txf_full, txf_rd, txf_empty;
    wire ev_beacon, ev_rx_good, ev_rx_bad, ev_echo, ev_arp;
    eth_echo #(.LOCAL_MAC(LOCAL_MAC), .LOCAL_IP(LOCAL_IP), .UDP_PORT(UDP_PORT),
               .BEACON_CYCLES(BEACON_CYCLES)) u_echo (
        .clk(clk), .rst(net_rst),
        .rx_data(rxf_rdata), .rx_empty(rxf_empty), .rx_rd(rxf_rd),
        .tx_data(txf_wdata), .tx_wr(txf_wr), .tx_full(txf_full),
        .ev_beacon(ev_beacon), .ev_rx_good(ev_rx_good), .ev_rx_bad(ev_rx_bad),
        .ev_echo(ev_echo), .ev_arp(ev_arp));

    // ---------------- TX: FIFO -> mii_tx -> PHY ----------------
    async_fifo #(.WIDTH(9), .ADDR_W(8)) u_txf (
        .wclk(clk), .wrst(net_rst), .wr_en(txf_wr), .wdata(txf_wdata), .full(txf_full),
        .rclk(phy_tx_clk), .rrst(txr[1]), .rd_en(txf_rd), .rdata(txf_rdata), .empty(txf_empty));
    /* verilator lint_off PINCONNECTEMPTY */
    mii_tx u_mii_tx (.tx_clk(phy_tx_clk), .rst(txr[1]),
        .fifo_data(txf_rdata), .fifo_empty(txf_empty), .fifo_rd(txf_rd),
        .txd(phy_txd), .tx_en(phy_tx_en), .underrun());
    /* verilator lint_on PINCONNECTEMPTY */
    assign phy_tx_er = 1'b0;

    // ---------------- LEDs ----------------
    always @(posedge clk) begin
        if (net_rst) led <= 5'd0;
        else led <= led ^ {ev_arp, ev_echo, ev_rx_bad, ev_rx_good, ev_beacon};
    end
endmodule
`default_nettype wire

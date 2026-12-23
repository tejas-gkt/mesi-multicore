// SPDX-License-Identifier: MIT
// Place-and-route wrapper: every bus input comes from a shift register and every output is
// registered and folded into one pin, so only register-to-register paths set the clock.
module synth_top #(parameter int N = 2) (input logic clk, rst, si, output logic so);
  logic [47:0] in;
  logic rst_q;
  always_ff @(posedge clk) begin in <= {in[46:0], si}; rst_q <= rst; end
  logic arvalid, rready, awvalid, wvalid, wlast, bready;
  logic [31:0] araddr, awaddr, wdata;
  logic [7:0] arlen, awlen;
  logic [2:0] arsize, awsize;
  logic [1:0] arburst, awburst;
  logic [3:0] wstrb;
  rv32_smp #(.N(N)) dut (.clk, .rst(rst_q), .irq_timer(in[0 +: N]), .irq_soft(in[2 +: N]), .irq_ext(in[4 +: N]),
    .arvalid, .arready(in[6]), .araddr, .arlen, .arsize, .arburst, .rvalid(in[7]), .rready, .rdata(in[39:8]), .rlast(in[40]),
    .awvalid, .awready(in[41]), .awaddr, .awlen, .awsize, .awburst, .wvalid, .wready(in[42]), .wdata, .wstrb, .wlast,
    .bvalid(in[43]), .bready, .t_valid(), .t_trap(), .t_branch(), .t_miss(), .t_pc(), .t_insn(), .t_wdata(), .t_cause(),
    .t_maddr(), .t_mdata(), .t_rd(), .p_valid(), .p_write(), .f_valid(), .p_addr(), .p_wdata(), .p_rdata(), .f_addr(),
    .f_data(), .p_be(), .ev_bus(), .ev_full(), .ev_snoop());
  localparam int W = 6 + 96 + 16 + 6 + 4 + 4;
  logic [W-1:0] q;
  logic [16:0] f;
  always_ff @(posedge clk) begin
    q <= {arvalid, rready, awvalid, wvalid, wlast, bready, araddr, awaddr, wdata, arlen, awlen, arsize, awsize, arburst, awburst, wstrb};
    for (int i = 0; i < 17; i++) f[i] <= ^(8'(q >> (8*i)));
    so <= ^f;
  end
endmodule

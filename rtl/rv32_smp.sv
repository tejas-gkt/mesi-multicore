// SPDX-License-Identifier: MIT
// N harts with private L1 caches behind one snooping coherence bus and one AXI4 master port.
module rv32_smp #(
  parameter int N       = 2,
  parameter int IC_SETS = 64,
  parameter int DC_SETS = 64,
  parameter int MESI    = 1,                 // 0: MSI, no exclusive state
  parameter int C2C     = 1,                 // 0: all sharing goes through memory
  parameter int SB      = 4,                 // store buffer entries, 0 for sequential consistency
  parameter int BP_MODE = 3
) (
  input  logic           clk, rst,
  input  logic [N-1:0]   irq_timer, irq_soft, irq_ext,
  output logic           arvalid,
  input  logic           arready,
  output logic [31:0]    araddr,
  output logic [7:0]     arlen,
  output logic [2:0]     arsize,
  output logic [1:0]     arburst,
  input  logic           rvalid,
  output logic           rready,
  input  logic [31:0]    rdata,
  input  logic           rlast,
  output logic           awvalid,
  input  logic           awready,
  output logic [31:0]    awaddr,
  output logic [7:0]     awlen,
  output logic [2:0]     awsize,
  output logic [1:0]     awburst,
  output logic           wvalid,
  input  logic           wready,
  output logic [31:0]    wdata,
  output logic [3:0]     wstrb,
  output logic           wlast,
  input  logic           bvalid,
  output logic           bready,
  // retirement traces
  output logic [N-1:0]    t_valid, t_trap, t_branch, t_miss,
  output logic [N*32-1:0] t_pc, t_insn, t_wdata, t_cause, t_maddr, t_mdata,
  output logic [N*5-1:0]  t_rd,
  // the moment each access takes effect in a cache, and store-buffer forwards
  output logic [N-1:0]    p_valid, p_write, f_valid,
  output logic [N*32-1:0] p_addr, p_wdata, p_rdata, f_addr, f_data,
  output logic [N*4-1:0]  p_be,
  output logic [4:0]      ev_bus,
  output logic [N-1:0]    ev_full, ev_snoop
);
  localparam int LA = 27;
  logic [2*N-1:0]    b_req, b_gnt, b_rvalid, b_done;
  logic [2*N*3-1:0]  b_cmd;
  logic [2*N*32-1:0] b_addr, b_io;
  logic [2*N*4-1:0]  b_be;
  logic [31:0]       b_rdata;
  logic              b_rlast, b_shared, arline, awline;
  logic [N-1:0]      s_valid, s_ack, s_had, s_dirty, s_sup, o_valid;
  logic [2:0]        s_cmd;
  logic [LA-1:0]     s_line;
  logic [N*32-1:0]   o_data;

  coh_bus #(.N(N), .C2C(C2C)) u_bus (.clk, .rst, .req(b_req), .cmd(b_cmd), .addr(b_addr), .iodata(b_io),
    .iobe(b_be), .gnt(b_gnt), .rvalid(b_rvalid), .rdata(b_rdata), .rlast(b_rlast), .done(b_done),
    .shared(b_shared), .s_valid, .s_cmd, .s_line, .s_ack, .s_had, .s_dirty, .s_sup, .o_valid, .o_data,
    .arvalid, .arready, .araddr, .arline, .mrvalid(rvalid), .mrlast(rlast), .mrdata(rdata),
    .awvalid, .awready, .awaddr, .awline, .wvalid, .wlast, .wready, .wdata, .wstrb, .bvalid, .ev(ev_bus));
  assign arlen = arline ? 8'd7 : 8'd0;
  assign awlen = awline ? 8'd7 : 8'd0;
  assign arsize = 3'd2;                      // device accesses are whole words with byte strobes
  assign awsize = 3'd2;
  assign arburst = 2'b01;
  assign awburst = 2'b01;
  assign rready = 1'b1;
  assign bready = 1'b1;

  for (genvar h = 0; h < N; h++) begin : g_hart
    logic [31:0] if_next, if_insn, dc_addr, dc_wdata, dc_rdata, c_addr, c_wdata, c_rdata;
    logic if_kill, ic_inval, if_valid, dc_adv, dc_req, dc_store, dc_amo, dc_fence, dc_busy, dc_flush, dc_flush_done;
    logic ev_imiss, c_valid, c_ready, c_store, c_amo, c_unc, c_done, dmiss;
    logic [2:0] dc_f3;
    logic [4:0] dc_amo_op, c_amo_op;
    logic [3:0] c_be;

    rv32_core #(.HARTID(h), .BP_MODE(BP_MODE)) u_core (.clk, .rst, .if_next, .if_kill, .ic_inval, .if_valid,
      .if_insn, .dc_adv, .dc_req, .dc_addr, .dc_wdata, .dc_store, .dc_amo, .dc_fence, .dc_f3, .dc_amo_op,
      .dc_busy, .dc_rdata, .dc_flush, .dc_flush_done, .irq_timer(irq_timer[h]), .irq_soft(irq_soft[h]),
      .irq_ext(irq_ext[h]), .ev_imiss, .ev_dmiss(dmiss), .ev_dwb(1'b0), .t_valid(t_valid[h]), .t_trap(t_trap[h]),
      .t_pc(t_pc[h*32 +: 32]), .t_insn(t_insn[h*32 +: 32]), .t_wdata(t_wdata[h*32 +: 32]),
      .t_cause(t_cause[h*32 +: 32]), .t_maddr(t_maddr[h*32 +: 32]), .t_mdata(t_mdata[h*32 +: 32]),
      .t_rd(t_rd[h*5 +: 5]), .t_branch(t_branch[h]), .t_miss(t_miss[h]));

    icache #(.SETS(IC_SETS)) u_ic (.clk, .rst, .next_pc(if_next), .kill(if_kill), .inval(ic_inval),
      .valid(if_valid), .insn(if_insn), .ev_miss(ev_imiss), .ar_valid(b_req[N+h]),
      .ar_addr(b_addr[(N+h)*32 +: 32]), .ar_ready(b_gnt[N+h]), .r_valid(b_rvalid[N+h]), .r_last(b_rlast),
      .r_data(b_rdata));
    assign b_cmd[(N+h)*3 +: 3] = 3'd0;
    assign b_io[(N+h)*32 +: 32] = '0;
    assign b_be[(N+h)*4 +: 4] = '0;

    lsu #(.SB(SB)) u_lsu (.clk, .rst, .adv(dc_adv), .req(dc_req), .addr(dc_addr), .wdata(dc_wdata),
      .store(dc_store), .amo(dc_amo), .fence(dc_fence), .f3(dc_f3), .amo_op(dc_amo_op), .busy(dc_busy),
      .rdata(dc_rdata), .flush(dc_flush), .flush_done(dc_flush_done), .c_valid, .c_ready, .c_addr, .c_wdata,
      .c_be, .c_store, .c_amo, .c_unc, .c_amo_op, .c_done, .c_rdata, .f_valid(f_valid[h]),
      .f_addr(f_addr[h*32 +: 32]), .f_data(f_data[h*32 +: 32]), .ev_full(ev_full[h]));

    l1d #(.SETS(DC_SETS), .MESI(MESI), .C2C(C2C)) u_dc (.clk, .rst, .rq_valid(c_valid), .rq_ready(c_ready),
      .rq_addr(c_addr), .rq_wdata(c_wdata), .rq_be(c_be), .rq_store(c_store), .rq_amo(c_amo), .rq_unc(c_unc),
      .rq_amo_op(c_amo_op), .done(c_done), .rdata(c_rdata),
      .b_req(b_req[h]), .b_cmd(b_cmd[h*3 +: 3]), .b_addr(b_addr[h*32 +: 32]), .b_gnt(b_gnt[h]),
      .b_rvalid(b_rvalid[h]), .b_rdata, .b_done(b_done[h]), .b_shared, .b_iodata(b_io[h*32 +: 32]),
      .b_iobe(b_be[h*4 +: 4]), .s_valid(s_valid[h]), .s_cmd, .s_line, .s_ack(s_ack[h]), .s_had(s_had[h]),
      .s_dirty(s_dirty[h]), .s_sup(s_sup[h]), .o_valid(o_valid[h]), .o_data(o_data[h*32 +: 32]),
      .p_valid(p_valid[h]), .p_write(p_write[h]), .p_addr(p_addr[h*32 +: 32]), .p_wdata(p_wdata[h*32 +: 32]),
      .p_rdata(p_rdata[h*32 +: 32]), .p_be(p_be[h*4 +: 4]), .ev_snoop_hit(ev_snoop[h]));
    assign dmiss = b_gnt[h] && (b_cmd[h*3 +: 3] == 3'd0 || b_cmd[h*3 +: 3] == 3'd1);
  end
endmodule

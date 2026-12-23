// SPDX-License-Identifier: MIT
// Bounded proof on the real cache and bus RTL: two caches of 2 sets x 2 ways, 2-word lines,
// 4 tags per set. Operations, addresses, data, memory data and all memory timing are free.
module fv_mesi (
  input logic clk,
  input logic [1:0] rq_valid, rq_store, rq_amo,
  input logic [11:0] rq_addr,
  input logic [63:0] rq_wdata,
  input logic [3:0] rq_opsel,
  input logic arready, awready, wready, mrgo, bgo
);
  wire [9:0] rq_op;                      // LR, SC or swap
  for (genvar i = 0; i < 2; i++) assign rq_op[i*5 +: 5] = {3'b000, !rq_opsel[i*2+1], rq_opsel[i*2+1] || rq_opsel[i*2]};
  localparam int AW = 6, LW = 1, LA = 3;
  logic rst = 1;
  always_ff @(posedge clk) rst <= 0;

  logic [3:0] b_req, b_gnt, b_rvalid, b_done;
  logic [11:0] b_cmd;
  logic [4*AW-1:0] b_addr;
  logic [127:0] b_io;
  logic [15:0] b_be;
  logic [31:0] b_rdata, mrdata, wdata;
  logic [3:0] wstrb;
  logic b_shared, s_dummy, arvalid, arline, awvalid, awline, wvalid, wlast, mrvalid, bvalid;
  logic [AW-1:0] araddr, awaddr;
  logic [1:0] s_valid, s_ack, s_had, s_dirty, s_sup, o_valid, p_valid, p_write, rq_ready, done;
  logic [2:0] s_cmd;
  logic [LA-1:0] s_line;
  logic [63:0] o_data;
  logic [2*AW-1:0] p_addr;
  logic [63:0] p_wdata, p_rdata;
  logic [7:0] p_be;
  assign b_req[3:2] = 0; assign b_cmd[11:6] = 0; assign b_addr[4*AW-1:2*AW] = 0;
  assign b_io[127:64] = 0; assign b_be[15:8] = 0;

  coh_bus #(.N(2), .AW(AW), .LW(LW)) bus (.clk, .rst, .req(b_req), .cmd(b_cmd), .addr(b_addr), .iodata(b_io), .iobe(b_be),
    .gnt(b_gnt), .rvalid(b_rvalid), .rdata(b_rdata), .rlast(), .done(b_done), .shared(b_shared),
    .s_valid, .s_cmd, .s_line, .s_ack, .s_had, .s_dirty, .s_sup, .o_valid, .o_data,
    .arvalid, .arready, .araddr, .arline, .mrvalid, .mrlast(mcnt), .mrdata, .awvalid, .awready, .awaddr, .awline,
    .wvalid, .wlast, .wready, .wdata, .wstrb, .bvalid, .ev(),
    .fv_idle(bidle), .fv_snp(bsnp), .fv_owner(bowner), .fv_wbin(bwbin), .fv_who(who), .fv_c(bc), .fv_acked(acked), .fv_sh(bsh), .fv_sup(bsup),
    .fv_icnt(icnt));
  logic bidle, bsnp, bowner, bwbin, bsh, bsup;
  logic [1:0] who, acked, way, need, spend, evout, snout;
  logic [2:0] bc;
  logic [0:0] icnt;
  logic [1:0] ccnt;
  logic [5:0] oline;

  (* anyconst *) logic set;
  logic [3:0] q0, q1, g0, g1;            // states and tags of the chosen set, ways 0 and 1
  logic [1:0] st_op, waiting;
  for (genvar i = 0; i < 2; i++) begin : c
    l1d #(.AW(AW), .SETS(2), .LW(LW)) u (.clk, .rst, .rq_valid(rq_valid[i]), .rq_ready(rq_ready[i]), .rq_addr({rq_addr[i*6+2 +: 4], 2'b0}),
      .rq_wdata(rq_wdata[i*32 +: 32]), .rq_be(4'hF), .rq_store(rq_store[i] && !rq_amo[i]), .rq_amo(rq_amo[i]), .rq_unc(1'b0), .rq_amo_op(rq_op[i*5 +: 5]),
      .done(done[i]), .rdata(), .b_req(b_req[i]), .b_cmd(b_cmd[i*3 +: 3]), .b_addr(b_addr[i*AW +: AW]), .b_gnt(b_gnt[i]),
      .b_rvalid(b_rvalid[i]), .b_rdata, .b_done(b_done[i]), .b_shared, .b_iodata(b_io[i*32 +: 32]), .b_iobe(b_be[i*4 +: 4]),
      .s_valid(s_valid[i]), .s_cmd, .s_line, .s_ack(s_ack[i]), .s_had(s_had[i]), .s_dirty(s_dirty[i]), .s_sup(s_sup[i]),
      .o_valid(o_valid[i]), .o_data(o_data[i*32 +: 32]), .p_valid(p_valid[i]), .p_write(p_write[i]), .p_addr(p_addr[i*AW +: AW]),
      .p_wdata(p_wdata[i*32 +: 32]), .p_rdata(p_rdata[i*32 +: 32]), .p_be(p_be[i*4 +: 4]), .ev_snoop_hit(),
      .fv_set(set), .fv_s0(q0[i*2 +: 2]), .fv_s1(q1[i*2 +: 2]), .fv_t0(g0[i*2 +: 2]), .fv_t1(g1[i*2 +: 2]),
      .fv_store(st_op[i]), .fv_wait(waiting[i]), .fv_way(way[i]), .fv_need(need[i]), .fv_snp(spend[i]),
      .fv_evout(evout[i]), .fv_snout(snout[i]), .fv_cnt(ccnt[i]), .fv_line(oline[i*3 +: 3]));
  end

  // ---- memory: correct for one arbitrary word, unconstrained elsewhere ----
  (* anyconst *) logic [5:2] wa;
  (* anyseq *)   logic [31:0] junk;
  logic [31:0] memw, gold;
  logic rbusy = 0, mcnt = 0, wcnt = 0, waseen = 0, wdone = 0;
  logic [AW-1:0] ra;
  assign mrvalid = rbusy && mrgo;
  assign mrdata = {ra[5:3], mcnt} == wa ? memw : junk;
  assign bvalid = waseen && wdone && bgo;
  always_ff @(posedge clk) if (rst) begin rbusy <= 0; mcnt <= 0; wcnt <= 0; waseen <= 0; wdone <= 0; end else begin
    if (arvalid && arready && !rbusy) begin rbusy <= 1; ra <= araddr; mcnt <= 0; end
    if (mrvalid) begin mcnt <= 1; if (mcnt) rbusy <= 0; end
    if (awvalid && awready) waseen <= 1;
    if (wvalid && wready) begin
      wcnt <= !wlast;
      if ({awaddr[5:3], wcnt} == wa) memw <= wdata;
      if (wlast) wdone <= 1;
    end
    if (bvalid) begin waseen <= 0; wdone <= 0; end
  end
  always_comb assume (!(arready && rbusy));
`ifdef DATA
  initial assume (memw == gold);
`endif
  // ---- the last write to that word, in the order writes take effect ----
  always_ff @(posedge clk) if (!rst)
    for (int i = 0; i < 2; i++) if (p_valid[i] && p_write[i] && p_addr[i*AW+2 +: 4] == wa) gold <= p_wdata[i*32 +: 32];

  // ---- properties ----
  wire [1:0] a0 = q0[1:0], a1 = q1[1:0], b0 = q0[3:2], b1 = q1[3:2];
  wire [1:0] ta0 = g0[1:0], ta1 = g1[1:0], tb0 = g0[3:2], tb1 = g1[3:2];
  function automatic logic ok(input logic [1:0] s, t, input logic [1:0] u, v);   // states s,u of tags t,v
    ok = t != v || s == 0 || u == 0 || (s == 1 && u == 1);
  endfunction
`ifdef CONTROL
  always_ff @(posedge clk) if (!rst) begin
    // single writer: an exclusive or modified copy excludes every other copy
    swmr: assert (ok(a0, ta0, b0, tb0) && ok(a0, ta0, b1, tb1) && ok(a1, ta1, b0, tb0) && ok(a1, ta1, b1, tb1));
    // one line never sits in both ways of a cache
    uniq: assert (!(a0 != 0 && a1 != 0 && ta0 == ta1) && !(b0 != 0 && b1 != 0 && tb0 == tb1));
    // only the granted owner answers, one word at a time
    one: assert (!(o_valid[0] && o_valid[1]));
    // a transaction finishes only for the cache that waits for it
    for (int i = 0; i < 2; i++) assert (!b_done[i] || waiting[i]);
  end
  // Lemmas about the hand-shake between bus and caches. They are proved too; without them
  // the solver has to rediscover the protocol by itself.
  wire here = s_line[0] == set;                         // the transaction is in the chosen set
  wire [1:0] tt = s_line[2:1];
  for (genvar i = 0; i < 2; i++) begin : lem
    wire mine = !bidle && who == i;
    wire other = !bidle && who == 1 - i && bc <= 2;     // a line transaction of the other cache
    wire [1:0] x0 = q0[i*2 +: 2], x1 = q1[i*2 +: 2], u0 = g0[i*2 +: 2], u1 = g1[i*2 +: 2];
    wire has = (x0 != 0 && u0 == tt) || (x1 != 0 && u1 == tt);
    wire own = (x0[1] && u0 == tt) || (x1[1] && u1 == tt);
    always_ff @(posedge clk) if (!rst) begin
      assert (who < 2);
      assert (bidle || bc <= 3);
      assert (waiting[i] == (mine && bc <= 2));
      assert (bwbin == (!bidle && bc == 3));
      if (waiting[i]) begin
        assert (oline[i*3 +: 3] == s_line);
        assert (need[i] == (bc != 0));
        if (here && bc != 2) assert (!has && (way[i] ? x1 : x0) == 0);
        if (here && bc == 2) assert (way[i] ? (x1 == 1 && u1 == tt) : (x0 == 1 && u0 == tt));
      end
      if (spend[i]) assert (bsnp && other && !acked[i]);
      if (s_ack[i]) assert (bsnp && other && !acked[i]);
      if (other && (!bsnp || acked[i]) && here) assert (bc == 0 ? (!own && (bsh || !has)) : !has);
      if (other && !bsnp) assert (acked[i] && bc != 2);
      // line data in flight
      if (evout[i]) assert (bwbin && who == i && icnt == 0 && o_valid[i] == ccnt[i]);
      if (snout[i]) assert (other && (acked[i]) && bsup && icnt == 0 && o_valid[i] == ccnt[i]);
      if (o_valid[i] && !evout[i] && !snout[i]) assert (icnt == 1 && ((bwbin && who == i) || (bowner && other)));
      if (bwbin && who == i) assert (evout[i] || (o_valid[i] && icnt == 1));
      if (bowner && other) assert (snout[i] || (o_valid[i] && icnt == 1));
    end
  end
`endif
`ifdef DATA
  // Data is only moved, never combined, so one bit stands for all 32.
  always_ff @(posedge clk) if (!rst) begin
    // every read returns the latest write
    for (int i = 0; i < 2; i++) if (p_valid[i] && p_addr[i*AW+2 +: 4] == wa && !(p_write[i] && st_op[i])) begin
      assert (p_rdata[i*32] == gold[0]);
    end
  end
`endif
`ifdef REACH
  // Must be violated: shows that dirty lines really travel both ways and victims are written back.
  logic [1:0] stole = 0;
  logic wrote = 0;
  always_ff @(posedge clk) if (!rst) begin
    for (int i = 0; i < 2; i++) if (s_ack[i] && s_dirty[i]) stole[i] <= 1;
    if (bwbin) wrote <= 1;
    assert (!(stole == 2'b11 && wrote));
  end
`endif
endmodule

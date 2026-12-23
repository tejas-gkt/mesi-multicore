// SPDX-License-Identifier: MIT
// Branch prediction: branch target buffer, direction predictor, return-address stack.
//   MODE 0  never predict (always fetch pc+4)
//   MODE 1  bimodal
//   MODE 2  gshare
//   MODE 3  tournament of 1 and 2 with a chooser table
// Tables are read with the *next* fetch address, so a predicted-taken branch costs no bubble.
// Global history and the stack pointer are updated speculatively at fetch and restored
// from the checkpoint that travels with every instruction (`meta`).
module bpred #(
  parameter int MODE    = 3,
  parameter int RAS_EN  = 1,
  parameter int BTB     = 64,
  parameter int PHT     = 512,
  parameter int GHR_W   = 8,
  parameter int TAG_W   = 12,
  parameter int IB      = $clog2(BTB),
  parameter int IP      = $clog2(PHT),
  parameter int META_W  = 1 + 6 + GHR_W + IP + 3
) (
  input  logic              clk, rst,
  input  logic [31:0]       next_pc,        // address that enters fetch at the next edge
  input  logic [31:0]       pc,             // address in fetch now
  input  logic              fire,           // the instruction at pc moves to decode
  output logic              p_taken,
  output logic [31:0]       p_target,
  output logic [META_W-1:0] p_meta,
  // resolve (execute stage)
  input  logic              r_valid,        // an instruction leaves execute
  input  logic              r_miss,         // its successor was predicted wrong
  input  logic [31:0]       r_pc, r_target,
  input  logic              r_branch, r_jump, r_call, r_ret, r_taken,
  input  logic [META_W-1:0] r_meta
);
  // entry kind: 0 branch, 1 jump, 2 call, 3 return
  logic [BTB-1:0]        bvalid;
  logic                  bv_q;
  logic [TAG_W+34-1:0]   btb [BTB];
  logic [TAG_W+34-1:0]   be_q;
  logic [1:0]            pht_b [PHT], pht_g [PHT], pht_c [PHT];
  logic [1:0]            cb_q, cg_q, cc_q;
  logic [GHR_W-1:0]      ghr, ghr_n;
  logic [IP-1:0]         gi_q;
  logic [2:0]            sp, sp_n;
  logic [31:0]           ras [8];

  wire [1:0]  kind  = be_q[33:32];
  wire        hit   = bv_q && be_q[34 +: TAG_W] == pc[2+IB +: TAG_W];
  wire        is_br = hit && kind == 0;
  wire        dir   = MODE == 1 ? cb_q[1] : MODE == 2 ? cg_q[1] : cc_q[1] ? cg_q[1] : cb_q[1];
  wire [2:0]  sp_top = sp - 3'd1;
  assign p_taken  = MODE != 0 && hit && (kind != 0 || dir);
  assign p_target = (RAS_EN != 0 && kind == 3) ? ras[sp_top] : be_q[31:0];
  assign p_meta   = {is_br, cb_q, cg_q, cc_q, ghr, gi_q, sp};

  logic              m_br;
  logic [1:0]        m_cb, m_cg, m_cc;
  logic [GHR_W-1:0]  m_ghr;
  logic [IP-1:0]     m_gi;
  logic [2:0]        m_sp;
  assign {m_br, m_cb, m_cg, m_cc, m_ghr, m_gi, m_sp} = r_meta;

  wire fix = r_valid && r_miss;
  always_comb begin
    ghr_n = ghr; sp_n = sp;
    if (fix) begin
      ghr_n = (r_branch && (m_br || r_taken)) ? {m_ghr[GHR_W-2:0], r_taken} : m_ghr;
      sp_n  = r_call ? m_sp + 3'd1 : r_ret ? m_sp - 3'd1 : m_sp;
    end else if (fire) begin
      if (is_br) ghr_n = {ghr[GHR_W-2:0], dir};
      if (hit && kind == 2) sp_n = sp + 3'd1;
      if (hit && kind == 3) sp_n = sp - 3'd1;
    end
  end
  always_ff @(posedge clk) begin
    if (rst) begin ghr <= 0; sp <= 0; end
    else begin ghr <= ghr_n; sp <= sp_n; end
    if (fix && r_call)                         ras[m_sp] <= r_pc + 32'd4;
    else if (!fix && fire && hit && kind == 2) ras[sp]   <= pc + 32'd4;
  end

  function automatic logic [1:0] sat(input logic [1:0] c, input logic up);
    sat = up ? (c == 3 ? 2'd3 : c + 2'd1) : (c == 0 ? 2'd0 : c - 2'd1);
  endfunction

  wire [IP-1:0] ni = next_pc[2 +: IP], gi_n = ni ^ IP'(ghr_n), ri = r_pc[2 +: IP];
  wire [IB-1:0] rb = r_pc[2 +: IB];
  wire upd_dir = r_valid && r_branch;
  wire upd_btb = r_valid && r_miss && r_taken;
  wire kill    = r_valid && r_miss && !r_branch && !r_jump;   // stale entry hit a plain instruction
  wire [1:0] r_kind = r_branch ? 2'd0 : r_call ? 2'd2 : r_ret ? 2'd3 : 2'd1;

  always_ff @(posedge clk) begin
    if (rst) bvalid <= '0;
    else begin
      if (upd_btb) bvalid[rb] <= 1'b1;
      if (kill)    bvalid[rb] <= 1'b0;
    end
    bv_q <= bvalid[next_pc[2 +: IB]];
    be_q <= btb[next_pc[2 +: IB]];
    if (upd_btb) btb[rb] <= {r_pc[2+IB +: TAG_W], r_kind, r_target};
  end
  always_ff @(posedge clk) begin
    cb_q <= pht_b[ni]; cc_q <= pht_c[ni]; cg_q <= pht_g[gi_n]; gi_q <= gi_n;
    if (upd_dir) begin
      pht_b[ri]   <= sat(m_cb, r_taken);
      pht_g[m_gi] <= sat(m_cg, r_taken);
      if (m_cb[1] != m_cg[1]) pht_c[ri] <= sat(m_cc, m_cg[1] == r_taken);
    end
  end
  initial for (int i = 0; i < PHT; i++) begin pht_b[i] = 2'd1; pht_g[i] = 2'd1; pht_c[i] = 2'd1; end
endmodule

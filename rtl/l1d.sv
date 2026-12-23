// SPDX-License-Identifier: MIT
// Coherent L1 data cache: two-way, write-back, write-allocate, MESI (or MSI with MESI=0).
// One operation at a time from the core side. All coherence decisions happen at one point:
// the request command is computed from the current line state in the cycle the bus grants it,
// so a line lost to another core while waiting simply turns an upgrade into a full read.
module l1d #(
  parameter int AW   = 32,
  parameter int SETS = 64,
  parameter int LW   = 3,                     // log2(words per line)
  parameter int MESI = 1,
  parameter int C2C  = 1,                     // clean exclusive owners supply data too
  parameter int IS   = $clog2(SETS),
  parameter int LA   = AW - LW - 2,           // line address width
  parameter int TW   = LA - IS
) (
  input  logic          clk, rst,
  // operation from the load/store unit, captured when rq_valid && rq_ready
  input  logic          rq_valid,
  output logic          rq_ready,
  input  logic [AW-1:0] rq_addr,
  input  logic [31:0]   rq_wdata,             // stores: byte lanes already in place
  input  logic [3:0]    rq_be,
  input  logic          rq_store, rq_amo, rq_unc,
  input  logic [4:0]    rq_amo_op,
  output logic          done,                 // one-cycle pulse, rdata valid with it
  output logic [31:0]   rdata,
  // bus request
  output logic          b_req,
  output logic [2:0]    b_cmd,
  output logic [AW-1:0] b_addr,
  input  logic          b_gnt,
  input  logic          b_rvalid,             // refill data
  input  logic [31:0]   b_rdata,
  input  logic          b_done, b_shared,
  output logic [31:0]   b_iodata,
  output logic [3:0]    b_iobe,
  // snoop port
  input  logic          s_valid,              // high until every cache acknowledged
  input  logic [2:0]    s_cmd,
  input  logic [LA-1:0] s_line,
  output logic          s_ack,                // one-cycle pulse
  output logic          s_had, s_dirty, s_sup, // valid with s_ack; s_sup: line data follows
  // line data out: snoop supply or write-back
  output logic          o_valid,
  output logic [31:0]   o_data,
  // observation, for checkers only
  output logic          p_valid, p_write,
  output logic [AW-1:0] p_addr,
  output logic [31:0]   p_wdata, p_rdata,
  output logic [3:0]    p_be,
  output logic          ev_snoop_hit
`ifdef FORMAL
  , input  logic [IS-1:0]   fv_set
  , output logic [1:0]      fv_s0, fv_s1
  , output logic [TW-1:0]   fv_t0, fv_t1
  , output logic            fv_store, fv_wait, fv_way, fv_need, fv_snp, fv_evout, fv_snout
  , output logic [LW-1:0]   fv_cnt
  , output logic [LA-1:0]   fv_line
`endif
);
  localparam logic [2:0] RD = 0, RDX = 1, UPG = 2, WB = 3, IORD = 4, IOWR = 5;
  localparam logic [1:0] I = 0, S = 1, E = 2, M = 3;
  typedef enum logic [3:0] {LOOK, AMO, EVICT, EVOUT, REQ, FILL, REREAD, SNOOP, SNOUT, IOREQ, IOWAIT} st_t;
  st_t st, back;

  // ---- current operation ----
  logic          mv, mst, mamo, munc;
  logic [AW-1:0] ma;
  logic [31:0]   mw;
  logic [3:0]    mbe;
  logic [4:0]    mop;
  assign rq_ready = !mv || done;
  always_ff @(posedge clk)
    if (rst) mv <= 0;
    else if (rq_ready) begin
      mv <= rq_valid;
      if (rq_valid) begin
        ma <= rq_addr; mw <= rq_wdata; mbe <= rq_be; mst <= rq_store; mamo <= rq_amo;
        munc <= rq_unc; mop <= rq_amo_op;
      end
    end
  wire is_lr = mamo && mop == 5'h02;
  wire is_sc = mamo && mop == 5'h03;
  wire rmw   = mamo && !is_lr && !is_sc;
  wire need_m = mst || rmw || is_sc;

  // ---- arrays; the tags have a second copy for the snoop port ----
  logic [1:0]    s0 [SETS], s1 [SETS];
  logic [SETS-1:0] lru;
  logic [TW-1:0] tag0 [SETS], tag1 [SETS], stag0 [SETS], stag1 [SETS];
  logic [TW-1:0] t0, t1, st0, st1;
  logic [31:0]   d0, d1, dwd;
  logic [IS+LW-1:0] dra, dwa;
  logic [IS-1:0] tra;
  logic [3:0]    dbe;
  logic          dwe, dww;
  ram_sdp #(.DEPTH(SETS << LW), .BYPASS(1)) data0 (.clk, .raddr(dra), .rdata(d0), .we(dwe && !dww),
    .be(dbe), .waddr(dwa), .wdata(dwd));
  ram_sdp #(.DEPTH(SETS << LW), .BYPASS(1)) data1 (.clk, .raddr(dra), .rdata(d1), .we(dwe && dww),
    .be(dbe), .waddr(dwa), .wdata(dwd));

  wire [IS-1:0] set = ma[LW+2 +: IS];
  wire [TW-1:0] mtag = ma[AW-1 -: TW];
  wire hit0 = s0[set] != I && t0 == mtag;
  wire hit1 = s1[set] != I && t1 == mtag;
  wire hit  = hit0 || hit1;
  wire [1:0] hst = hit1 ? s1[set] : hit0 ? s0[set] : I;
  wire [31:0] word = hit1 ? d1 : d0;

  logic          way, fresh;
  logic [LW-1:0] cnt;
  logic [31:0]   old;
  logic          resv;
  logic [AW-1:2] resva;
  wire       vway = s0[set] == I ? 1'b0 : s1[set] == I ? 1'b1 : lru[set];
  wire [1:0] wst  = way ? s1[set] : s0[set];          // state of the way being replaced

  // ---- snoop lookup ----
  wire [IS-1:0] sset = s_line[IS-1:0];
  logic s_look, s_seen, s_pend;
  wire  sh0 = s0[sset] != I && st0 == s_line[LA-1 -: TW];
  wire  sh1 = s1[sset] != I && st1 == s_line[LA-1 -: TW];
  wire [1:0] sst = sh1 ? s1[sset] : sh0 ? s0[sset] : I;
  wire  s_inv = s_cmd != RD;
  wire  s_miss = s_look && !(sh0 || sh1);
  logic s_way;

  // ---- operation outcome ----
  wire sc_ok   = resv && resva == ma[AW-1:2];
  wire sc_fail = is_sc && !sc_ok;
  wire snp_now = s_pend && !fresh;                     // give the arrays to the snoop
  wire look    = st == LOOK && mv && !snp_now;
  wire okay    = hit && (!need_m || hst[1]);           // E or M may be written
  wire wr_hit  = look && !munc && okay && (mst || (is_sc && sc_ok));
  wire fin     = look && !munc && ((okay && !rmw) || sc_fail);
  wire amo_wr  = st == AMO;
  wire io_fin  = st == IOWAIT && b_done;
  assign done  = fin || amo_wr || io_fin;

  logic [31:0] amoy;
  always_comb case (mop)
    5'h01:   amoy = mw;
    5'h00:   amoy = old + mw;
    5'h04:   amoy = old ^ mw;
    5'h0C:   amoy = old & mw;
    5'h08:   amoy = old | mw;
    5'h10:   amoy = ($signed(old) < $signed(mw)) ? old : mw;
    5'h14:   amoy = ($signed(old) < $signed(mw)) ? mw : old;
    5'h18:   amoy = (old < mw) ? old : mw;
    default: amoy = (old < mw) ? mw : old;
  endcase
  assign rdata = io_fin ? b_rdata : amo_wr ? old : is_sc ? {31'b0, !sc_ok} : word;

  wire fill = st == FILL && b_rvalid;
  wire outs = st == EVOUT || st == SNOUT;
  logic outq, outqw;
  always_comb begin
    dwe = wr_hit || amo_wr || fill;
    dww = fill ? way : hit1;
    dwa = fill ? {set, cnt} : ma[2 +: IS+LW];
    dwd = fill ? b_rdata : amo_wr ? amoy : mw;
    dbe = wr_hit ? (is_sc ? 4'hF : mbe) : 4'hF;
    dra = outs ? {st == EVOUT ? set : sset, cnt} : rq_ready ? rq_addr[2 +: IS+LW] : ma[2 +: IS+LW];
    tra = rq_ready ? rq_addr[LW+2 +: IS] : set;
  end
  wire twe = st == FILL && b_done;
  always_ff @(posedge clk) begin
    if (twe && !way) begin tag0[set] <= mtag; stag0[set] <= mtag; end
    if (twe && way)  begin tag1[set] <= mtag; stag1[set] <= mtag; end
    t0 <= tag0[tra]; t1 <= tag1[tra];
    st0 <= stag0[sset]; st1 <= stag1[sset];
  end

  // ---- bus request: recomputed every cycle until the grant ----
  wire ev_need  = wst == M;                            // a snoop may have cleaned the victim
  wire req_need = !(is_sc && !sc_ok);                  // reservation lost while waiting
  assign b_req  = (st == EVICT && ev_need) || (st == REQ && req_need) || (st == IOREQ);
  assign b_cmd  = st == EVICT ? WB : st == IOREQ ? (mst ? IOWR : IORD) : !need_m ? RD : hit ? UPG : RDX;
  assign b_addr = st == EVICT ? {way ? t1 : t0, set, {(LW+2){1'b0}}} : st == IOREQ ? ma
                                                                    : {ma[AW-1:LW+2], {(LW+2){1'b0}}};
  assign b_iodata = mw;
  assign b_iobe   = mbe;
  assign o_valid = outq;
  assign o_data  = outqw ? d1 : d0;

  // ---- snoop answer ----
  // Clean or dirty exclusive owners send the line; shared copies only report themselves.
  assign s_ack   = s_miss || st == SNOOP;
  assign s_had   = st == SNOOP && sst != I;
  assign s_dirty = st == SNOOP && sst == M;
  wire   sup     = s_cmd != UPG && (sst == M || (sst == E && C2C != 0));
  assign s_sup   = st == SNOOP && sup;
  assign ev_snoop_hit = st == SNOOP;

  always_ff @(posedge clk) begin
    if (rst) begin s_look <= 0; s_seen <= 0; s_pend <= 0; end
    else begin
      s_look <= s_valid && !s_seen;
      s_seen <= s_valid;
      if (s_look && (sh0 || sh1)) s_pend <= 1;
      if (st == SNOOP) s_pend <= 0;
    end
  end

  always_ff @(posedge clk) begin
    outq <= outs; outqw <= st == EVOUT ? way : s_way;
    if (rst) begin
      st <= LOOK; back <= LOOK; lru <= '0; fresh <= 0; resv <= 0; cnt <= 0; outq <= 0; way <= 0;
      for (int k = 0; k < SETS; k++) begin s0[k] <= I; s1[k] <= I; end
    end else begin
      if (done) fresh <= 0;
      case (st)
        LOOK: begin
          if (snp_now) begin st <= SNOOP; back <= REREAD; end
          else if (mv && munc) st <= IOREQ;
          else if (fin) begin
            if (hit) lru[set] <= hit0;
            if (is_lr) begin resv <= 1; resva <= ma[AW-1:2]; end
            if (is_sc) resv <= 0;
            if (wr_hit) begin if (hit1) s1[set] <= M; else s0[set] <= M; end
          end
          else if (look && okay) begin old <= word; st <= AMO; end
          else if (look && hit) begin way <= hit1; st <= REQ; end        // shared, needs ownership
          else if (look) begin way <= vway; st <= EVICT; end
        end
        AMO: begin
          st <= LOOK; lru[set] <= hit0;
          if (hit1) s1[set] <= M; else s0[set] <= M;
        end
        EVICT:                                                          // make the victim way empty
          if (b_gnt) begin st <= EVOUT; cnt <= 0; end
          else if (s_pend) begin st <= SNOOP; back <= EVICT; end
          else if (!ev_need) begin
            if (way) s1[set] <= I; else s0[set] <= I;
            if (resv && resva[AW-1:LW+2] == {way ? t1 : t0, set}) resv <= 0;
            st <= REQ;
          end
        EVOUT: begin
          cnt <= cnt + 1'b1;
          if (&cnt) begin
            if (way) s1[set] <= I; else s0[set] <= I;
            if (resv && resva[AW-1:LW+2] == {way ? t1 : t0, set}) resv <= 0;
            st <= REQ;
          end
        end
        REQ:
          if (b_gnt) begin st <= FILL; cnt <= 0; end
          else if (s_pend) begin st <= SNOOP; back <= REQ; end
          else if (!req_need) st <= REREAD;
        FILL: begin
          if (fill) cnt <= cnt + 1'b1;
          if (b_done) begin
            st <= REREAD; fresh <= 1;
            if (way) s1[set] <= need_m ? M : (b_shared || MESI == 0) ? S : E;
            else     s0[set] <= need_m ? M : (b_shared || MESI == 0) ? S : E;
          end
        end
        REREAD: st <= LOOK;
        SNOOP: begin
          s_way <= sh1; cnt <= 0;
          if (s_inv && resv && resva[AW-1:LW+2] == s_line) resv <= 0;
          st <= sup ? SNOUT : back;
          if (sh1) s1[sset] <= s_inv ? I : S;
          if (sh0) s0[sset] <= s_inv ? I : S;
        end
        SNOUT: begin
          cnt <= cnt + 1'b1;
          if (&cnt) st <= back;
        end
        IOREQ:
          if (b_gnt) st <= IOWAIT;
          else if (s_pend) begin st <= SNOOP; back <= IOREQ; end
        IOWAIT: if (b_done) st <= REREAD;
        default: st <= LOOK;
      endcase
    end
  end

`ifdef FORMAL
  assign fv_s0 = s0[fv_set];
  assign fv_s1 = s1[fv_set];
  assign fv_t0 = tag0[fv_set];
  assign fv_t1 = tag1[fv_set];
  assign fv_store = mst;
  assign fv_wait  = st == FILL;
  assign fv_way   = way;
  assign fv_need  = need_m;
  assign fv_snp   = s_look || s_pend;          // a snoop not answered yet
  assign fv_evout = st == EVOUT;
  assign fv_snout = st == SNOUT;
  assign fv_cnt   = cnt;
  assign fv_line  = ma[AW-1:LW+2];
`endif

  assign p_valid = (fin && !sc_fail) || amo_wr;
  assign p_write = wr_hit || amo_wr;
  assign p_addr  = {ma[AW-1:2], 2'b00};
  assign p_wdata = amo_wr ? amoy : mw;
  assign p_rdata = amo_wr ? old : word;
  assign p_be    = (amo_wr || is_sc) ? 4'hF : mbe;
endmodule

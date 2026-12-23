// SPDX-License-Identifier: MIT
// Load/store unit with a FIFO store buffer, giving each hart the TSO memory model:
// a load may complete before an older store to another address becomes visible, and nothing
// else is reordered. Loads take the newest matching buffered store. FENCE, atomics and device
// accesses wait for the buffer to drain. SB=0 makes stores wait for the cache (sequential
// consistency).
module lsu #(parameter int SB = 4) (
  input  logic        clk, rst,
  // from execute
  input  logic        adv, req,
  input  logic [31:0] addr, wdata,
  input  logic        store, amo, fence,
  input  logic [2:0]  f3,
  input  logic [4:0]  amo_op,
  output logic        busy,
  output logic [31:0] rdata,
  input  logic        flush,
  output logic        flush_done,
  // cache
  output logic        c_valid,
  input  logic        c_ready,
  output logic [31:0] c_addr, c_wdata,
  output logic [3:0]  c_be,
  output logic        c_store, c_amo, c_unc,
  output logic [4:0]  c_amo_op,
  input  logic        c_done,
  input  logic [31:0] c_rdata,
  // observation, for checkers only
  output logic        f_valid,             // a load took its value from the buffer
  output logic [31:0] f_addr, f_data,
  output logic        ev_full
);
  localparam int NE = SB == 0 ? 1 : SB;
  localparam int PW = NE == 1 ? 1 : $clog2(NE);

  // ---- operation in the memory stage ----
  logic        mv, mst, mamo, mfen, issued;
  logic [31:0] ma, mw;
  logic [2:0]  mf3;
  logic [4:0]  mop;

  function automatic logic [3:0] lanes(input logic [1:0] sz, input logic [1:0] a);
    case (sz)
      2'd0:    lanes = 4'b0001 << a;
      2'd1:    lanes = a[1] ? 4'b1100 : 4'b0011;
      default: lanes = 4'b1111;
    endcase
  endfunction
  function automatic logic [31:0] spread(input logic [1:0] sz, input logic [31:0] d);
    case (sz)
      2'd0:    spread = {4{d[7:0]}};
      2'd1:    spread = {2{d[15:0]}};
      default: spread = d;
    endcase
  endfunction
  wire [3:0]  mbe  = lanes(mf3[1:0], ma[1:0]);
  wire [31:0] mdat = spread(mf3[1:0], mw);
  wire        munc = !ma[31];
  wire        mld  = !mst && !mamo && !mfen;
  wire        order = mamo || mfen || munc;          // must see an empty buffer

  // ---- store buffer ----
  logic [NE-1:0]  v;
  logic [31:2]    sa [NE];
  logic [31:0]    sd [NE];
  logic [3:0]     sb [NE];
  logic [PW-1:0]  hd, tl;
  logic           drain;                             // the head is in the cache now
  function automatic logic [PW-1:0] inc(input logic [PW-1:0] p);
    inc = (p == PW'(NE-1)) ? '0 : p + 1'b1;
  endfunction
  wire empty = v == '0;
  wire full  = v[tl];
  wire push  = mv && mst && !munc && !full && SB != 0;

  // newest matching entry for the held load; any match for the load in execute
  logic        m_hit, x_hit;
  logic [3:0]  h_be;
  logic [31:0] h_d;
  logic [PW-1:0] p;
  always_comb begin
    m_hit = 0; x_hit = 0; h_be = '0; h_d = '0;
    p = hd;
    for (int k = 0; k < NE; k++) begin               // oldest to newest: the last match wins
      if (v[p] && sa[p] == ma[31:2]) begin m_hit = 1; h_be = sb[p]; h_d = sd[p]; end
      if (v[p] && sa[p] == addr[31:2]) x_hit = 1;
      p = inc(p);
    end
    if (mv && mst && ma[31:2] == addr[31:2]) x_hit = 1;
  end
  wire fwd = mv && mld && !munc && !issued && m_hit && (h_be & mbe) == mbe;

  // ---- one cache port: held operation, then the load in execute, then the buffer ----
  wire hold_go = mv && !issued && !mfen && (order ? empty : mld ? !m_hit : SB == 0);
  wire x_ld    = req && adv && !store && !amo && !fence && addr[31];
  wire ex_go   = !hold_go && x_ld && !x_hit;
  wire [PW-1:0] nx = drain ? inc(hd) : hd;
  wire dr_go   = !hold_go && !ex_go && v[nx] && !(drain && nx == hd);
  assign c_valid  = hold_go || ex_go || dr_go;
  assign c_addr   = hold_go ? ma : ex_go ? addr : {sa[nx], 2'b00};
  assign c_wdata  = hold_go ? (mamo ? mw : mdat) : sd[nx];
  assign c_be     = hold_go ? mbe : ex_go ? lanes(f3[1:0], addr[1:0]) : sb[nx];
  assign c_store  = hold_go ? mst : !ex_go;
  assign c_amo    = hold_go && mamo;
  assign c_unc    = hold_go && munc;
  assign c_amo_op = mop;

  wire mine = issued && c_done && !drain;            // the finishing cache operation is ours
  assign busy = mv && !(push || fwd || (mfen && empty) || mine);

  always_ff @(posedge clk) begin
    if (rst) begin mv <= 0; issued <= 0; v <= '0; hd <= '0; tl <= '0; drain <= 0; end
    else begin
      if (adv) begin
        mv <= req; ma <= addr; mw <= wdata; mst <= store; mamo <= amo; mfen <= fence; mf3 <= f3; mop <= amo_op;
        issued <= ex_go && c_ready;
      end else if (hold_go && c_ready) issued <= 1;
      if (push) begin v[tl] <= 1; sa[tl] <= ma[31:2]; sd[tl] <= mdat; sb[tl] <= mbe; tl <= inc(tl); end
      if (drain && c_done) begin v[hd] <= 0; hd <= inc(hd); end
      if (c_ready) drain <= dr_go;
    end
  end
  assign flush_done = empty;
  assign ev_full = mv && mst && !munc && full && SB != 0;

  // ---- load result ----
  logic [31:0] raw, sh;
  assign raw = fwd ? h_d : c_rdata;
  always_comb begin
    sh = raw >> {ma[1:0], 3'b000};
    case (mf3)
      3'd0:    rdata = {{24{sh[7]}}, sh[7:0]};
      3'd1:    rdata = {{16{sh[15]}}, sh[15:0]};
      3'd4:    rdata = {24'b0, sh[7:0]};
      3'd5:    rdata = {16'b0, sh[15:0]};
      default: rdata = raw;
    endcase
  end
  assign f_valid = fwd && adv;
  assign f_addr = ma;
  assign f_data = raw;
  wire _unused = &{1'b0, flush};
endmodule

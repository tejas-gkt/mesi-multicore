// SPDX-License-Identifier: MIT
// Two-way set-associative instruction cache with 32-byte lines and LRU replacement.
// Arrays are read with next_pc; the instruction for that address is valid one cycle later.
module icache #(
  parameter int SETS = 64,
  parameter int IS   = $clog2(SETS),
  parameter int TW   = 27 - IS
) (
  input  logic        clk, rst,
  input  logic [31:0] next_pc,
  input  logic        kill,            // redirect in this cycle: do not start a miss
  input  logic        inval,           // fence.i
  output logic        valid,
  output logic [31:0] insn,
  output logic        ev_miss,
  output logic        ar_valid,
  output logic [31:0] ar_addr,
  input  logic        ar_ready,
  input  logic        r_valid, r_last,
  input  logic [31:0] r_data
);
  typedef enum logic [1:0] {LOOK, REQ, FILL, REREAD} st_t;
  st_t st;
  logic [31:2]     pc;
  logic [31:5]     maddr;
  logic [SETS-1:0] v0, v1, lru;       // lru: way to replace next
  logic            way, poison;
  logic [2:0]      cnt;
  logic [TW-1:0]   t0, t1;
  logic [31:0]     d0, d1;

  wire [IS-1:0] set  = pc[5 +: IS];
  wire [IS-1:0] mset = maddr[5 +: IS];
  wire hit0 = v0[set] && t0 == pc[31 -: TW];
  wire hit1 = v1[set] && t1 == pc[31 -: TW];
  assign valid    = st == LOOK && (hit0 || hit1);
  assign insn     = hit1 ? d1 : d0;
  assign ar_valid = st == REQ;
  assign ar_addr  = {maddr, 5'b0};
  assign ev_miss  = st == REQ && ar_ready;

  wire fill = st == FILL && r_valid;
  wire last = fill && r_last;
  ram_sdp #(.DEPTH(SETS*8)) data0 (.clk, .raddr(next_pc[2 +: IS+3]), .rdata(d0),
    .we(fill && !way), .be(4'hF), .waddr({mset, cnt}), .wdata(r_data));
  ram_sdp #(.DEPTH(SETS*8)) data1 (.clk, .raddr(next_pc[2 +: IS+3]), .rdata(d1),
    .we(fill && way), .be(4'hF), .waddr({mset, cnt}), .wdata(r_data));
  logic [TW-1:0] tag0 [SETS], tag1 [SETS];
  always_ff @(posedge clk) begin
    if (last && !way) tag0[mset] <= maddr[31 -: TW];
    if (last && way)  tag1[mset] <= maddr[31 -: TW];
    t0 <= tag0[next_pc[5 +: IS]];
    t1 <= tag1[next_pc[5 +: IS]];
  end

  wire vway = !v0[set] ? 1'b0 : !v1[set] ? 1'b1 : lru[set];
  always_ff @(posedge clk) begin
    pc <= next_pc[31:2];
    if (rst) begin st <= LOOK; v0 <= '0; v1 <= '0; lru <= '0; poison <= 0; end
    else begin
      case (st)
        LOOK: if (hit0 || hit1) lru[set] <= hit0;
              else if (!kill && !inval) begin
                st <= REQ; maddr <= pc[31:5]; way <= vway; cnt <= 0; poison <= 0;
                if (vway) v1[set] <= 0; else v0[set] <= 0;
              end
        REQ:  if (ar_ready) st <= FILL;
        FILL: if (r_valid) begin
                cnt <= cnt + 1'b1;
                if (r_last) begin
                  st <= REREAD;
                  if (!poison && !inval) begin
                    if (way) v1[mset] <= 1; else v0[mset] <= 1;
                  end
                end
              end
        REREAD: st <= LOOK;
      endcase
      if (inval) begin v0 <= '0; v1 <= '0; poison <= 1; end
    end
  end
endmodule

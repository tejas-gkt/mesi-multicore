// SPDX-License-Identifier: MIT
// Simple dual-port RAM, one clocked read port and one byte-enabled write port.
// With BYPASS=1 a read of the word being written returns the new bytes.
module ram_sdp #(
  parameter int DEPTH  = 512,
  parameter int W      = 32,
  parameter int BYPASS = 0,
  parameter int AW     = $clog2(DEPTH)
) (
  input  logic            clk,
  input  logic [AW-1:0]   raddr,
  output logic [W-1:0]    rdata,
  input  logic            we,
  input  logic [W/8-1:0]  be,
  input  logic [AW-1:0]   waddr,
  input  logic [W-1:0]    wdata
);
  logic [W-1:0] mem [DEPTH];
  logic [W-1:0] q;
  always_ff @(posedge clk) begin
    for (int b = 0; b < W/8; b++) if (we && be[b]) mem[waddr][8*b +: 8] <= wdata[8*b +: 8];
    q <= mem[raddr];
  end
  generate if (BYPASS != 0) begin : g_byp
    logic [W/8-1:0] hit;
    logic [W-1:0]   d;
    always_ff @(posedge clk) begin
      hit <= (we && waddr == raddr) ? be : '0;
      d   <= wdata;
    end
    always_comb for (int b = 0; b < W/8; b++) rdata[8*b +: 8] = hit[b] ? d[8*b +: 8] : q[8*b +: 8];
  end else begin : g_raw
    assign rdata = q;
  end endgenerate
endmodule

// SPDX-License-Identifier: MIT
// RV32M. Multiply: 3 cycles, registered in and out for a DSP block.
// Divide: radix-2 restoring, 34 cycles. `go` stays high until `done`; dropping it aborts.
module muldiv (
  input  logic        clk, rst,
  input  logic        go, take,       // take: the pipeline consumed the result
  input  logic [2:0]  op,
  input  logic [31:0] a, b,
  output logic        done,
  output logic [31:0] y
);
  logic [1:0]  mst;
  logic signed [32:0] ma, mb;
  logic [63:0] prod;
  logic        run, dfin;
  logic [5:0]  cnt;
  logic [31:0] quo, rem, dvs;
  logic        nq, nr;
  wire is_div = op[2];
  wire sgn    = !op[0];
  wire [32:0] sub = {rem, quo[31]} - {1'b0, dvs};

  /* verilator lint_off WIDTHEXPAND */
  always_ff @(posedge clk) begin
    ma   <= {(op == 1 || op == 2) && a[31], a};
    mb   <= {op == 1 && b[31], b};
    prod <= 64'(ma * mb);
  end
  /* verilator lint_on WIDTHEXPAND */
  always_ff @(posedge clk) begin
    if (rst || !go || take) begin mst <= 0; run <= 0; dfin <= 0; end
    else if (!is_div) begin
      if (mst != 2) mst <= mst + 1'b1;
    end else if (!run && !dfin) begin
      run <= 1; cnt <= 6'd32; rem <= 0;
      quo <= (sgn && a[31]) ? -a : a;
      dvs <= (sgn && b[31]) ? -b : b;
      nq  <= sgn && (a[31] ^ b[31]) && b != 0;
      nr  <= sgn && a[31];
    end else if (run) begin
      if (cnt == 0) begin
        run <= 0; dfin <= 1;
        if (nq) quo <= -quo;
        if (nr) rem <= -rem;
      end else begin
        cnt <= cnt - 1'b1;
        rem <= sub[32] ? {rem[30:0], quo[31]} : sub[31:0];
        quo <= {quo[30:0], !sub[32]};
      end
    end
  end
  assign done = is_div ? dfin : mst == 2;
  assign y = is_div ? (op[1] ? rem : quo) : (op == 0 ? prod[31:0] : prod[63:32]);
endmodule

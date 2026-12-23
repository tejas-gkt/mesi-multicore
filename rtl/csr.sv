// SPDX-License-Identifier: MIT
// Machine-mode CSRs, trap state and performance counters.
module csr #(parameter int HARTID = 0) (
  input  logic        clk, rst,
  input  logic        en, wr,             // access commits; wr: the instruction writes
  input  logic [11:0] addr,
  input  logic [1:0]  op,                 // funct3[1:0]: 1 write, 2 set, 3 clear
  input  logic [31:0] src,
  output logic [31:0] rdata,
  output logic        illegal,
  input  logic        trap, mret, retire,
  input  logic [31:0] trap_pc, trap_cause, trap_val,
  output logic [31:0] trap_vec, epc,
  output logic        irq,
  output logic [3:0]  irq_code,
  input  logic        irq_timer, irq_soft, irq_ext,
  input  logic [5:0]  events              // mhpmcounter3..8 increments
);
  logic        mie, mpie;
  logic [2:0]  ie;                        // {ext, timer, soft}
  logic [31:0] mtvec, mepc, mcause, mtval, mscratch;
  logic [63:0] cycle, instret;
  logic [31:0] hpm [6];
  wire  [2:0]  ip = {irq_ext, irq_timer, irq_soft};
  wire  [2:0]  pend = ip & ie;
  assign irq = mie && pend != 0;
  assign irq_code = pend[2] ? 4'd11 : pend[0] ? 4'd3 : 4'd7;
  assign epc = mepc;
  assign trap_vec = (mtvec[0] && trap_cause[31]) ? {mtvec[31:2], 2'b0} + {26'b0, trap_cause[3:0], 2'b0}
                                                 : {mtvec[31:2], 2'b0};
  function automatic logic [31:0] iemap(input logic [2:0] b);
    iemap = {20'b0, b[2], 3'b0, b[1], 3'b0, b[0], 3'b0};
  endfunction

  logic known;
  wire [2:0] hi = addr[2:0] - 3'd3;       // hpm index for 3..8
  always_comb begin
    known = 1; rdata = 0;
    case (addr)
      12'h300: rdata = {19'b0, 2'b11, 3'b0, mpie, 3'b0, mie, 3'b0};
      12'h301: rdata = 32'h4000_1101;     // RV32IMA
      12'h304: rdata = iemap(ie);
      12'h305: rdata = mtvec;
      12'h306, 12'h310, 12'h320: rdata = 0;
      12'h340: rdata = mscratch;
      12'h341: rdata = mepc;
      12'h342: rdata = mcause;
      12'h343: rdata = mtval;
      12'h344: rdata = iemap(ip);
      12'hB00, 12'hC00: rdata = cycle[31:0];
      12'hB80, 12'hC80: rdata = cycle[63:32];
      12'hB02, 12'hC02: rdata = instret[31:0];
      12'hB82, 12'hC82: rdata = instret[63:32];
      12'hB03, 12'hB04, 12'hB05, 12'hB06, 12'hB07, 12'hB08,
      12'hC03, 12'hC04, 12'hC05, 12'hC06, 12'hC07, 12'hC08: rdata = hpm[hi];
      12'hF11, 12'hF12, 12'hF13, 12'hF15: rdata = 0;
      12'hF14: rdata = HARTID;
      default: known = (addr >= 12'h323 && addr <= 12'h33F) || (addr >= 12'hB09 && addr <= 12'hB1F) ||
                       (addr >= 12'hC09 && addr <= 12'hC1F) || (addr >= 12'hB83 && addr <= 12'hB9F) ||
                       (addr >= 12'hC83 && addr <= 12'hC9F);
    endcase
  end
  assign illegal = !known || (wr && addr[11:10] == 2'b11);

  wire [31:0] nv = op == 1 ? src : op == 2 ? (rdata | src) : (rdata & ~src);
  wire w = en && wr;
  always_ff @(posedge clk) begin
    if (rst) begin
      mie <= 0; mpie <= 0; ie <= 0; mtvec <= 0; mepc <= 0; mcause <= 0; mtval <= 0; mscratch <= 0;
      cycle <= 0; instret <= 0;
      for (int i = 0; i < 6; i++) hpm[i] <= 0;
    end else begin
      cycle <= cycle + 1'b1;
      if (retire && !(w && (addr == 12'hB02 || addr == 12'hB82))) instret <= instret + 1'b1;
      for (int i = 0; i < 6; i++) if (events[i]) hpm[i] <= hpm[i] + 1'b1;
      if (trap) begin
        mpie <= mie; mie <= 0; mepc <= trap_pc; mcause <= trap_cause; mtval <= trap_val;
      end else if (mret) begin mie <= mpie; mpie <= 1; end
      else if (w) case (addr)
        12'h300: begin mie <= nv[3]; mpie <= nv[7]; end
        12'h304: ie <= {nv[11], nv[7], nv[3]};
        12'h305: mtvec <= {nv[31:2], 1'b0, nv[0]};
        12'h340: mscratch <= nv;
        12'h341: mepc <= {nv[31:2], 2'b0};
        12'h342: mcause <= nv;
        12'h343: mtval <= nv;
        12'hB00: cycle[31:0] <= nv;
        12'hB80: cycle[63:32] <= nv;
        12'hB02: instret[31:0] <= nv;
        12'hB82: instret[63:32] <= nv;
        12'hB03, 12'hB04, 12'hB05, 12'hB06, 12'hB07, 12'hB08: hpm[hi] <= nv;
        default: ;
      endcase
    end
  end
endmodule

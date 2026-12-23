// SPDX-License-Identifier: MIT
// RV32IMA + Zicsr + Zifencei instruction decoder.
module decoder (
  input  logic [31:0] insn,
  output logic [31:0] imm,
  output logic [3:0]  alu_op,      // {sub/sra, funct3}
  output logic [1:0]  a_sel,       // 0 rs1, 1 pc, 2 zero
  output logic        b_imm,
  output logic        rd_we, use_rs1, use_rs2,
  output logic        is_branch, is_jal, is_jalr, is_load, is_store, is_amo,
  output logic        is_md, is_csr, is_ecall, is_ebreak, is_mret, is_fencei,
  output logic        illegal
);
  wire [6:0] op = insn[6:0];
  wire [2:0] f3 = insn[14:12];
  wire [6:0] f7 = insn[31:25];
  wire [4:0] f5 = insn[31:27];
  wire [31:0] i_imm = {{20{insn[31]}}, insn[31:20]};
  wire [31:0] s_imm = {{20{insn[31]}}, insn[31:25], insn[11:7]};
  wire [31:0] b_im  = {{19{insn[31]}}, insn[31], insn[7], insn[30:25], insn[11:8], 1'b0};
  wire [31:0] u_imm = {insn[31:12], 12'b0};
  wire [31:0] j_imm = {{11{insn[31]}}, insn[31], insn[19:12], insn[20], insn[30:21], 1'b0};

  always_comb begin
    imm = i_imm; alu_op = 4'd0; a_sel = 2'd0; b_imm = 1'b1;
    rd_we = 0; use_rs1 = 0; use_rs2 = 0;
    is_branch = 0; is_jal = 0; is_jalr = 0; is_load = 0; is_store = 0; is_amo = 0;
    is_md = 0; is_csr = 0; is_ecall = 0; is_ebreak = 0; is_mret = 0; is_fencei = 0;
    illegal = 0;
    case (op)
      7'b0110111: begin imm = u_imm; a_sel = 2'd2; rd_we = 1; end                       // LUI
      7'b0010111: begin imm = u_imm; a_sel = 2'd1; rd_we = 1; end                       // AUIPC
      7'b1101111: begin imm = j_imm; is_jal = 1; rd_we = 1; end                         // JAL
      7'b1100111: begin is_jalr = 1; rd_we = 1; use_rs1 = 1; illegal = f3 != 0; end     // JALR
      7'b1100011: begin imm = b_im; is_branch = 1; use_rs1 = 1; use_rs2 = 1;
                        illegal = f3[2:1] == 2'b01; end                                // branches
      7'b0000011: begin is_load = 1; rd_we = 1; use_rs1 = 1;
                        illegal = f3 == 3 || f3 > 5; end                               // loads
      7'b0100011: begin imm = s_imm; is_store = 1; use_rs1 = 1; use_rs2 = 1;
                        illegal = f3 > 2; end                                          // stores
      7'b0010011: begin                                                                // OP-IMM
        rd_we = 1; use_rs1 = 1; alu_op = {f3 == 5 && f7[5], f3};
        if (f3 == 1) illegal = f7 != 0;
        if (f3 == 5) illegal = (f7 & 7'h5F) != 0;
      end
      7'b0110011: begin                                                                // OP
        rd_we = 1; use_rs1 = 1; use_rs2 = 1; b_imm = 0; alu_op = {f7[5], f3};
        if (f7 == 7'h01) is_md = 1;
        else if (f7 == 7'h20) illegal = f3 != 0 && f3 != 5;
        else illegal = f7 != 0;
      end
      7'b0101111: begin                                                                // AMO
        imm = 0; is_amo = 1; rd_we = 1; use_rs1 = 1; use_rs2 = 1;
        if (f3 != 2) illegal = 1;
        case (f5)
          5'h02: illegal = f3 != 2 || insn[24:20] != 0;
          5'h03, 5'h01, 5'h00, 5'h04, 5'h0C, 5'h08, 5'h10, 5'h14, 5'h18, 5'h1C: ;
          default: illegal = 1;
        endcase
      end
      7'b0001111: begin is_fencei = f3 == 1; illegal = f3 > 1; end                      // FENCE(.I)
      7'b1110011: begin                                                                // SYSTEM
        if (f3 == 0) begin
          case (insn)
            32'h0000_0073: is_ecall = 1;
            32'h0010_0073: is_ebreak = 1;
            32'h3020_0073: is_mret = 1;
            32'h1050_0073: ;                                                           // WFI = NOP
            default: illegal = 1;
          endcase
        end else if (f3 == 4) illegal = 1;
        else begin is_csr = 1; rd_we = 1; use_rs1 = !f3[2]; end
      end
      default: illegal = 1;
    endcase
    if (insn[1:0] != 2'b11) illegal = 1;
    if (illegal) begin
      rd_we = 0; is_branch = 0; is_jal = 0; is_jalr = 0; is_load = 0; is_store = 0; is_amo = 0;
      is_md = 0; is_csr = 0; is_fencei = 0;
    end
    if (insn[11:7] == 0) rd_we = 0;
  end
endmodule

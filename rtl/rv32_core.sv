// SPDX-License-Identifier: MIT
// Five-stage RV32IMA pipeline: fetch, decode, execute, memory, write-back.
// Branches, CSRs and every trap resolve in execute, so nothing older can still fault
// and traps are precise without a reorder structure. A redirect is registered before it reaches
// fetch, which keeps the branch comparison off the cache address path; a wrong guess costs 3 cycles.
module rv32_core #(
  parameter logic [31:0] RESET_PC = 32'h8000_0000,
  parameter int HARTID = 0,
  parameter int BP_MODE = 3,
  parameter int RAS_EN  = 1,
  parameter int BTB     = 64,
  parameter int PHT     = 512
) (
  input  logic        clk, rst,
  // instruction cache
  output logic [31:0] if_next,
  output logic        if_kill, ic_inval,
  input  logic        if_valid,
  input  logic [31:0] if_insn,
  // data cache
  output logic        dc_adv, dc_req,
  output logic [31:0] dc_addr, dc_wdata,
  output logic        dc_store, dc_amo, dc_fence,
  output logic [2:0]  dc_f3,
  output logic [4:0]  dc_amo_op,
  input  logic        dc_busy,
  input  logic [31:0] dc_rdata,
  output logic        dc_flush,            // fence.i: high until the store buffer is empty
  input  logic        dc_flush_done,
  input  logic        irq_timer, irq_soft, irq_ext,
  input  logic        ev_imiss, ev_dmiss, ev_dwb,
  // retirement trace, one record per cycle, in program order
  output logic        t_valid, t_trap,
  output logic [31:0] t_pc, t_insn, t_wdata, t_cause, t_maddr, t_mdata,
  output logic [4:0]  t_rd,                // 0 when nothing is written
  output logic        t_branch, t_miss
);
  localparam int META_W = 1 + 6 + 8 + $clog2(PHT) + 3;

  logic stall_mem, ex_adv, ex_stall, redirect, id_hold;
  logic [31:0] redir_pc;
  logic        rq;                 // redirect, one cycle later: this is what fetch sees
  logic [31:0] rq_pc;

  // ------------------------------------------------------------ fetch
  logic [31:0] pc, p_target;
  logic        p_taken;
  logic [META_W-1:0] p_meta;
  wire if_fire = if_valid && !id_hold && !rq;
  wire [31:0] p_next = p_taken ? p_target : pc + 32'd4;
  assign if_next = rst ? RESET_PC : rq ? rq_pc : if_fire ? p_next : pc;
  assign if_kill = rq;
  always_ff @(posedge clk) begin
    pc <= if_next; rq <= !rst && redirect; rq_pc <= redir_pc;
  end

  // ------------------------------------------------------------ decode
  logic        d_v;
  logic [31:0] d_pc, d_insn, d_pnext;
  logic [META_W-1:0] d_meta;
  always_ff @(posedge clk)
    if (rst || rq) d_v <= 0;
    else if (!id_hold) begin
      d_v <= if_valid; d_pc <= pc; d_insn <= if_insn; d_pnext <= p_next; d_meta <= p_meta;
    end

  logic [31:0] d_imm;
  logic [3:0]  d_alu;
  logic [1:0]  d_asel;
  logic d_bimm, d_we, d_u1, d_u2, d_br, d_jal, d_jalr, d_ld, d_st, d_am, d_md, d_csr, d_ecall,
        d_ebrk, d_mret, d_fi, d_ill;
  decoder u_dec (.insn(d_insn), .imm(d_imm), .alu_op(d_alu), .a_sel(d_asel), .b_imm(d_bimm),
    .rd_we(d_we), .use_rs1(d_u1), .use_rs2(d_u2), .is_branch(d_br), .is_jal(d_jal), .is_jalr(d_jalr),
    .is_load(d_ld), .is_store(d_st), .is_amo(d_am), .is_md(d_md), .is_csr(d_csr), .is_ecall(d_ecall),
    .is_ebreak(d_ebrk), .is_mret(d_mret), .is_fencei(d_fi), .illegal(d_ill));

  // register file: clocked read, so the address is taken one stage early and re-read on a hold
  logic        w_we;
  logic [4:0]  w_rd;
  logic [31:0] w_data;
  logic [31:0] rf_a, rf_b;
  wire [31:0] rsrc = id_hold ? d_insn : if_insn;
  ram_sdp #(.DEPTH(32), .BYPASS(1)) rf1 (.clk, .raddr(rsrc[19:15]), .rdata(rf_a),
    .we(w_we), .be(4'hF), .waddr(w_rd), .wdata(w_data));
  ram_sdp #(.DEPTH(32), .BYPASS(1)) rf2 (.clk, .raddr(rsrc[24:20]), .rdata(rf_b),
    .we(w_we), .be(4'hF), .waddr(w_rd), .wdata(w_data));
  wire [4:0] d_rs1 = d_insn[19:15], d_rs2 = d_insn[24:20];
  wire [31:0] d_a = d_rs1 == 0 ? 32'd0 : (w_we && w_rd == d_rs1) ? w_data : rf_a;
  wire [31:0] d_b = d_rs2 == 0 ? 32'd0 : (w_we && w_rd == d_rs2) ? w_data : rf_b;

  // ------------------------------------------------------------ execute
  logic        x_vr, x_we, x_bimm, x_br, x_jal, x_jalr, x_ld, x_st, x_am, x_md, x_csr, x_ecall,
               x_ebrk, x_mret, x_fi, x_ill;
  logic [31:0] x_pc, x_insn, x_pnext, x_imm, x_a, x_b;
  logic [3:0]  x_alu;
  logic [1:0]  x_asel;
  logic [4:0]  x_rs1, x_rs2;
  logic [META_W-1:0] x_meta;
  wire         x_v = x_vr && !rq;           // the slot after a redirect is on the wrong path
  // memory stage registers used by forwarding
  logic        m_v, m_we, m_mem;
  logic [4:0]  m_rd;
  logic [31:0] m_res;

  wire load_use = d_v && x_v && x_we && (x_ld || x_am) &&
                  ((d_u1 && d_rs1 == x_insn[11:7]) || (d_u2 && d_rs2 == x_insn[11:7]));
  assign id_hold = d_v && (stall_mem || ex_stall || load_use);

  function automatic logic [31:0] fwd(input logic [4:0] r, input logic [31:0] held);
    fwd = (r != 0 && m_v && m_we && m_rd == r) ? m_res : (r != 0 && w_we && w_rd == r) ? w_data : held;
  endfunction
  wire [31:0] fa = fwd(x_rs1, x_a);
  wire [31:0] fb = fwd(x_rs2, x_b);

  always_ff @(posedge clk) begin
    if (rst) x_vr <= 0;
    else if (stall_mem || ex_stall) begin x_a <= fa; x_b <= fb; end   // keep forwarded values
    else begin
      x_vr <= d_v && !load_use && !rq;
      x_pc <= d_pc; x_insn <= d_insn; x_pnext <= d_pnext; x_meta <= d_meta; x_imm <= d_imm;
      x_a <= d_a; x_b <= d_b; x_rs1 <= d_rs1; x_rs2 <= d_rs2;
      x_alu <= d_alu; x_asel <= d_asel; x_bimm <= d_bimm; x_we <= d_we;
      x_br <= d_br; x_jal <= d_jal; x_jalr <= d_jalr; x_ld <= d_ld; x_st <= d_st; x_am <= d_am;
      x_md <= d_md; x_csr <= d_csr; x_ecall <= d_ecall; x_ebrk <= d_ebrk; x_mret <= d_mret;
      x_fi <= d_fi; x_ill <= d_ill;
    end
  end

  // ALU
  wire [31:0] op_a = x_asel == 1 ? x_pc : x_asel == 2 ? 32'd0 : fa;
  wire [31:0] op_b = x_bimm ? x_imm : fb;
  logic [31:0] alu_y;
  /* verilator lint_off UNUSEDSIGNAL */
  wire [32:0] sra = $signed({x_alu[3] & op_a[31], op_a}) >>> op_b[4:0];
  /* verilator lint_on UNUSEDSIGNAL */
  always_comb case (x_alu[2:0])
    3'd0: alu_y = x_alu[3] ? op_a - op_b : op_a + op_b;
    3'd1: alu_y = op_a << op_b[4:0];
    3'd2: alu_y = {31'b0, $signed(op_a) < $signed(op_b)};
    3'd3: alu_y = {31'b0, op_a < op_b};
    3'd4: alu_y = op_a ^ op_b;
    3'd5: alu_y = sra[31:0];
    3'd6: alu_y = op_a | op_b;
    3'd7: alu_y = op_a & op_b;
  endcase
  wire [31:0] ea = fa + x_imm;                     // load, store and JALR address

  // branches
  logic br_t;
  always_comb case (x_insn[14:12])
    3'd0: br_t = fa == fb;
    3'd1: br_t = fa != fb;
    3'd4: br_t = $signed(fa) < $signed(fb);
    3'd5: br_t = $signed(fa) >= $signed(fb);
    3'd6: br_t = fa < fb;
    default: br_t = fa >= fb;
  endcase
  wire        x_cti   = x_br || x_jal || x_jalr;
  wire        x_taken = x_jal || x_jalr || (x_br && br_t);
  wire [31:0] x_tgt   = x_jalr ? {ea[31:1], 1'b0} : x_pc + x_imm;
  wire [31:0] x_pc4   = x_pc + 32'd4;
  wire [31:0] x_npc   = x_taken ? x_tgt : x_pc4;

  // multiply and divide
  logic md_done;
  logic [31:0] md_y;
  logic trap;
  muldiv u_md (.clk, .rst, .go(x_v && x_md && !take_irq), .take(md_done && !stall_mem), .op(x_insn[14:12]),
               .a(fa), .b(fb), .done(md_done), .y(md_y));

  // CSRs and traps
  logic [31:0] csr_r, tvec, mepc, cause, tval;
  logic        csr_ill, irq;
  logic [3:0]  irq_code;
  wire x_fen  = x_insn[6:0] == 7'b0001111 && !x_fi;      // FENCE occupies the memory stage
  wire x_mem  = x_ld || x_st || x_am || x_fen;
  wire mis    = x_mem && !x_fen && ((x_insn[13:12] == 1 && ea[0]) || (x_insn[13:12] == 2 && ea[1:0] != 0));
  wire amo_io = x_am && !ea[31];                   // atomics are only supported in cached memory
  wire bad_t  = x_taken && x_tgt[1];
  wire csr_w  = x_insn[13:12] == 1 || x_rs1 != 0;
  logic fi_busy;
  wire take_irq = irq && !fi_busy;
  always_comb begin
    trap = 1; cause = 0; tval = 0;
    if (take_irq) cause = {1'b1, 27'b0, irq_code};
    else if (x_ill || (x_csr && csr_ill)) begin cause = 2; tval = x_insn; end
    else if (bad_t)  begin cause = 0; tval = x_tgt; end
    else if (x_ecall) cause = 11;
    else if (x_ebrk) begin cause = 3; tval = x_pc; end
    else if (mis)    begin cause = x_ld || (x_am && x_insn[31:27] == 5'h02) ? 4 : 6; tval = ea; end
    else if (amo_io) begin cause = x_insn[31:27] == 5'h02 ? 5 : 7; tval = ea; end
    else trap = 0;
  end
  wire x_trap = x_v && !stall_mem && trap;
  csr #(.HARTID(HARTID)) u_csr (.clk, .rst, .en(ex_adv && x_csr), .wr(csr_w), .addr(x_insn[31:20]),
    .op(x_insn[13:12]), .src(x_insn[14] ? {27'b0, x_rs1} : fa), .rdata(csr_r), .illegal(csr_ill),
    .trap(x_trap), .mret(ex_adv && x_mret), .retire(ex_adv),
    .trap_pc(x_pc), .trap_cause(cause), .trap_val(tval), .trap_vec(tvec), .epc(mepc),
    .irq(irq), .irq_code(irq_code), .irq_timer, .irq_soft, .irq_ext,
    .events({!stall_mem && !ex_stall && load_use, ev_dwb, ev_dmiss, ev_imiss,
             ex_adv && x_cti && redirect, ex_adv && x_cti}));

  // fence.i: wait for the memory stage and the store buffer, then drop instruction lines.
  // Instruction fetches are coherent reads, so dirty data need not be written back first.
  assign dc_flush = x_v && x_fi && !take_irq && !m_v;
  assign ic_inval = dc_flush && dc_flush_done;
  always_ff @(posedge clk) fi_busy <= !rst && dc_flush && !dc_flush_done;

  assign stall_mem = m_v && m_mem && dc_busy;
  assign ex_stall  = x_v && !take_irq && ((x_md && !md_done) || (x_fi && !(dc_flush && dc_flush_done)));
  assign ex_adv    = x_v && !trap && !stall_mem && !ex_stall;
  wire   miss      = x_npc != x_pnext;
  assign redirect  = x_trap || (ex_adv && (miss || x_mret || x_fi));
  assign redir_pc  = x_trap ? tvec : x_mret ? mepc : x_npc;

  wire link_rd  = x_insn[11:7] == 1 || x_insn[11:7] == 5;
  wire link_rs1 = x_rs1 == 1 || x_rs1 == 5;
  logic r_valid, r_br, r_jump, r_call, r_ret, r_taken;
  logic [31:0] r_pc, r_tgt;
  logic [META_W-1:0] r_meta;
  always_ff @(posedge clk) begin
    r_valid <= !rst && (x_trap || ex_adv);
    r_br    <= x_br && !x_trap;
    r_jump  <= (x_jal || x_jalr) && !x_trap;
    r_call  <= (x_jal || x_jalr) && link_rd && !x_trap;
    r_ret   <= x_jalr && link_rs1 && !link_rd && !x_trap;
    r_taken <= x_taken && !x_trap;
    r_pc <= x_pc; r_tgt <= x_tgt; r_meta <= x_meta;
  end
  bpred #(.MODE(BP_MODE), .RAS_EN(RAS_EN), .BTB(BTB), .PHT(PHT)) u_bp (.clk, .rst, .next_pc(if_next),
    .pc, .fire(if_fire), .p_taken, .p_target, .p_meta,
    .r_valid, .r_miss(rq), .r_pc, .r_target(r_tgt), .r_branch(r_br), .r_jump, .r_call, .r_ret,
    .r_taken, .r_meta);

  assign dc_adv = !stall_mem;
  assign dc_req = ex_adv && x_mem;
  assign dc_addr = ea;
  assign dc_wdata = fb;
  assign dc_store = x_st;
  assign dc_amo = x_am;
  assign dc_fence = x_fen;
  assign dc_f3 = x_insn[14:12];
  assign dc_amo_op = x_insn[31:27];

  // ------------------------------------------------------------ memory
  logic        m_trap, m_cti, m_miss;
  logic [31:0] m_pc, m_insn, m_ea, m_sd;
  always_ff @(posedge clk)
    if (rst) begin m_v <= 0; m_trap <= 0; end
    else if (!stall_mem) begin
      m_v <= ex_adv; m_trap <= x_trap; m_we <= x_we; m_mem <= x_mem; m_rd <= x_insn[11:7];
      m_res <= x_trap ? cause : x_md ? md_y : x_csr ? csr_r : (x_jal || x_jalr) ? x_pc4 : alu_y;
      m_pc <= x_pc; m_insn <= x_insn; m_ea <= ea; m_sd <= fb;
      m_cti <= x_cti; m_miss <= x_cti && miss;
    end

  // ------------------------------------------------------------ write-back
  always_ff @(posedge clk)
    if (rst) begin t_valid <= 0; t_trap <= 0; w_we <= 0; end
    else begin
      t_valid <= m_v && !stall_mem; t_trap <= m_trap && !stall_mem;
      w_we <= m_v && !stall_mem && m_we; w_rd <= m_rd;
      w_data <= m_mem ? dc_rdata : m_res;
      t_pc <= m_pc; t_insn <= m_insn; t_cause <= m_res; t_maddr <= m_ea; t_mdata <= m_sd;
      t_branch <= m_cti; t_miss <= m_miss;
    end
  assign t_rd = w_we ? w_rd : 5'd0;
  assign t_wdata = w_data;
endmodule

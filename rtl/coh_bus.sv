// SPDX-License-Identifier: MIT
// Coherence point: grants one line transaction at a time, snoops every other data cache,
// and moves the line from its owner or from memory. Ports 0..N-1 are data caches and
// N..2N-1 instruction caches, which read coherently but are not snooped.
//
//   RD    read; owner downgrades to shared, a dirty line is also written to memory
//   RDX   read for ownership; every other copy is invalidated, dirty data moves cache to cache
//   UPG   shared to modified, no data
//   WB    write back a dirty victim
//   IORD, IOWR   single uncached word
//
// C2C=0 is the baseline without cache-to-cache transfer: a dirty owner first writes memory,
// then the requester reads memory.
module coh_bus #(
  parameter int N   = 2,
  parameter int AW  = 32,
  parameter int LW  = 3,
  parameter int C2C = 1,
  parameter int LA  = AW - LW - 2,
  parameter int P   = 2 * N,
  parameter int PW  = $clog2(P)
) (
  input  logic              clk, rst,
  input  logic [P-1:0]      req,
  input  logic [P*3-1:0]    cmd,
  input  logic [P*AW-1:0]   addr,
  input  logic [P*32-1:0]   iodata,
  input  logic [P*4-1:0]    iobe,
  output logic [P-1:0]      gnt,
  output logic [P-1:0]      rvalid,           // refill data for one port
  output logic [31:0]       rdata,
  output logic              rlast,
  output logic [P-1:0]      done,
  output logic              shared,
  output logic [N-1:0]      s_valid,
  output logic [2:0]        s_cmd,
  output logic [LA-1:0]     s_line,
  input  logic [N-1:0]      s_ack, s_had, s_dirty, s_sup,
  input  logic [N-1:0]      o_valid,
  input  logic [N*32-1:0]   o_data,
  // memory master, AXI-style channels
  output logic              arvalid,
  input  logic              arready,
  output logic [AW-1:0]     araddr,
  output logic              arline,
  input  logic              mrvalid, mrlast,
  input  logic [31:0]       mrdata,
  output logic              awvalid,
  input  logic              awready,
  output logic [AW-1:0]     awaddr,
  output logic              awline,
  output logic              wvalid, wlast,
  input  logic              wready,
  output logic [31:0]       wdata,
  output logic [3:0]        wstrb,
  input  logic              bvalid,
  output logic [4:0]        ev                // {memory read, cache-to-cache, invalidating, upgrade, any}
`ifdef FORMAL
  , output logic            fv_idle, fv_snp, fv_owner, fv_wbin
  , output logic [PW-1:0]   fv_who
  , output logic [2:0]      fv_c
  , output logic [N-1:0]    fv_acked
  , output logic            fv_sh, fv_sup
  , output logic [LW-1:0]   fv_icnt
`endif
);
  localparam logic [2:0] RD = 0, RDX = 1, UPG = 2, WB = 3, IORD = 4, IOWR = 5;
  typedef enum logic [2:0] {IDLE, SNP, OWNER, FLUSHW, MEMRD, MEMDATA, WBIN, IOW} st_t;
  st_t st;

  // ---- round-robin choice ----
  logic [PW-1:0] last, pick, who;
  logic any;
  always_comb begin
    pick = '0; any = 0;
    for (int j = P-1; j >= 0; j--) if (req[j]) begin pick = PW'(j); any = 1; end
    for (int j = P-1; j >= 0; j--) if (req[j] && PW'(j) > last) pick = PW'(j);
  end
  wire [2:0]    pcmd  = cmd[pick*3 +: 3];
  wire [AW-1:0] paddr = addr[pick*AW +: AW];

  // ---- write buffer: one line or one device word, drained in the background ----
  logic          wbusy, bp, awp, wp, wline, wgo;
  logic [AW-1:0] waddr;
  logic [LW-1:0] wcnt, icnt;
  logic [31:0]   lbuf [1 << LW];
  logic [3:0]    wbe;

  logic [2:0]    c;
  logic [AW-1:0] a;
  logic [N-1:0]  acked;
  logic          sh, dirty, sup;
  // Writes use the buffer, so they wait for it. A read of the line still in it waits too.
  wire writes = pcmd == WB || pcmd == IOWR || pcmd == RD || (C2C == 0 && pcmd == RDX);
  wire clash  = wgo || (wbusy && (writes || pcmd == IORD || waddr[AW-1:LW+2] == paddr[AW-1:LW+2]));
  wire go     = st == IDLE && any && !clash;
  always_comb begin gnt = '0; gnt[pick] = go; end

  wire [N-1:0] self  = N'(P'(1) << who);
  wire [N-1:0] acks  = acked | s_ack | self;
  assign s_valid = (st == SNP) ? ~self : '0;
  assign s_cmd   = c;
  assign s_line  = a[AW-1:LW+2];

  logic [31:0] od;
  always_comb begin
    od = '0;
    for (int k = 0; k < N; k++) if (o_valid[k]) od = od | o_data[k*32 +: 32];
  end
  wire ov = |o_valid;
  wire fwd = st == OWNER && ov && C2C != 0;
  wire mem = st == MEMDATA && mrvalid;
  wire oend = ov && (&icnt);
  wire upg_done = st == SNP && c == UPG && &acks;
  assign rdata  = st == OWNER ? od : mrdata;
  assign rlast  = st == OWNER ? &icnt : mrlast;
  always_comb begin
    rvalid = '0; rvalid[who] = fwd || (mem && c != IORD);
    done = '0;   done[who]   = upg_done || (fwd && oend) || (mem && mrlast) || (st == IOW && bvalid);
  end
  assign shared = sh;

  always_ff @(posedge clk) begin
    wgo <= 0;
    if (rst) begin
      st <= IDLE; last <= '0; acked <= '0; sh <= 0; dirty <= 0; sup <= 0; icnt <= '0; who <= '0; c <= RD;
    end else case (st)
      IDLE: if (go) begin
        c <= pcmd; a <= paddr; who <= pick; last <= pick;
        acked <= '0; sh <= 0; dirty <= 0; sup <= 0; icnt <= '0;
        wbe <= iobe[pick*4 +: 4];
        case (pcmd)
          WB:      st <= WBIN;
          IORD:    st <= MEMRD;
          IOWR:    begin st <= IOW; wgo <= 1; end
          default: st <= SNP;
        endcase
      end
      SNP: begin
        acked <= acked | s_ack;
        sh    <= sh | (|(s_ack & s_had));
        dirty <= dirty | (|(s_ack & s_dirty));
        sup   <= sup | (|(s_ack & s_sup));
        if (&acks) begin
          if (c == UPG) st <= IDLE;
          else st <= (sup || |(s_ack & s_sup)) ? OWNER : MEMRD;
        end
      end
      OWNER: if (ov) begin
        icnt <= icnt + 1'b1;
        if (oend) begin
          wgo <= dirty && (c == RD || C2C == 0);
          st  <= (C2C != 0) ? IDLE : FLUSHW;
        end
      end
      FLUSHW: if (!wgo && !wbusy) st <= MEMRD;
      MEMRD: if (arready) st <= MEMDATA;
      MEMDATA: if (mrvalid && mrlast) st <= IDLE;
      WBIN: if (ov) begin
        icnt <= icnt + 1'b1;
        if (oend) begin wgo <= 1; st <= IDLE; end
      end
      IOW: if (bvalid) st <= IDLE;
      default: st <= IDLE;
    endcase
  end

  always_ff @(posedge clk) begin
    if (go && pcmd == IOWR) lbuf[0] <= iodata[pick*32 +: 32];
    else if (ov && (c != RDX || C2C == 0)) lbuf[icnt] <= od;
    if (rst) begin awp <= 0; wp <= 0; wcnt <= '0; wline <= 0; bp <= 0; end
    else begin
      if (wgo) begin awp <= 1; wp <= 1; bp <= 1; wcnt <= '0; wline <= c != IOWR; waddr <= a; end
      if (awp && awready) awp <= 0;
      if (wp && wready) begin wcnt <= wcnt + 1'b1; if (wlast) wp <= 0; end
      if (bvalid) bp <= 0;
    end
  end
`ifdef FORMAL
  assign fv_idle  = st == IDLE;
  assign fv_snp   = st == SNP;
  assign fv_owner = st == OWNER;
  assign fv_wbin  = st == WBIN;
  assign fv_who   = who;
  assign fv_c     = c;
  assign fv_acked = acked;
  assign fv_sh    = sh;
  assign fv_sup   = sup;
  assign fv_icnt  = icnt;
`endif
  assign wbusy   = bp || wgo;
  assign arvalid = st == MEMRD;
  assign araddr  = a;
  assign arline  = c != IORD;
  assign awvalid = awp;
  assign awaddr  = waddr;
  assign awline  = wline;
  assign wvalid  = wp;
  assign wlast   = !wline || &wcnt;
  assign wdata   = lbuf[wcnt];
  assign wstrb   = wline ? 4'hF : wbe;
  assign ev = {arvalid && arready && arline, fwd && oend, go && (pcmd == RDX || pcmd == UPG), go && pcmd == UPG, go};
endmodule

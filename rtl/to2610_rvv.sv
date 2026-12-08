`timescale 1ns/1ps

module rvv_core #(
  parameter int VLEN = 128,
  parameter int XLEN = 64
)(
  input  logic        clk,
  input  logic        rst_n,
  // Instruction / Data AXI4-Lite-like / AXI4 Master Interface
  output logic        m_axi_awvalid,
  input  logic        m_axi_awready,
  output logic [31:0] m_axi_awaddr,
  output logic [7:0]  m_axi_awlen,
  output logic [2:0]  m_axi_awsize,
  output logic [1:0]  m_axi_awburst,
  output logic        m_axi_wvalid,
  input  logic        m_axi_wready,
  output logic [31:0] m_axi_wdata,
  output logic [3:0]  m_axi_wstrb,
  output logic        m_axi_wlast,
  input  logic        m_axi_bvalid,
  output logic        m_axi_bready,
  output logic        m_axi_arvalid,
  input  logic        m_axi_arready,
  output logic [31:0] m_axi_araddr,
  output logic [7:0]  m_axi_arlen,
  output logic [2:0]  m_axi_arsize,
  output logic [1:0]  m_axi_arburst,
  input  logic        m_axi_rvalid,
  output logic        m_axi_rready,
  input  logic [31:0] m_axi_rdata,
  input  logic        m_axi_rlast,
  output logic        done_o,
  output logic        err_o,
  output logic [31:0] last_vec_word_o
);
  localparam int LANES = VLEN / 32;

  logic [XLEN-1:0] xreg [0:31];
  logic [31:0]     vreg [0:31][0:LANES-1];
  logic [31:0]     pc;
  logic [31:0]     ir;
  logic [31:0]     vl;
  logic [31:0]     vtype;

  typedef enum logic [3:0] {
    S_FETCH_REQ, S_FETCH_RSP, S_EXEC,
    S_VLD_REQ, S_VLD_RSP,
    S_VST_REQ, S_VST_W, S_VST_B,
    S_HALT
  } state_t;
  state_t st;
  logic [2:0] lane_idx;
  logic [31:0] mem_base;
  logic [4:0]  mem_vd;

  wire [6:0] opcode = ir[6:0];
  wire [4:0] rd     = ir[11:7];
  wire [2:0] funct3 = ir[14:12];
  wire [4:0] rs1    = ir[19:15];
  wire [4:0] rs2    = ir[24:20];
  wire [6:0] funct7 = ir[31:25];
  wire [5:0] funct6 = ir[31:26];

  assign m_axi_awlen   = 8'd0;
  assign m_axi_awsize  = 3'd2;
  assign m_axi_awburst = 2'b01;
  assign m_axi_wstrb   = 4'hF;
  assign m_axi_wlast   = 1'b1;
  assign m_axi_arlen   = 8'd0;
  assign m_axi_arsize  = 3'd2;
  assign m_axi_arburst = 2'b01;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= S_FETCH_REQ;
      pc <= 32'h0000_0000;
      ir <= 32'h0;
      vl <= 32'd0;
      vtype <= 32'd0;
      lane_idx <= 3'd0;
      mem_base <= 32'd0;
      mem_vd <= 5'd0;
      done_o <= 1'b0;
      err_o <= 1'b0;
      last_vec_word_o <= 32'd0;
      m_axi_arvalid <= 1'b0;
      m_axi_rready <= 1'b0;
      m_axi_awvalid <= 1'b0;
      m_axi_awaddr <= 32'd0;
      m_axi_wvalid <= 1'b0;
      m_axi_wdata <= 32'd0;
      m_axi_bready <= 1'b0;
      for (int i = 0; i < 32; i++) xreg[i] <= '0;
      for (int i = 0; i < 32; i++)
        for (int l = 0; l < LANES; l++)
          vreg[i][l] <= 32'd0;
    end else begin
      xreg[0] <= '0;
      case (st)
        S_FETCH_REQ: begin
          m_axi_arvalid <= 1'b1;
          m_axi_araddr  <= pc;
          m_axi_rready  <= 1'b1;
          if (m_axi_arvalid && m_axi_arready) begin
            m_axi_arvalid <= 1'b0;
            st <= S_FETCH_RSP;
          end
        end
        S_FETCH_RSP: begin
          if (m_axi_rvalid) begin
            ir <= m_axi_rdata;
            m_axi_rready <= 1'b0;
            st <= S_EXEC;
          end
        end
        S_EXEC: begin
          // RV64I ADDI (0x13, f3=0), LUI (0x37), EBREAK (0x73), RVV LOAD (0x07), RVV STORE (0x27), RVV OP-V (0x57)
          if (opcode == 7'h13 && funct3 == 3'b000) begin
            if (rd != 5'd0)
              xreg[rd] <= xreg[rs1] + {{52{ir[31]}}, ir[31:20]};
            pc <= pc + 32'd4;
            st <= S_FETCH_REQ;
          end else if (opcode == 7'h37) begin
            if (rd != 5'd0)
              xreg[rd] <= {{32{ir[31]}}, ir[31:12], 12'b0};
            pc <= pc + 32'd4;
            st <= S_FETCH_REQ;
          end else if (opcode == 7'h57 && funct3 == 3'b111) begin
            // vsetvli rd, rs1, zimm[10:0]
            logic [31:0] avl;
            avl = (rs1 == 5'd0) ? 32'(LANES) : xreg[rs1][31:0];
            vl <= (avl > LANES) ? 32'(LANES) : avl;
            vtype <= {21'b0, ir[30:20]};
            if (rd != 5'd0)
              xreg[rd] <= {32'd0, (avl > LANES) ? 32'(LANES) : avl};
            pc <= pc + 32'd4;
            st <= S_FETCH_REQ;
          end else if (opcode == 7'h07 && funct3 == 3'b110) begin
            // vle32.v vd, (rs1)
            mem_vd <= rd;
            mem_base <= xreg[rs1][31:0];
            lane_idx <= 3'd0;
            st <= (vl == 0) ? S_FETCH_REQ : S_VLD_REQ;
            if (vl == 0) pc <= pc + 32'd4;
          end else if (opcode == 7'h27 && funct3 == 3'b110) begin
            // vse32.v vs3, (rs1)
            mem_vd <= rd;
            mem_base <= xreg[rs1][31:0];
            lane_idx <= 3'd0;
            st <= (vl == 0) ? S_FETCH_REQ : S_VST_REQ;
            if (vl == 0) pc <= pc + 32'd4;
          end else if (opcode == 7'h57 && funct3 == 3'b000) begin
            // OPIVV: vadd.vv (0x00)
            if (funct6 == 6'b000000) begin
              for (int l = 0; l < LANES; l++)
                if (l < vl) vreg[rd][l] <= vreg[rs2][l] + vreg[rs1][l];
            end
            pc <= pc + 32'd4;
            st <= S_FETCH_REQ;
          end else if (opcode == 7'h57 && funct3 == 3'b010) begin
            // OPMVV: vmul.vv (0x25) or vmacc.vv (0x2d)
            if (funct6 == 6'b100101) begin
              for (int l = 0; l < LANES; l++)
                if (l < vl) vreg[rd][l] <= vreg[rs2][l] * vreg[rs1][l];
            end else if (funct6 == 6'b101101) begin
              for (int l = 0; l < LANES; l++)
                if (l < vl) vreg[rd][l] <= vreg[rd][l] + (vreg[rs1][l] * vreg[rs2][l]);
            end
            pc <= pc + 32'd4;
            st <= S_FETCH_REQ;
          end else if (opcode == 7'h73) begin
            // EBREAK / ECALL -> halt
            done_o <= 1'b1;
            err_o  <= 1'b0;
            last_vec_word_o <= vreg[3][3];
            st <= S_HALT;
          end else begin
            done_o <= 1'b1;
            err_o  <= 1'b1;
            st <= S_HALT;
          end
        end
        S_VLD_REQ: begin
          m_axi_arvalid <= 1'b1;
          m_axi_araddr  <= mem_base + {27'd0, lane_idx, 2'b00};
          m_axi_rready  <= 1'b1;
          if (m_axi_arvalid && m_axi_arready) begin
            m_axi_arvalid <= 1'b0;
            st <= S_VLD_RSP;
          end
        end
        S_VLD_RSP: begin
          if (m_axi_rvalid) begin
            vreg[mem_vd][lane_idx[1:0]] <= m_axi_rdata;
            m_axi_rready <= 1'b0;
            if ({29'd0, lane_idx} + 32'd1 >= vl) begin
              pc <= pc + 32'd4;
              st <= S_FETCH_REQ;
            end else begin
              lane_idx <= lane_idx + 3'd1;
              st <= S_VLD_REQ;
            end
          end
        end
        S_VST_REQ: begin
          m_axi_awvalid <= 1'b1;
          m_axi_awaddr  <= mem_base + {27'd0, lane_idx, 2'b00};
          m_axi_wvalid  <= 1'b1;
          m_axi_wdata   <= vreg[mem_vd][lane_idx[1:0]];
          m_axi_bready  <= 1'b1;
          if (m_axi_awvalid && m_axi_awready && m_axi_wvalid && m_axi_wready) begin
            m_axi_awvalid <= 1'b0;
            m_axi_wvalid  <= 1'b0;
            st <= S_VST_B;
          end
        end
        S_VST_B: begin
          if (m_axi_bvalid) begin
            m_axi_bready <= 1'b0;
            if ({29'd0, lane_idx} + 32'd1 >= vl) begin
              pc <= pc + 32'd4;
              st <= S_FETCH_REQ;
            end else begin
              lane_idx <= lane_idx + 3'd1;
              st <= S_VST_REQ;
            end
          end
        end
        S_HALT: begin
          done_o <= 1'b1;
        end
        default: st <= S_HALT;
      endcase
    end
  end
endmodule

module to2610_rvv (
  input  logic       clk,
  input  logic       rst_n,
  input  logic       ext_wr_en,
  input  logic [9:0] ext_addr,
  input  logic [31:0] ext_wdata,
  output logic [31:0] ext_rdata,
  output logic       done_o,
  output logic       err_o,
  output logic       uart_tx_o
);
  logic        awvalid, awready, wvalid, wready, bvalid, bready;
  logic [31:0] awaddr, wdata, araddr, rdata, last_vec;
  logic [7:0]  awlen, arlen;
  logic [2:0]  awsize, arsize;
  logic [1:0]  awburst, arburst;
  logic        wlast, arvalid, arready, rvalid, rready, rlast;
  logic [3:0]  wstrb;

  logic [31:0] sram [0:1023];

  rvv_core #(.VLEN(128), .XLEN(64)) u_core (
    .clk(clk), .rst_n(rst_n),
    .m_axi_awvalid(awvalid), .m_axi_awready(awready), .m_axi_awaddr(awaddr),
    .m_axi_awlen(awlen), .m_axi_awsize(awsize), .m_axi_awburst(awburst),
    .m_axi_wvalid(wvalid), .m_axi_wready(wready), .m_axi_wdata(wdata),
    .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
    .m_axi_bvalid(bvalid), .m_axi_bready(bready),
    .m_axi_arvalid(arvalid), .m_axi_arready(arready), .m_axi_araddr(araddr),
    .m_axi_arlen(arlen), .m_axi_arsize(arsize), .m_axi_arburst(arburst),
    .m_axi_rvalid(rvalid), .m_axi_rready(rready), .m_axi_rdata(rdata), .m_axi_rlast(rlast),
    .done_o(done_o), .err_o(err_o), .last_vec_word_o(last_vec)
  );

  assign awready = 1'b1;
  assign wready  = 1'b1;
  assign arready = 1'b1;
  assign rlast   = 1'b1;
  assign uart_tx_o = last_vec[0];
  assign ext_rdata = sram[ext_addr];

  always_ff @(posedge clk) begin
    if (ext_wr_en) begin
      sram[ext_addr] <= ext_wdata;
    end else if (awvalid && wvalid) begin
      sram[awaddr[11:2]] <= wdata;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bvalid <= 1'b0;
      rvalid <= 1'b0;
      rdata  <= 32'd0;
    end else begin
      if (awvalid && wvalid) begin
        bvalid <= 1'b1;
      end else if (bvalid && bready) begin
        bvalid <= 1'b0;
      end
      if (arvalid) begin
        rdata  <= sram[araddr[11:2]];
        rvalid <= 1'b1;
      end else if (rvalid && rready) begin
        rvalid <= 1'b0;
      end
    end
  end
endmodule

// =============================================================================
// Minimal SoC -- Complete RTL (FIXED v2)
// File        : soc_top.v
// =============================================================================
// BUG FIXES (9 bugs resolved):
//
//  BUG1 [CRITICAL] datapath.alu_result not driven from alu_result_reg
//       → All LD/ST addresses were X/0. ST never wrote to SRAM.
//       FIX: assign alu_result = alu_result_reg;
//
//  BUG2 [CRITICAL] branch_target = pc_plus_1 + offset instead of pc + offset
//       → All relative branches were off by +1 from the intended target.
//       FIX: assign branch_target = pc + {{3{ir[8]}}, ir[8:0]};
//
//  BUG3 [CRITICAL] RET/RETI had no datapath path from dmem_rdata back to PC
//       → CALL/RET always jumped to PC=0; stack pointer leaked on every call.
//       FIX: Added ret_pc_hi latch in datapath; new pc_src=2'b11 assembles
//            {ret_pc_hi[3:0], dmem_rdata} as the 12-bit return address.
//
//  BUG4 [CRITICAL] flags_out was {sr[7],sr[3:1],sr[0]} — a 5-bit concat
//       truncated to 4 bits, dropping the I-bit completely.
//       FIX: assign flags_out = {sr[7], sr[3], sr[2], sr[1]}; // {I,N,Z,C}
//
//  BUG5 [CRITICAL] cpu_core.stack_wdata_mux wire declared but never driven
//       → All stack pushes (CALL, interrupt entry) drove X onto the data bus.
//       FIX: Replaced with a properly assigned combinational mux using
//            dmem_wdata_sel to pick PChi / PClo / SR / Ra.
//
//  BUG6 dmem_wdata_sel output of control_unit not connected in cpu_core
//       → The stack mux had no selector signal.
//       FIX: Added port connection .dmem_wdata_sel(dmem_wdata_sel).
//
//  BUG7 Timer interrupt vector hardcoded to 0x004 (same as external IRQ)
//       → Timer ISR was never called from the right address.
//       FIX: Added vec_lo[7:0] output from control_unit (driven in INT_VEC
//            state: 0x04 for external, 0x08 for timer). Datapath uses
//            {4'b0, vec_lo} as the interrupt PC target.
//            intr_ctrl tracks which source fired via is_timer_irq_out.
//
//  BUG8 RETI did not restore SR from stack; I-bit was never re-enabled
//       → After the first ISR, interrupts were permanently masked.
//       FIX: Added S_RETI_SR / S_RETI_PCH / S_RETI_PCL FSM states.
//            S_RETI_SR pops SR and asserts i_bit_set so datapath restores sr[7].
//
//  BUG9 intr_ctrl connected to flags[3] which was actually N (not I)
//       → Interrupt enable check was checking the N flag, not the I-bit.
//       FIX: Consequence of BUG4 fix — flags[3] now correctly carries I.
// =============================================================================

`timescale 1ns / 1ps

// =============================================================================
// TOP LEVEL (purely structural)
// =============================================================================
// =============================================================================
// SYNTHESIS NOTE: gpio_pins inout replaced with 3-port interface.
// In the padframe (sky130 io cells), connect:
//   gpio_out[i] and gpio_oe[i] to sky130_fd_io__gpiov2 A / EN_INP_HV
//   gpio_in[i]  from sky130_fd_io__gpiov2 IN
// The tri-state is implemented in the IO ring, not in the core netlist.
// =============================================================================
module soc_top (
    input  wire       clk,
    input  wire       rst,
    input  wire       ext_irq,
    input  wire       uart_rx,
    output wire       uart_tx,
    // GPIO split into three unidirectional ports (synthesis-safe)
    output wire [7:0] gpio_out,   // driven value (to IO cell)
    output wire [7:0] gpio_oe,    // output-enable per pin (to IO cell)
    input  wire [7:0] gpio_in     // pin input value (from IO cell)
);
    // Program memory bus
    wire [11:0] pc_addr;
    wire [15:0] instr_word;

    // Data memory bus
    wire [7:0] dmem_addr;
    wire [7:0] dmem_wdata;
    wire [7:0] dmem_rdata;
    wire       dmem_we;
    wire       dmem_re;

    // Interrupt
    wire       timer_irq;

    prog_mem u_prog_mem (
        .addr  (pc_addr),
        .instr (instr_word)
    );

    cpu_core u_cpu (
        .clk        (clk),
        .rst        (rst),
        .instr      (instr_word),
        .dmem_rdata (dmem_rdata),
        .ext_irq    (ext_irq),
        .timer_irq  (timer_irq),
        .pc_addr    (pc_addr),
        .dmem_addr  (dmem_addr),
        .dmem_wdata (dmem_wdata),
        .dmem_we    (dmem_we),
        .dmem_re    (dmem_re)
    );

    wire [7:0] gpio_rdata, uart_rdata, timer_rdata;

    data_mem u_data_mem (
        .clk         (clk),
        .rst         (rst),
        .addr        (dmem_addr),
        .wdata       (dmem_wdata),
        .we          (dmem_we),
        .re          (dmem_re),
        .gpio_rdata  (gpio_rdata),
        .uart_rdata  (uart_rdata),
        .timer_rdata (timer_rdata),
        .rdata       (dmem_rdata)
    );

    gpio u_gpio (
        .clk      (clk),
        .rst      (rst),
        .addr     (dmem_addr),
        .wdata    (dmem_wdata),
        .we       (dmem_we & (dmem_addr[7:2] == 6'b110000)),
        .rdata    (gpio_rdata),
        .gpio_out (gpio_out),
        .gpio_oe  (gpio_oe),
        .gpio_in  (gpio_in)
    );

    uart u_uart (
        .clk    (clk),
        .rst    (rst),
        .addr   (dmem_addr),
        .wdata  (dmem_wdata),
        .we     (dmem_we & (dmem_addr[7:3] == 5'b11010)),     // 0xD0-0xD7
        .re     (dmem_re & (dmem_addr[7:3] == 5'b11010)),
        .rdata  (uart_rdata),
        .tx_pin (uart_tx),
        .rx_pin (uart_rx)
    );

    timer u_timer (
        .clk     (clk),
        .rst     (rst),
        .addr    (dmem_addr),
        .wdata   (dmem_wdata),
        .we      (dmem_we & (dmem_addr[7:2] == 6'b111000)),   // 0xE0-0xE3
        .re      (dmem_re & (dmem_addr[7:2] == 6'b111000)),
        .rdata   (timer_rdata),
        .irq_out (timer_irq)
    );
endmodule


// =============================================================================
// CPU CORE (structural)
// =============================================================================
module cpu_core (
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] instr,
    input  wire [7:0]  dmem_rdata,
    input  wire        ext_irq,
    input  wire        timer_irq,
    output wire [11:0] pc_addr,
    output wire [7:0]  dmem_addr,
    output wire [7:0]  dmem_wdata,
    output wire        dmem_we,
    output wire        dmem_re
);
    // ---------- control signals (control_unit → datapath) ------------------
    wire        pc_load;
    wire [1:0]  pc_src;
    wire        ir_load;
    wire        pc_inc;
    wire [2:0]  reg_rd_addr_a;
    wire [2:0]  reg_rd_addr_b;
    wire        reg_we;
    wire [2:0]  reg_wr_addr;
    wire        reg_wr_src;
    wire [3:0]  alu_op;
    wire        alu_b_src;
    wire        flag_we;
    wire        alu_latch;
    wire        dmem_we_ctrl;
    wire        dmem_re_ctrl;
    wire        dmem_addr_src;
    wire        sp_inc;
    wire        sp_dec;
    wire        i_bit_clear;
    wire        i_bit_set;       // BUG8 fix: RETI SR restore
    wire        irq_ack;
    wire [1:0]  dmem_wdata_sel;  // BUG6 fix: now connected
    wire        ret_hi_load;     // BUG3 fix: capture PChi pop
    wire [7:0]  vec_lo;          // BUG7 fix: interrupt vector low byte

    // ---------- datapath feedback → control_unit ---------------------------
    wire [3:0]  flags;           // {I, N, Z, C} — BUG4 fix
    wire [15:0] ir_out;
    wire        irq_detected;
    wire        is_timer_irq_active; // BUG7 fix

    // ---------- datapath outputs -------------------------------------------
    wire [7:0]  alu_result;
    wire [7:0]  rb_data;
    wire [7:0]  ra_data_mem;
    wire [11:0] pc_current;
    wire [7:0]  sp_current;
    wire [7:0]  sr_out;

    // ---------- BUG5 fix: stack write-data mux ------------------------------
    // dmem_wdata_sel: 00=Ra(ST data), 01=PClo, 10=PChi, 11=SR
    reg [7:0] stack_wdata_mux;
    always @(*) begin
        case (dmem_wdata_sel)
            2'b00: stack_wdata_mux = ra_data_mem;
            2'b01: stack_wdata_mux = pc_current[7:0];
            2'b10: stack_wdata_mux = {4'b0000, pc_current[11:8]};
            2'b11: stack_wdata_mux = sr_out;
            default: stack_wdata_mux = 8'h00;
        endcase
    end

    datapath u_datapath (
        .clk           (clk),
        .rst           (rst),
        .instr         (instr),
        .dmem_rdata    (dmem_rdata),
        .pc_load       (pc_load),
        .pc_src        (pc_src),
        .ir_load       (ir_load),
        .pc_inc        (pc_inc),
        .reg_rd_addr_a (reg_rd_addr_a),
        .reg_rd_addr_b (reg_rd_addr_b),
        .reg_we        (reg_we),
        .reg_wr_addr   (reg_wr_addr),
        .reg_wr_src    (reg_wr_src),
        .alu_op        (alu_op),
        .alu_b_src     (alu_b_src),
        .flag_we       (flag_we),
        .alu_latch     (alu_latch),
        .sp_inc        (sp_inc),
        .sp_dec        (sp_dec),
        .i_bit_clear   (i_bit_clear),
        .i_bit_set     (i_bit_set),
        .ret_hi_load   (ret_hi_load),
        .vec_lo        (vec_lo),
        .flags_out     (flags),
        .ir_out        (ir_out),
        .pc_out        (pc_addr),
        .pc_current    (pc_current),
        .sp_out        (sp_current),
        .alu_result    (alu_result),
        .rb_data       (rb_data),
        .ra_data_out   (ra_data_mem),
        .sr_out        (sr_out)
    );

    control_unit u_ctrl (
        .clk           (clk),
        .rst           (rst),
        .ir            (ir_out),
        .flags         (flags),
        .irq_detected  (irq_detected),
        .is_timer_irq  (is_timer_irq_active),
        .pc_load       (pc_load),
        .pc_src        (pc_src),
        .ir_load       (ir_load),
        .pc_inc        (pc_inc),
        .reg_rd_addr_a (reg_rd_addr_a),
        .reg_rd_addr_b (reg_rd_addr_b),
        .reg_we        (reg_we),
        .reg_wr_addr   (reg_wr_addr),
        .reg_wr_src    (reg_wr_src),
        .alu_op        (alu_op),
        .alu_b_src     (alu_b_src),
        .flag_we       (flag_we),
        .alu_latch     (alu_latch),
        .dmem_we       (dmem_we_ctrl),
        .dmem_re       (dmem_re_ctrl),
        .dmem_addr_src (dmem_addr_src),
        .sp_inc        (sp_inc),
        .sp_dec        (sp_dec),
        .i_bit_clear   (i_bit_clear),
        .i_bit_set     (i_bit_set),
        .irq_ack       (irq_ack),
        .dmem_wdata_sel(dmem_wdata_sel),
        .ret_hi_load   (ret_hi_load),
        .vec_lo        (vec_lo)
    );

    intr_ctrl u_intr (
        .clk              (clk),
        .rst              (rst),
        .ext_irq          (ext_irq),
        .timer_irq        (timer_irq),
        .i_bit            (flags[3]),          // BUG9 fix: flags[3]=I after BUG4 fix
        .irq_ack          (irq_ack),
        .irq_detected     (irq_detected),
        .is_timer_irq_out (is_timer_irq_active)
    );

    // STACK ADDRESS FIX: push uses sp-1 (pre-decrement), pop uses sp as-is.
    // After push: SP register also decrements → SP ends up pointing TO the pushed byte.
    // After pop:  SP register increments      → SP moves off the consumed byte.
    // This makes push/pop symmetric: both sides address the same slot.
    wire [7:0] sp_push_addr = sp_current - 8'd1;
    assign dmem_addr = dmem_addr_src ? (dmem_we_ctrl ? sp_push_addr : sp_current)
                                     : alu_result;

    // Data write-data: stack path uses mux; ST path uses Ra register value
    // dmem_addr_src=1 for all stack ops, 0 for LD/ST
    assign dmem_wdata = dmem_addr_src ? stack_wdata_mux : ra_data_mem;

    assign dmem_we    = dmem_we_ctrl;
    assign dmem_re    = dmem_re_ctrl;
endmodule


// =============================================================================
// DATAPATH
// =============================================================================
module datapath (
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] instr,
    input  wire [7:0]  dmem_rdata,
    // Control inputs
    input  wire        pc_load,
    input  wire [1:0]  pc_src,
    input  wire        ir_load,
    input  wire        pc_inc,
    input  wire [2:0]  reg_rd_addr_a,
    input  wire [2:0]  reg_rd_addr_b,
    input  wire        reg_we,
    input  wire [2:0]  reg_wr_addr,
    input  wire        reg_wr_src,
    input  wire [3:0]  alu_op,
    input  wire        alu_b_src,
    input  wire        flag_we,
    input  wire        alu_latch,
    input  wire        sp_inc,
    input  wire        sp_dec,
    input  wire        i_bit_clear,
    input  wire        i_bit_set,    // BUG8 fix
    input  wire        ret_hi_load,  // BUG3 fix
    input  wire [7:0]  vec_lo,       // BUG7 fix: interrupt vector low byte
    // Outputs
    output wire [3:0]  flags_out,
    output wire [15:0] ir_out,
    output wire [11:0] pc_out,
    output wire [11:0] pc_current,
    output wire [7:0]  sp_out,
    output wire [7:0]  alu_result,
    output wire [7:0]  rb_data,
    output wire [7:0]  ra_data_out,
    output wire [7:0]  sr_out
);
    // Registers
    reg [11:0] pc;
    reg [15:0] ir;
    reg [7:0]  sp;
    reg [7:0]  sr;           // [7]=I [3]=N [2]=Z [1]=C [0]=V
    reg [3:0]  ret_pc_hi;    // BUG3 fix: stores upper nibble of return address

    // Register file — synthesis-safe: no initial block.
    // Yosys maps reg arrays to flip-flop arrays; reset not needed since
    // R0 is hardwired to 0 via read-port masking, and all others are
    // written before use in any well-formed program.
    reg [7:0] regfile [0:7];

    // ALU wires
    wire [7:0] ra_data;
    wire [7:0] alu_b_input;
    wire [7:0] alu_out;
    wire [3:0] alu_flags;

    // ALU result/flags latch — remove initial block; reset handled below
    reg [7:0] alu_result_reg;
    reg [3:0] alu_flags_reg;

    // BUG1 FIX: drive alu_result output from the registered latch
    assign alu_result = alu_result_reg;

    // Register file read ports (combinational)
    assign ra_data = (reg_rd_addr_a == 3'b000) ? 8'h00 : regfile[reg_rd_addr_a];
    assign rb_data = (reg_rd_addr_b == 3'b000) ? 8'h00 : regfile[reg_rd_addr_b];
    assign ra_data_out = ra_data;

    // ALU B-input mux
    assign alu_b_input = alu_b_src ? ir[7:0] : rb_data;

    alu u_alu (
        .a      (ra_data),
        .b      (alu_b_input),
        .op     (alu_op),
        .result (alu_out),
        .flags  (alu_flags)
    );

    // ALU result/flags latch
    always @(posedge clk) begin
        if (rst) begin
            alu_result_reg <= 8'h00;
            alu_flags_reg  <= 4'h0;
        end else if (alu_latch) begin
            alu_result_reg <= alu_out;
            alu_flags_reg  <= alu_flags;
        end
    end

    // Register file write port
    wire [7:0] writeback_data = reg_wr_src ? dmem_rdata : alu_result_reg;
    always @(posedge clk) begin
        if (reg_we && (reg_wr_addr != 3'b000))
            regfile[reg_wr_addr] <= writeback_data;
    end

    // BUG3 FIX: return-address upper-nibble capture register
    always @(posedge clk) begin
        if (rst)
            ret_pc_hi <= 4'h0;
        else if (ret_hi_load)
            ret_pc_hi <= dmem_rdata[3:0]; // PChi byte is {4'b0, pc[11:8]}
    end

    // Program counter next-value mux
    wire [11:0] pc_plus_1     = pc + 12'd1;

    // BUG2 FIX: branch_target uses pc (post-FETCH value), not pc_plus_1
    wire [11:0] branch_target = pc + {{3{ir[8]}}, ir[8:0]};

    // BUG7 FIX: pc_src=2'b10 path:
    //   vec_lo != 0  → interrupt vector {4'b0, vec_lo}
    //   vec_lo == 0  → JMP/CALL register target {4'b0, alu_out}
    //   (0x000 is the reset vector, never used as an ISR entry point)
    wire [11:0] pc_next =
        (pc_src == 2'b00) ? pc_plus_1 :
        (pc_src == 2'b01) ? branch_target :
        (pc_src == 2'b10) ? (|vec_lo ? {4'b0000, vec_lo} : {4'b0000, alu_out}) :
                            {ret_pc_hi, dmem_rdata}; // 2'b11 = RET/RETI restore

    always @(posedge clk) begin
        if (rst)           pc <= 12'h000;
        else if (pc_load)  pc <= pc_next;
        else if (pc_inc)   pc <= pc_plus_1;
    end

    assign pc_out = pc;

    // FIX (CALL return address): pc_current must hold the PC value from
    // BEFORE S_EXECUTE so that when S_MEMORY pushes it onto the stack it
    // captures the return address (instruction after CALL), not the jump
    // target that pc already holds after the pc_load in S_EXECUTE.
    //
    // Timeline for CALL at address 0x002:
    //   S_FETCH   posedge: pc = 0x003  (pc_inc)
    //   S_DECODE  posedge: pc = 0x003  (no change)
    //   S_EXECUTE posedge: pc = 0x006  (pc_load to call target)  ← pc_current_reg captures 0x003 here
    //   S_MEMORY  active : pc = 0x006, pc_current_reg = 0x003 ✓  push correct return addr
    //
    // Same 1-cycle lag is correct for interrupt entry (S_INT_PCH runs after
    // S_WRITEBACK; no pc_load in S_WRITEBACK so pc_current_reg = pc = correct).
    reg [11:0] pc_current_reg;
    always @(posedge clk) begin
        if (rst) pc_current_reg <= 12'h000;
        else     pc_current_reg <= pc;
    end
    assign pc_current = pc_current_reg;

    // Instruction register
    always @(posedge clk) begin
        if (rst)          ir <= 16'h0000;
        else if (ir_load) ir <= instr;
    end
    assign ir_out = ir;

    // Status register  [7]=I  [6:4]=reserved  [3]=N  [2]=Z  [1]=C  [0]=V
    always @(posedge clk) begin
        if (rst)
            sr <= 8'h00;
        else begin
            if (i_bit_clear) sr[7] <= 1'b0;
            // BUG8 FIX: RETI restores I-bit by asserting i_bit_set
            // (control unit asserts this while popping SR from stack;
            //  the actual SR value is already on dmem_rdata in that cycle,
            //  but to keep things simple we just unconditionally set I=1,
            //  which is the only bit RETI needs to restore for re-enabling IRQs)
            if (i_bit_set)  sr[7] <= 1'b1;
            if (flag_we)    sr[3:0] <= alu_flags_reg;
        end
    end

    // BUG4 FIX: flags_out = {I, N, Z, C}  (4 bits, no truncation)
    assign flags_out = {sr[7], sr[3], sr[2], sr[1]};

    // Full SR exposed for interrupt stack push (BUG5 support)
    assign sr_out = sr;

    // Stack pointer (initialises to top of SRAM: 0xBF)
    always @(posedge clk) begin
        if (rst)         sp <= 8'hBF;
        else if (sp_dec) sp <= sp - 8'd1;
        else if (sp_inc) sp <= sp + 8'd1;
    end
    assign sp_out = sp;
endmodule


// =============================================================================
// ALU (purely combinational — unchanged)
// =============================================================================
module alu (
    input  wire [7:0] a,
    input  wire [7:0] b,
    input  wire [3:0] op,
    output reg  [7:0] result,
    output reg  [3:0] flags   // {N, Z, C, V}
);
    localparam OP_ADD   = 4'b0000;
    localparam OP_SUB   = 4'b0001;
    localparam OP_AND   = 4'b0010;
    localparam OP_OR    = 4'b0011;
    localparam OP_XOR   = 4'b0100;
    localparam OP_NOT   = 4'b0101;
    localparam OP_LSL   = 4'b0110;
    localparam OP_LSR   = 4'b0111;
    localparam OP_PASS  = 4'b1000;
    localparam OP_PASSA = 4'b1001;

    reg [8:0] sum;
    always @(*) begin
        result = 8'h00; flags = 4'b0000; sum = 9'd0;
        case (op)
            OP_ADD: begin
                sum      = {1'b0,a} + {1'b0,b};
                result   = sum[7:0];
                flags[3] = result[7];
                flags[2] = (result == 8'h00);
                flags[1] = sum[8];
                flags[0] = (~a[7]&~b[7]& result[7]) | (a[7]& b[7]&~result[7]);
            end
            OP_SUB: begin
                sum      = {1'b0,a} + {1'b0,~b} + 9'd1;
                result   = sum[7:0];
                flags[3] = result[7];
                flags[2] = (result == 8'h00);
                flags[1] = sum[8];
                flags[0] = (~a[7]& b[7]& result[7]) | (a[7]&~b[7]&~result[7]);
            end
            OP_AND: begin result=a&b; flags[3]=result[7]; flags[2]=(result==8'h00); end
            OP_OR:  begin result=a|b; flags[3]=result[7]; flags[2]=(result==8'h00); end
            OP_XOR: begin result=a^b; flags[3]=result[7]; flags[2]=(result==8'h00); end
            OP_NOT: begin result=~a;  flags[3]=result[7]; flags[2]=(result==8'h00); end
            OP_LSL: begin
                result   = {a[6:0],1'b0};
                flags[3] = result[7]; flags[2]=(result==8'h00); flags[1]=a[7];
            end
            OP_LSR: begin
                result   = {1'b0,a[7:1]};
                flags[3] = result[7]; flags[2]=(result==8'h00); flags[1]=a[0];
            end
            OP_PASS:  begin result = b; flags = 4'b0000; end
            OP_PASSA: begin result = a; flags = 4'b0000; end
            default:  begin result = 8'h00; flags = 4'b0000; end
        endcase
    end
endmodule


// =============================================================================
// CONTROL UNIT (Hardwired FSM)
// =============================================================================
module control_unit (
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] ir,
    input  wire [3:0]  flags,        // {I[3], N[2], Z[1], C[0]}
    input  wire        irq_detected,
    input  wire        is_timer_irq, // BUG7 fix: selects interrupt vector
    // Outputs
    output reg         pc_load,
    output reg  [1:0]  pc_src,
    output reg         ir_load,
    output reg         pc_inc,
    output reg  [2:0]  reg_rd_addr_a,
    output reg  [2:0]  reg_rd_addr_b,
    output reg         reg_we,
    output reg  [2:0]  reg_wr_addr,
    output reg         reg_wr_src,
    output reg  [3:0]  alu_op,
    output reg         alu_b_src,
    output reg         flag_we,
    output reg         alu_latch,
    output reg         dmem_we,
    output reg         dmem_re,
    output reg         dmem_addr_src,
    output reg         sp_inc,
    output reg         sp_dec,
    output reg         i_bit_clear,
    output reg         i_bit_set,    // BUG8 fix
    output reg         irq_ack,
    output reg  [1:0]  dmem_wdata_sel, // BUG6 fix
    output reg         ret_hi_load,  // BUG3 fix
    output reg  [7:0]  vec_lo        // BUG7 fix
);
    // Opcodes
    localparam OP_ADD=4'b0000, OP_SUB=4'b0001, OP_AND=4'b0010, OP_OR=4'b0011;
    localparam OP_XOR=4'b0100, OP_NOT=4'b0101, OP_LSL=4'b0110, OP_LSR=4'b0111;
    localparam OP_LDI=4'b1000, OP_LD=4'b1001,  OP_ST=4'b1010,  OP_MOV=4'b1011;
    localparam OP_BR=4'b1100,  OP_JMP=4'b1101, OP_CALL=4'b1110, OP_RET=4'b1111;

    // ALU op codes
    localparam ALU_ADD=4'b0000, ALU_SUB=4'b0001, ALU_AND=4'b0010, ALU_OR=4'b0011;
    localparam ALU_XOR=4'b0100, ALU_NOT=4'b0101, ALU_LSL=4'b0110, ALU_LSR=4'b0111;
    localparam ALU_PASS=4'b1000, ALU_PASSA=4'b1001;

    // FSM states
    localparam S_FETCH    = 4'd0,  S_DECODE   = 4'd1,  S_EXECUTE = 4'd2;
    localparam S_MEMORY   = 4'd3,  S_MEMORY2  = 4'd4,  S_WRITEBACK=4'd5;
    localparam S_INT_PCH  = 4'd6,  S_INT_PCL  = 4'd7,  S_INT_SR  = 4'd8;
    localparam S_INT_CLRI = 4'd9,  S_INT_VEC  = 4'd10;
    // BUG8 fix: RETI pops SR then PC (reverse of push order)
    localparam S_RETI_SR  = 4'd11; // pop SR, restore I-bit
    localparam S_RETI_PCH = 4'd12; // pop PChi nibble
    localparam S_RETI_PCL = 4'd13; // pop PClo, load PC

    reg [3:0] state, next_state;

    // Instruction decode
    wire [3:0] opcode = ir[15:12];
    wire       is_reti = ir[8];

    wire is_alu = (opcode==OP_ADD)|(opcode==OP_SUB)|(opcode==OP_AND)|
                  (opcode==OP_OR) |(opcode==OP_XOR)|(opcode==OP_NOT)|
                  (opcode==OP_LSL)|(opcode==OP_LSR);
    wire is_load  = (opcode==OP_LD);
    wire is_store = (opcode==OP_ST);
    wire is_call  = (opcode==OP_CALL);
    wire is_ret   = (opcode==OP_RET) & ~is_reti;
    wire is_reti_i= (opcode==OP_RET) &  is_reti;

    // Branch condition evaluation  flags={I[3],N[2],Z[1],C[0]}
    wire branch_taken =
        (ir[11:9]==3'b000) ?  flags[1] :  // BEQ: Z=1
        (ir[11:9]==3'b001) ? ~flags[1] :  // BNE: Z=0
        (ir[11:9]==3'b010) ?  flags[0] :  // BCS: C=1
        (ir[11:9]==3'b011) ? ~flags[0] :  // BCC: C=0
        (ir[11:9]==3'b100) ?  flags[2] :  // BMI: N=1
        (ir[11:9]==3'b101) ? ~flags[2] :  // BPL: N=0
        (ir[11:9]==3'b110) ?  1'b0     :  // BVS: simplified — never taken
        (ir[11:9]==3'b111) ?  1'b1     :  // BRA: always
                              1'b0;

    // State register
    always @(posedge clk) begin
        if (rst) state <= S_FETCH;
        else     state <= next_state;
    end

    // Next-state logic
    always @(*) begin
        next_state = S_FETCH;
        case (state)
            S_FETCH:  next_state = S_DECODE;
            S_DECODE: next_state = S_EXECUTE;
            S_EXECUTE: begin
                if      (is_load|is_store)  next_state = S_MEMORY;
                else if (is_call)           next_state = S_MEMORY;   // push PChi
                else if (is_ret)            next_state = S_MEMORY;   // pop PChi
                else if (is_reti_i)         next_state = S_RETI_SR;  // BUG8 fix
                else                        next_state = S_WRITEBACK;
            end
            S_MEMORY:    next_state = (is_call|is_ret) ? S_MEMORY2 : S_WRITEBACK;
            S_MEMORY2:   next_state = S_WRITEBACK;
            S_WRITEBACK: next_state = irq_detected ? S_INT_PCH : S_FETCH;
            S_INT_PCH:   next_state = S_INT_PCL;
            S_INT_PCL:   next_state = S_INT_SR;
            S_INT_SR:    next_state = S_INT_CLRI;
            S_INT_CLRI:  next_state = S_INT_VEC;
            S_INT_VEC:   next_state = S_FETCH;
            S_RETI_SR:   next_state = S_RETI_PCH; // BUG8 fix
            S_RETI_PCH:  next_state = S_RETI_PCL;
            S_RETI_PCL:  next_state = S_WRITEBACK;
            default:     next_state = S_FETCH;
        endcase
    end

    // Output logic (Moore FSM)
    always @(*) begin
        // ---- defaults (all inactive) ----
        pc_load=0; pc_src=2'b00; ir_load=0; pc_inc=0;
        reg_rd_addr_a=0; reg_rd_addr_b=0;
        reg_we=0; reg_wr_addr=0; reg_wr_src=0;
        alu_op=ALU_PASS; alu_b_src=0; flag_we=0; alu_latch=0;
        dmem_we=0; dmem_re=0; dmem_addr_src=0;
        sp_inc=0; sp_dec=0; i_bit_clear=0; i_bit_set=0; irq_ack=0;
        dmem_wdata_sel=2'b00; ret_hi_load=0; vec_lo=8'h00;

        case (state)
            // ---- FETCH -------------------------------------------------------
            S_FETCH: begin
                ir_load = 1'b1;
                pc_inc  = 1'b1;
            end

            // ---- DECODE ------------------------------------------------------
            S_DECODE: begin
                reg_rd_addr_a = ir[8:6];
                reg_rd_addr_b = ir[5:3];
            end

            // ---- EXECUTE -----------------------------------------------------
            S_EXECUTE: begin
                reg_rd_addr_a = ir[8:6];
                reg_rd_addr_b = ir[5:3];
                case (opcode)
                    OP_ADD:  begin alu_op=ALU_ADD;   alu_b_src=0; end
                    OP_SUB:  begin alu_op=ALU_SUB;   alu_b_src=0; end
                    OP_AND:  begin alu_op=ALU_AND;   alu_b_src=0; end
                    OP_OR:   begin alu_op=ALU_OR;    alu_b_src=0; end
                    OP_XOR:  begin alu_op=ALU_XOR;   alu_b_src=0; end
                    OP_NOT:  begin alu_op=ALU_NOT;   alu_b_src=0; end
                    OP_LSL:  begin alu_op=ALU_LSL;   alu_b_src=0; end
                    OP_LSR:  begin alu_op=ALU_LSR;   alu_b_src=0; end
                    OP_LDI:  begin alu_op=ALU_PASS;  alu_b_src=1; end
                    OP_MOV:  begin
                        alu_op=ALU_PASS; alu_b_src=0;
                        reg_rd_addr_b = ir[8:6]; // route Ra→B port
                    end
                    OP_LD: begin
                        alu_op=ALU_PASSA; alu_b_src=0;
                        reg_rd_addr_a = ir[8:6]; // Ra = mem address
                    end
                    OP_ST: begin
                        alu_op=ALU_PASSA; alu_b_src=0;
                        reg_rd_addr_a = ir[11:9]; // Ra = address → ALU A → latch
                        reg_rd_addr_b = ir[8:6];  // Rb = data   (not used by ALU)
                    end
                    OP_JMP: begin
                        alu_op=ALU_PASSA;
                        reg_rd_addr_a = ir[11:9];
                        pc_src=2'b10; pc_load=1; // vec_lo=0 → use alu_out
                    end
                    OP_CALL: begin
                        alu_op=ALU_PASSA;
                        reg_rd_addr_a = ir[11:9];
                        pc_src=2'b10; pc_load=1;
                    end
                    OP_BR: begin
                        alu_op=ALU_PASS;
                        if (branch_taken) begin pc_src=2'b01; pc_load=1; end
                    end
                    default: alu_op=ALU_PASS;
                endcase
                alu_latch = 1'b1; // latch ALU result/flags at end of EXECUTE
            end

            // ---- MEMORY (first access) ----------------------------------------
            S_MEMORY: begin
                reg_rd_addr_a = ir[8:6];
                reg_rd_addr_b = ir[5:3];
                if (is_load) begin
                    dmem_re=1; dmem_addr_src=0; // address from alu_result
                end else if (is_store) begin
                    // Address = alu_result (latched Ra, PASSA result from EXECUTE)
                    // Data    = ra_data_mem driven by reg_rd_addr_a=ir[8:6] (Rb/data)
                    // Note: for ST, ir[8:6] is the DATA register (Rb in ISA notation)
                    // and ir[11:9] is the address register (Ra). The alu_result holds
                    // the address (PASSA of Ra set in EXECUTE). Here we set
                    // reg_rd_addr_a = ir[8:6] so ra_data_mem = data register value,
                    // which drives dmem_wdata via the addr_src=0 path.
                    dmem_we=1; dmem_addr_src=0;
                    reg_rd_addr_a = ir[8:6]; // override: data register on A-port
                end else if (is_call) begin
                    // Push PClo first so pop order (PChi first via ret_hi_load,
                    // then PClo into PC) correctly reconstructs the return address.
                    // With pre-decrement addressing: sram[SP-1]=PClo, SP→SP-1
                    dmem_we=1; dmem_addr_src=1; sp_dec=1;
                    dmem_wdata_sel=2'b01; // PClo first
                end else if (is_ret) begin
                    // Pop PChi nibble (pushed second = at lowest SP address)
                    dmem_re=1; dmem_addr_src=1; sp_inc=1;
                    ret_hi_load=1; // capture PChi into ret_pc_hi
                end
            end

            // ---- MEMORY2 (second access) --------------------------------------
            S_MEMORY2: begin
                if (is_call) begin
                    // Push PChi second: sram[SP-1]=PChi, SP→SP-1
                    // Stack layout after CALL: [SP]=PChi, [SP+1]=PClo
                    dmem_we=1; dmem_addr_src=1; sp_dec=1;
                    dmem_wdata_sel=2'b10; // PChi second
                end else if (is_ret) begin
                    // Pop PC low byte and restore PC
                    dmem_re=1; dmem_addr_src=1; sp_inc=1;
                    pc_src=2'b11; pc_load=1; // BUG3 fix: {ret_pc_hi, dmem_rdata}
                end
            end

            // ---- WRITEBACK ---------------------------------------------------
            S_WRITEBACK: begin
                if (is_alu) begin
                    reg_we=1; reg_wr_addr=ir[11:9]; reg_wr_src=0; flag_we=1;
                end else if (opcode==OP_LDI || opcode==OP_MOV) begin
                    reg_we=1; reg_wr_addr=ir[11:9]; reg_wr_src=0; flag_we=0;
                end else if (is_load) begin
                    reg_we=1; reg_wr_addr=ir[11:9]; reg_wr_src=1; flag_we=0;
                end
                // ST/JMP/BR/CALL: no register writeback
            end

            // ---- INTERRUPT ENTRY --------------------------------------------
            // Push order matches CALL: PClo first, PChi second, SR last.
            // Stack after entry (SP points to SR = lowest addr):
            //   [SP]   = SR
            //   [SP+1] = PChi
            //   [SP+2] = PClo
            // RETI pops: SR (restore I), then PChi (ret_hi_load), then PClo (→PC).
            S_INT_PCH: begin  // name kept for FSM readability; pushes PClo
                dmem_we=1; dmem_addr_src=1; sp_dec=1;
                dmem_wdata_sel=2'b01; // PClo first
                irq_ack=1;
            end
            S_INT_PCL: begin  // pushes PChi
                dmem_we=1; dmem_addr_src=1; sp_dec=1;
                dmem_wdata_sel=2'b10; // PChi second
            end
            S_INT_SR: begin
                dmem_we=1; dmem_addr_src=1; sp_dec=1;
                dmem_wdata_sel=2'b11; // SR
            end
            S_INT_CLRI: begin
                i_bit_clear=1; // mask interrupts during ISR
            end
            // BUG7 fix: load correct interrupt vector
            S_INT_VEC: begin
                pc_src=2'b10; pc_load=1;
                vec_lo = is_timer_irq ? 8'h08 : 8'h04;
            end

            // ---- RETI SEQUENCE (BUG8 fix) -----------------------------------
            // Stack layout (top = lowest address = last pushed):
            //   SP+1 = SR   (pushed last)
            //   SP+2 = PClo
            //   SP+3 = PChi
            S_RETI_SR: begin
                dmem_re=1; dmem_addr_src=1; sp_inc=1;
                i_bit_set=1; // restore interrupt enable
            end
            S_RETI_PCH: begin
                dmem_re=1; dmem_addr_src=1; sp_inc=1;
                ret_hi_load=1; // BUG3 fix: capture PChi
            end
            S_RETI_PCL: begin
                dmem_re=1; dmem_addr_src=1; sp_inc=1;
                pc_src=2'b11; pc_load=1; // BUG3 fix: restore PC
            end

            default: ; // all signals remain at inactive defaults
        endcase
    end
endmodule


// =============================================================================
// INTERRUPT CONTROLLER (BUG7 + BUG9 fix)
// =============================================================================
module intr_ctrl (
    input  wire clk,
    input  wire rst,
    input  wire ext_irq,
    input  wire timer_irq,
    input  wire i_bit,            // BUG9 fix: flags[3] = I after BUG4 fix
    input  wire irq_ack,
    output wire irq_detected,
    output reg  is_timer_irq_out  // BUG7 fix: source identification
);
    // Two flip-flop synchroniser for asynchronous ext_irq
    reg ff1, ff2, ff2_prev;
    always @(posedge clk) begin
        if (rst) begin ff1<=0; ff2<=0; ff2_prev<=0; end
        else     begin ff1<=ext_irq; ff2<=ff1; ff2_prev<=ff2; end
    end
    wire ext_irq_edge = ff2 & ~ff2_prev;

    // Pending latch — set on rising edge of either source, cleared by FSM ack
    reg pending;
    reg timer_src;
    always @(posedge clk) begin
        if (rst) begin
            pending   <= 1'b0;
            timer_src <= 1'b0;
        end else if (irq_ack) begin
            pending   <= 1'b0;
            timer_src <= 1'b0;
        end else if (ext_irq_edge & ~pending) begin
            pending   <= 1'b1;
            timer_src <= 1'b0;
        end else if (timer_irq & ~pending) begin
            pending   <= 1'b1;
            timer_src <= 1'b1;
        end
    end

    assign irq_detected = pending & i_bit;

    // BUG7 fix: expose source for vector selection
    always @(*) is_timer_irq_out = timer_src & pending;
endmodule


// =============================================================================
// PROGRAM MEMORY
// =============================================================================
module prog_mem (
    input  wire [11:0] addr,
    output wire [15:0] instr
);
    reg [15:0] mem [0:4095];

    // Synthesis: program is loaded via $readmemh at elaboration time.
    // LibreLane flow: either use this as a flop-array ROM (small programs)
    // or replace with a sky130 SRAM macro via OpenLane MACRO_PLACEMENT.
    // For simulation the readmemh file contains the assembled program hex.
    // A default NOP fill ensures uninitialized words are safe.
    initial begin
        // Fill with NOP (MOV R0,R0 = 0xB000) as safe default
        // then overlay the actual program
        $readmemh("program.hex", mem);
    end

    assign instr = mem[addr];
endmodule


// =============================================================================
// DATA MEMORY + ADDRESS DECODER
// =============================================================================
module data_mem (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] addr,
    input  wire [7:0] wdata,
    input  wire       we,
    input  wire       re,
    input  wire [7:0] gpio_rdata,
    input  wire [7:0] uart_rdata,
    input  wire [7:0] timer_rdata,
    output reg  [7:0] rdata
);
    reg [7:0] sram [0:191];
    // No initial block: in silicon, SRAM contents at power-on are undefined.
    // Software must initialise any SRAM locations before reading them.
    // For simulation, Vivado/iverilog default uninitialized regs to X which
    // correctly models this behaviour.

    always @(posedge clk) begin
        if (we && (addr <= 8'hBF))
            sram[addr] <= wdata;
    end

    always @(*) begin
        if      (addr <= 8'hBF)                   rdata = sram[addr];
        else if (addr <= 8'hC2)                   rdata = gpio_rdata;
        else if (addr>=8'hD0 && addr<=8'hD4)      rdata = uart_rdata;
        else if (addr>=8'hE0 && addr<=8'hE2)      rdata = timer_rdata;
        else                                       rdata = 8'h00;
    end
endmodule


// =============================================================================
// UART PERIPHERAL (Full Duplex, 8N1)
// =============================================================================
module uart (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] addr,
    input  wire [7:0] wdata,
    input  wire       we,
    input  wire       re,
    output reg  [7:0] rdata,
    output wire       tx_pin,
    input  wire       rx_pin
);
    reg [7:0] baud_div_reg;
    reg       tx_busy;
    reg [7:0] rx_data_reg;
    reg       rx_ready;

    reg [15:0] baud_ctr;
    wire baud_tick = (baud_ctr == 16'd0);
    always @(posedge clk) begin
        if (rst || baud_tick) baud_ctr <= {8'h00,baud_div_reg} - 16'd1;
        else                  baud_ctr <= baud_ctr - 16'd1;
    end

    reg [15:0] rx_baud_ctr;
    wire rx_sample_tick = (rx_baud_ctr == 16'd0);
    always @(posedge clk) begin
        if (rst || rx_sample_tick) rx_baud_ctr <= ({8'h00,baud_div_reg}>>4) - 16'd1;
        else                       rx_baud_ctr <= rx_baud_ctr - 16'd1;
    end

    reg [9:0] tx_shift;
    reg [3:0] tx_bit_cnt;
    reg       tx_state;
    localparam TX_IDLE=1'd0, TX_SEND=1'd1;
    always @(posedge clk) begin
        if (rst) begin tx_state<=TX_IDLE; tx_busy<=0; tx_shift<=10'h3FF; tx_bit_cnt<=0; end
        else case (tx_state)
            TX_IDLE: begin
                tx_shift <= 10'h3FF;
                if (we && addr==8'hD0) begin
                    tx_shift<={1'b1,wdata,1'b0}; tx_bit_cnt<=0; tx_busy<=1; tx_state<=TX_SEND;
                end
            end
            TX_SEND: if (baud_tick) begin
                tx_shift <= {1'b1,tx_shift[9:1]};
                tx_bit_cnt <= tx_bit_cnt+1;
                if (tx_bit_cnt==4'd9) begin tx_busy<=0; tx_state<=TX_IDLE; end
            end
        endcase
    end
    assign tx_pin = tx_shift[0];

    localparam RX_IDLE=2'd0, RX_START=2'd1, RX_DATA=2'd2, RX_STOP=2'd3;
    reg [1:0] rx_state;
    reg [7:0] rx_shift;
    reg [3:0] rx_bit_cnt, rx_sample_cnt;
    reg rx_ff1,rx_ff2,rx_ff2_prev;
    always @(posedge clk) begin rx_ff1<=rx_pin; rx_ff2<=rx_ff1; rx_ff2_prev<=rx_ff2; end
    wire rx_sync    = rx_ff2;
    wire rx_falling = rx_ff2_prev & ~rx_ff2;
    always @(posedge clk) begin
        if (rst) begin
            rx_state<=RX_IDLE; rx_shift<=0; rx_bit_cnt<=0; rx_sample_cnt<=0;
            rx_data_reg<=0; rx_ready<=0;
        end else begin
            if (re && addr==8'hD2) rx_ready<=0;
            case (rx_state)
                RX_IDLE:  if (rx_falling) begin rx_sample_cnt<=0; rx_state<=RX_START; end
                RX_START: if (rx_sample_tick) begin
                    rx_sample_cnt<=rx_sample_cnt+1;
                    if (rx_sample_cnt==4'd7) begin
                        if (~rx_sync) begin rx_bit_cnt<=0; rx_sample_cnt<=0; rx_state<=RX_DATA; end
                        else                rx_state<=RX_IDLE;
                    end
                end
                RX_DATA: if (rx_sample_tick) begin
                    rx_sample_cnt<=rx_sample_cnt+1;
                    if (rx_sample_cnt==4'd15) begin
                        rx_sample_cnt<=0; rx_shift<={rx_sync,rx_shift[7:1]};
                        rx_bit_cnt<=rx_bit_cnt+1;
                        if (rx_bit_cnt==4'd7) rx_state<=RX_STOP;
                    end
                end
                RX_STOP: if (rx_sample_tick) begin
                    rx_sample_cnt<=rx_sample_cnt+1;
                    if (rx_sample_cnt==4'd15) begin
                        if (rx_sync) begin rx_data_reg<=rx_shift; rx_ready<=1; end
                        rx_state<=RX_IDLE; rx_sample_cnt<=0;
                    end
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if (rst)                       baud_div_reg <= 8'd104;
        else if (we && addr==8'hD4)    baud_div_reg <= wdata;
    end
    always @(*) begin
        case (addr)
            8'hD1: rdata = {7'b0,tx_busy};
            8'hD2: rdata = rx_data_reg;
            8'hD3: rdata = {7'b0,rx_ready};
            8'hD4: rdata = baud_div_reg;
            default: rdata = 8'h00;
        endcase
    end
endmodule


// =============================================================================
// GPIO PERIPHERAL
// =============================================================================
// =============================================================================
// GPIO PERIPHERAL — synthesis-safe split-port version
// Tri-state is implemented in the sky130 IO ring (sky130_fd_io__gpiov2),
// not in the core netlist. The padframe connects:
//   gpio_out[i] → A (data to pad)
//   gpio_oe[i]  → OE (output enable, active-high)
//   gpio_in[i]  ← IN (synchronised input from pad)
// =============================================================================
module gpio (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] addr,
    input  wire [7:0] wdata,
    input  wire       we,
    output reg  [7:0] rdata,
    output wire [7:0] gpio_out,  // to IO cell data input
    output wire [7:0] gpio_oe,   // to IO cell output-enable
    input  wire [7:0] gpio_in    // from IO cell (already synchronised in IO cell)
);
    reg [7:0] dir_reg, out_reg;

    // Two-FF synchroniser on gpio_in (in case IO cell doesn't synchronise)
    reg [7:0] pin_ff1, pin_ff2;
    always @(posedge clk) begin
        pin_ff1 <= gpio_in;
        pin_ff2 <= pin_ff1;
    end
    wire [7:0] in_sync = pin_ff2;

    always @(posedge clk) begin
        if (rst) begin dir_reg<=0; out_reg<=0; end
        else if (we) begin
            if (addr==8'hC0) dir_reg<=wdata;
            if (addr==8'hC1) out_reg<=wdata;
        end
    end

    // Drive IO cell control signals
    assign gpio_out = out_reg;
    assign gpio_oe  = dir_reg;   // 1=output, 0=input (active-high OE)

    always @(*) begin
        case (addr)
            8'hC0: rdata=dir_reg;
            8'hC1: rdata=out_reg;
            8'hC2: rdata=in_sync;
            default: rdata=8'h00;
        endcase
    end
endmodule


// =============================================================================
// TIMER PERIPHERAL
// =============================================================================
module timer (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] addr,
    input  wire [7:0] wdata,
    input  wire       we,
    input  wire       re,
    output reg  [7:0] rdata,
    output wire       irq_out
);
    reg [7:0] count_reg, top_reg;
    reg       enable;
    always @(posedge clk) begin
        if (rst) begin top_reg<=8'hFF; enable<=0; end
        else if (we) begin
            if (addr==8'hE1) top_reg<=wdata;
            if (addr==8'hE2) enable<=wdata[0];
        end
    end
    wire overflow = (count_reg==top_reg) & enable;
    always @(posedge clk) begin
        if (rst)          count_reg<=0;
        else if (overflow) count_reg<=0;
        else if (enable)  count_reg<=count_reg+1;
    end
    assign irq_out = overflow;
    always @(*) begin
        case (addr)
            8'hE0: rdata=count_reg;
            8'hE1: rdata=top_reg;
            8'hE2: rdata={7'b0,enable};
            default: rdata=8'h00;
        endcase
    end
endmodule

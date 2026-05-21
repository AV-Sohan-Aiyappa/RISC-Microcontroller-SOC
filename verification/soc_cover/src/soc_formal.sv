// =============================================================================
// Minimal SoC -- Formal Verification
// File        : soc_formal.sv
// Tool        : SymbiYosys + Yosys 0.62 + yosys-smtbmc
//
// Uses `bind` to attach property checkers INSIDE each target module.
// This gives direct access to local signals without hierarchical references,
// which Yosys 0.62 does not support correctly in formal mode.
//
// Structure:
//   formal_top          — instantiates soc_top, holds bind statements
//   props_ctrl          — 18 properties bound inside control_unit
//   props_datapath      — 5 properties bound inside datapath
//   props_intr          — 2 properties bound inside intr_ctrl
//   props_cpu_core      — 2 properties bound inside cpu_core
//   props_uart          — 1 property  bound inside uart
//   props_gpio          — 1 property  bound inside gpio
//   props_reset         — 4 reset properties bound inside soc_top
//   cover_ctrl          — 8 cover points bound inside control_unit
//   cover_datapath      — 1 cover point bound inside datapath
//   cover_intr          — 1 cover point bound inside intr_ctrl
//   cover_uart          — 1 cover point bound inside uart
// =============================================================================

`timescale 1ns / 1ps

// =============================================================================
// PROPERTY MODULE 1: control_unit internals
// Bound inside control_unit — sees state, all control outputs directly
// =============================================================================
module props_ctrl (
    input wire        clk,
    input wire        rst,
    // FSM state
    input wire [3:0]  state,
    // Control outputs
    input wire        pc_load,
    input wire        pc_inc,
    input wire        ir_load,
    input wire        sp_inc,
    input wire        sp_dec,
    input wire        alu_latch,
    input wire        flag_we,
    input wire        reg_we,
    input wire        dmem_we,
    input wire        dmem_re,
    input wire        i_bit_clear,
    input wire        i_bit_set,
    input wire        irq_ack,
    input wire        irq_detected
);
    // FSM state encoding (must match control_unit localparam values exactly)
    localparam S_FETCH=4'd0,    S_DECODE=4'd1,   S_EXECUTE=4'd2;
    localparam S_MEMORY=4'd3,   S_MEMORY2=4'd4,  S_WRITEBACK=4'd5;
    localparam S_INT_PCH=4'd6,  S_INT_PCL=4'd7,  S_INT_SR=4'd8;
    localparam S_INT_CLRI=4'd9, S_INT_VEC=4'd10;
    localparam S_RETI_SR=4'd11, S_RETI_PCH=4'd12, S_RETI_PCL=4'd13;

    reg f_past_valid;
    initial f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    always @(posedge clk) begin
        if (!rst) begin

            // ── GROUP 1: SAFETY ──────────────────────────────────────────

            // P1.4: dmem read and write never both asserted simultaneously
            P1_4_no_rw_conflict:
                assert (!(dmem_we && dmem_re));

            // P1.5: pc_load and pc_inc never both asserted
            P1_5_pc_one_update:
                assert (!(pc_load && pc_inc));

            // P1.6: sp_inc and sp_dec never both asserted
            P1_6_sp_one_update:
                assert (!(sp_inc && sp_dec));

            // P1.7: FSM state always holds a legal encoding (0-13)
            P1_7_state_valid:
                assert (state <= 4'd13);

            // ── GROUP 3: PC INTEGRITY ────────────────────────────────────

            // P3.2: ir_load only asserts in FETCH
            P3_2_ir_load_fetch_only:
                assert (!ir_load || (state == S_FETCH));

            // ── GROUP 4: STACK DISCIPLINE ────────────────────────────────

            // P4.1: sp_dec only fires in push states
            P4_1_sp_dec_valid:
                assert (!sp_dec ||
                        state==S_MEMORY  || state==S_MEMORY2 ||
                        state==S_INT_PCH || state==S_INT_PCL  || state==S_INT_SR);

            // P4.2: sp_inc only fires in pop states
            P4_2_sp_inc_valid:
                assert (!sp_inc ||
                        state==S_MEMORY   || state==S_MEMORY2  ||
                        state==S_RETI_SR  || state==S_RETI_PCH || state==S_RETI_PCL);

            // ── GROUP 5: FSM TRANSITION DISCIPLINE ──────────────────────

            if (f_past_valid) begin
                // P5.1: FETCH → DECODE
                if ($past(state) == S_FETCH)
                    P5_1_fetch_decode: assert (state == S_DECODE);

                // P5.2: DECODE → EXECUTE
                if ($past(state) == S_DECODE)
                    P5_2_decode_execute: assert (state == S_EXECUTE);

                // P5.3-P5.7: Interrupt entry sequence in order
                if ($past(state) == S_INT_PCH)
                    P5_3_int_pch_pcl: assert (state == S_INT_PCL);

                if ($past(state) == S_INT_PCL)
                    P5_4_int_pcl_sr: assert (state == S_INT_SR);

                if ($past(state) == S_INT_SR)
                    P5_5_int_sr_clri: assert (state == S_INT_CLRI);

                if ($past(state) == S_INT_CLRI)
                    P5_6_int_clri_vec: assert (state == S_INT_VEC);

                if ($past(state) == S_INT_VEC)
                    P5_7_int_vec_fetch: assert (state == S_FETCH);

                // P5.8-P5.9: RETI sequence in order
                if ($past(state) == S_RETI_SR)
                    P5_8_reti_sr_pch: assert (state == S_RETI_PCH);

                if ($past(state) == S_RETI_PCH)
                    P5_9_reti_pch_pcl: assert (state == S_RETI_PCL);
            end

            // ── GROUP 6: DATAPATH CONTROL SIGNAL DISCIPLINE ─────────────

            // P6.1: alu_latch only asserts in EXECUTE
            P6_1_alu_latch:
                assert (!alu_latch || (state == S_EXECUTE));

            // P6.2: flag_we only asserts in WRITEBACK
            P6_2_flag_we:
                assert (!flag_we || (state == S_WRITEBACK));

            // P6.3: reg_we only asserts in WRITEBACK
            P6_3_reg_we:
                assert (!reg_we || (state == S_WRITEBACK));

            // ── GROUP 7: INTERRUPT PROTOCOL ──────────────────────────────

            // P7.1: irq_ack only asserts during INT_PCH
            P7_1_irq_ack:
                assert (!irq_ack || (state == S_INT_PCH));

            // P7.2: i_bit_clear only asserts during INT_CLRI
            P7_2_ibit_clr:
                assert (!i_bit_clear || (state == S_INT_CLRI));

            // P7.3: i_bit_set only asserts during RETI_SR
            P7_3_ibit_set:
                assert (!i_bit_set || (state == S_RETI_SR));

        end // if (!rst)
    end // always

    // ── COVER POINTS (8 of 11) ───────────────────────────────────────────
    C1_execute:      cover property (state == S_EXECUTE);
    C2_memory:       cover property (state == S_MEMORY);
    C3_memory2:      cover property (state == S_MEMORY2);
    C4_writeback:    cover property (state == S_WRITEBACK);
    C5_int_pch:      cover property (state == S_INT_PCH);
    C6_int_vec:      cover property (state == S_INT_VEC);
    C7_reti_sr:      cover property (state == S_RETI_SR);
    C8_reti_pcl:     cover property (state == S_RETI_PCL);

endmodule


// =============================================================================
// PROPERTY MODULE 2: datapath internals
// Bound inside datapath — sees pc, sp, sr directly
// =============================================================================
module props_datapath (
    input wire        clk,
    input wire        rst,
    input wire [11:0] pc,
    input wire [7:0]  sp,
    input wire [7:0]  sr,
    input wire        pc_load,
    input wire        pc_inc
);
    reg f_past_valid;
    initial f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    wire i_bit = sr[7];

    always @(posedge clk) begin
        if (!rst) begin

            // P1.1: PC always within 12-bit range
            P1_1_pc_range:   assert (pc <= 12'hFFF);

            // P1.2: SP never below 0x80
            P1_2_sp_low:     assert (sp >= 8'h80);

            // P1.3: SP never above 0xBF
            P1_3_sp_high:    assert (sp <= 8'hBF);

            // P3.1: PC only changes if pc_load or pc_inc was asserted last cycle
            if (f_past_valid && !$past(pc_load) && !$past(pc_inc))
                P3_1_pc_stable: assert (pc == $past(pc));

        end
    end

    // C9: Stack was actually used (SP dropped below reset value)
    C9_stack_used: cover property (sp < 8'hBF);

endmodule


// =============================================================================
// PROPERTY MODULE 3: intr_ctrl internals
// Bound inside intr_ctrl — sees pending, i_bit directly
// =============================================================================
module props_intr (
    input wire clk,
    input wire rst,
    input wire pending,
    input wire i_bit,
    input wire irq_ack
);
    reg f_past_valid;
    initial f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    always @(posedge clk) begin
        if (!rst && f_past_valid) begin
            // P7.5: irq_ack clears pending on the very next cycle
            if ($past(irq_ack))
                P7_5_ack_clears: assert (pending == 1'b0);
        end
    end

    // C10: Interrupt is deliverable (pending AND I-bit both high)
    C10_irq_deliverable: cover property (pending && i_bit);

endmodule


// =============================================================================
// PROPERTY MODULE 4: cpu_core internals
// Bound inside cpu_core — sees dmem_addr, dmem_we, dmem_addr_src,
// and the i_bit (via flags output)
// =============================================================================
module props_cpu (
    input wire        clk,
    input wire        rst,
    input wire [7:0]  dmem_addr,
    input wire        dmem_we,
    input wire        dmem_addr_src,
    input wire [3:0]  flags,       // {I,N,Z,C} from datapath
    input wire [3:0]  state        // from ctrl — re-exposed here for P6.4/P4.3/P7.4
);
    localparam S_MEMORY=4'd3,  S_MEMORY2=4'd4;
    localparam S_INT_PCH=4'd6, S_INT_PCL=4'd7, S_INT_SR=4'd8;

    reg f_past_valid;
    initial f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    wire i_bit = flags[3];

    always @(posedge clk) begin
        if (!rst) begin

            // P4.3: Stack writes always target SRAM region (0x80-0xBF)
            P4_3_stack_in_sram:
                assert (!(dmem_we && dmem_addr_src) ||
                        (dmem_addr >= 8'h80 && dmem_addr <= 8'hBF));

            // P6.4: SRAM writes only in valid memory-access states
            P6_4_sram_write:
                assert (!(dmem_we && (dmem_addr <= 8'hBF)) ||
                        state==S_MEMORY  || state==S_MEMORY2 ||
                        state==S_INT_PCH || state==S_INT_PCL  || state==S_INT_SR);

            // P7.4: Interrupt entry requires I-bit was set in previous cycle
            if (f_past_valid && (state == S_INT_PCH))
                P7_4_irq_needs_ibit: assert ($past(i_bit));

        end
    end
endmodule


// =============================================================================
// PROPERTY MODULE 5: uart internals
// Bound inside uart — sees tx_busy directly
// =============================================================================
module props_uart (
    input wire clk,
    input wire rst,
    input wire tx_busy
);
    // Liveness counter: tx_busy must deassert within 1200 cycles
    reg [10:0] tx_count;
    always @(posedge clk) begin
        if (rst || !tx_busy) tx_count <= 11'd0;
        else                 tx_count <= tx_count + 11'd1;
    end

    always @(posedge clk) begin
        if (!rst)
            // P8.2: UART cannot lock up (tx_busy forever)
            P8_2_uart_liveness: assert (tx_count < 11'd1200);
    end

    // C11: UART TX actually starts
    C11_uart_active: cover property (tx_busy);

endmodule


// =============================================================================
// PROPERTY MODULE 6: gpio internals
// Bound inside gpio — sees dir_reg, addr, we directly
// =============================================================================
module props_gpio (
    input wire       clk,
    input wire       rst,
    input wire [7:0] dir_reg,
    input wire [7:0] addr,
    input wire       we
);
    reg f_past_valid;
    initial f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    always @(posedge clk) begin
        if (!rst && f_past_valid) begin
            // P8.1: GPIO OE register only changes on a write to address 0xC0
            if (!(we && ($past(addr) == 8'hC0)))
                P8_1_gpio_oe_stable: assert (dir_reg == $past(dir_reg));
        end
    end
endmodule


// =============================================================================
// PROPERTY MODULE 7: reset correctness
// Bound inside soc_top — sees rst directly (no hierarchy needed)
// Checks what the CPU's outputs look like one cycle after reset deasserts.
// We re-expose the needed signals as inputs from soc_top's perspective.
// =============================================================================
module props_reset (
    input wire        clk,
    input wire        rst,
    input wire [3:0]  ctrl_state,   // from u_cpu.u_ctrl.state
    input wire [11:0] dp_pc,        // from u_cpu.u_datapath.pc
    input wire [7:0]  dp_sp,        // from u_cpu.u_datapath.sp
    input wire [7:0]  dp_sr         // from u_cpu.u_datapath.sr
);
    reg f_past_valid;
    initial f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    localparam S_FETCH = 4'd0;

    always @(posedge clk) begin
        if (f_past_valid && $past(rst) && !rst) begin
            // P2.1: FSM in FETCH after reset
            P2_1_reset_state: assert (ctrl_state == S_FETCH);
            // P2.2: PC = 0 after reset
            P2_2_reset_pc:    assert (dp_pc == 12'h000);
            // P2.3: SP = 0xBF after reset
            P2_3_reset_sp:    assert (dp_sp == 8'hBF);
            // P2.4: I-bit = 0 after reset
            P2_4_reset_ibit:  assert (dp_sr[7] == 1'b0);
        end
    end
endmodule


// =============================================================================
// BIND STATEMENTS + FORMAL TOP
// =============================================================================

// Attach props_ctrl INSIDE control_unit
// All port names match control_unit's local signal names exactly
bind control_unit props_ctrl u_props_ctrl (
    .clk         (clk),
    .rst         (rst),
    .state       (state),
    .pc_load     (pc_load),
    .pc_inc      (pc_inc),
    .ir_load     (ir_load),
    .sp_inc      (sp_inc),
    .sp_dec      (sp_dec),
    .alu_latch   (alu_latch),
    .flag_we     (flag_we),
    .reg_we      (reg_we),
    .dmem_we     (dmem_we),
    .dmem_re     (dmem_re),
    .i_bit_clear (i_bit_clear),
    .i_bit_set   (i_bit_set),
    .irq_ack     (irq_ack),
    .irq_detected(irq_detected)
);

// Attach props_datapath INSIDE datapath
bind datapath props_datapath u_props_dp (
    .clk     (clk),
    .rst     (rst),
    .pc      (pc),
    .sp      (sp),
    .sr      (sr),
    .pc_load (pc_load),
    .pc_inc  (pc_inc)
);

// Attach props_intr INSIDE intr_ctrl
bind intr_ctrl props_intr u_props_intr (
    .clk     (clk),
    .rst     (rst),
    .pending (pending),
    .i_bit   (i_bit),
    .irq_ack (irq_ack)
);

// Attach props_cpu INSIDE cpu_core
bind cpu_core props_cpu u_props_cpu (
    .clk          (clk),
    .rst          (rst),
    .dmem_addr    (dmem_addr),
    .dmem_we      (dmem_we),
    .dmem_addr_src(dmem_addr_src),
    .flags        (u_ctrl.flags),
    .state        (u_ctrl.state)
);

// Attach props_uart INSIDE uart
bind uart props_uart u_props_uart (
    .clk     (clk),
    .rst     (rst),
    .tx_busy (tx_busy)
);

// Attach props_gpio INSIDE gpio
bind gpio props_gpio u_props_gpio (
    .clk     (clk),
    .rst     (rst),
    .dir_reg (dir_reg),
    .addr    (addr),
    .we      (we)
);

// Attach props_reset INSIDE soc_top
bind soc_top props_reset u_props_reset (
    .clk        (clk),
    .rst        (rst),
    .ctrl_state (u_cpu.u_ctrl.state),
    .dp_pc      (u_cpu.u_datapath.pc),
    .dp_sp      (u_cpu.u_datapath.sp),
    .dp_sr      (u_cpu.u_datapath.sr)
);

// =============================================================================
// FORMAL TOP MODULE
// =============================================================================
module formal_top (
    input wire        clk,
    input wire        rst,
    input wire        ext_irq,
    input wire        uart_rx,
    input wire [7:0]  gpio_in
);
    wire        uart_tx;
    wire [7:0]  gpio_out;
    wire [7:0]  gpio_oe;

    // Formal observation ports — driven directly from soc_top internals
    wire [3:0]  fml_state;
    wire [7:0]  fml_sp;
    wire        fml_pending;
    wire        fml_ibit;
    wire        fml_tx_busy;

    soc_top dut (
        .clk         (clk),
        .rst         (rst),
        .ext_irq     (ext_irq),
        .uart_rx     (uart_rx),
        .uart_tx     (uart_tx),
        .gpio_out    (gpio_out),
        .gpio_oe     (gpio_oe),
        .gpio_in     (gpio_in),
        .fml_state   (fml_state),
        .fml_sp      (fml_sp),
        .fml_pending (fml_pending),
        .fml_ibit    (fml_ibit),
        .fml_tx_busy (fml_tx_busy)
    );

    // =========================================================================
    // COVER POINTS (11)
    // Driven from fml_* ports — real driven signals, not hierarchical refs.
    // sby cover mode finds these $cover cells in formal_top directly.
    // =========================================================================
    localparam S_EXECUTE=4'd2, S_MEMORY=4'd3,  S_MEMORY2=4'd4, S_WRITEBACK=4'd5;
    localparam S_INT_PCH=4'd6, S_INT_VEC=4'd10;
    localparam S_RETI_SR=4'd11, S_RETI_PCL=4'd13;

    always @(posedge clk) begin
        if (!rst) begin
            C1_execute:          cover (fml_state == S_EXECUTE);
            C2_memory:           cover (fml_state == S_MEMORY);
            C3_memory2:          cover (fml_state == S_MEMORY2);
            C4_writeback:        cover (fml_state == S_WRITEBACK);
            C5_int_pch:          cover (fml_state == S_INT_PCH);
            C6_int_vec:          cover (fml_state == S_INT_VEC);
            C7_reti_sr:          cover (fml_state == S_RETI_SR);
            C8_reti_pcl:         cover (fml_state == S_RETI_PCL);
            C9_stack_used:       cover (fml_sp < 8'hBF);
            C10_irq_deliverable: cover (fml_pending && fml_ibit);
            C11_uart_active:     cover (fml_tx_busy);
        end
    end

endmodule

//==============================================================================
// adc_time_merge.v
//
// Two-channel ADC timestamp time-calibration ingress and ordered merge.
//
// Overview
// --------
// Each channel (A/B) has an independent 12-bit low timestamp tag (wraps
// 4095 -> 0), an independent round identifier, and a progress/watermark
// report.  adc_channel reconstructs the comparable full key
//     key = {round, tag}
// and separates old-round (late) arrivals from the normal 64-entry cache.
//
// Normal merge order
// ------------------
// The merge always offers the smallest reconstructed key among the two
// channel heads:
//   - both heads valid            : compare keys; equal key -> A wins
//                                   (same instant: channel A first)
//   - only A head valid / B empty : A may be offered only after B has a
//                                   confirmed progress report whose key is
//                                   >= A's head key.  The B report guarantees
//                                   B cannot later produce a sample earlier
//                                   than its watermark, so emission is safe.
//   - symmetric for B.
// A channel with no data is never declared ended; the merge simply waits.
// A sufficient progress report is exactly what lets the other side advance.
//
// Late reporting
// --------------
// Late samples leave through a SEPARATE valid/ready stream (late_*), with
// channel id and per-channel sequence marker.  Its arbiter and pop logic are
// fully independent of the normal dequeue, so a late transfer and a normal
// merge transfer can occur in the same cycle without the late report ever
// consuming a normal output slot.
//
// Backpressure
// ------------
// Per-channel normal cache is 64 entries (parameter FIFO_AW=6).  When the
// selected queue is full the channel s_ready deasserts; the source must hold
// the sample.  No normal sample is silently dropped.
//
// Synthesizable Verilog-2001; only clocked always blocks hold state and all
// arbitration is continuous assignment -> no latches.
//==============================================================================
`timescale 1ns / 1ps

module adc_time_merge #(
    parameter integer TAG_W        = 12,
    parameter integer ROUND_W      = 8,
    parameter integer DATA_W       = 16,
    parameter integer FIFO_AW      = 6,    // per-channel normal depth 64
    parameter integer LATE_AW      = 6,    // per-channel late depth 64
    parameter integer SEQ_W        = 16,
    parameter integer LATE_THRESH  = 32    // "more than 32 marked late" status
)(
    input  wire              clk,
    input  wire              rst_n,        // asynchronous active-low reset

    //========================== Channel A ingress ==========================
    input  wire              a_valid,
    output wire              a_ready,
    input  wire [TAG_W-1:0]  a_tag,
    input  wire [ROUND_W-1:0] a_round,
    input  wire [DATA_W-1:0] a_data,
    input  wire              a_prog_valid,
    input  wire [TAG_W-1:0]  a_prog_tag,
    input  wire [ROUND_W-1:0] a_prog_round,
    output wire              a_prog_ok,

    //========================== Channel B ingress ==========================
    input  wire              b_valid,
    output wire              b_ready,
    input  wire [TAG_W-1:0]  b_tag,
    input  wire [ROUND_W-1:0] b_round,
    input  wire [DATA_W-1:0] b_data,
    input  wire              b_prog_valid,
    input  wire [TAG_W-1:0]  b_prog_tag,
    input  wire [ROUND_W-1:0] b_prog_round,
    output wire              b_prog_ok,

    //===================== Normal ordered merged output ===================
    output wire              m_valid,
    input  wire              m_ready,
    output wire [TAG_W-1:0]  m_tag,
    output wire [ROUND_W-1:0] m_round,
    output wire [DATA_W-1:0]  m_data,
    output wire              m_chan,      // 0 = A, 1 = B
    output wire              m_tie,        // 1: A won an equal-key (same tick)

    //==================== Independent late-sample report ==================
    output wire              late_valid,
    input  wire              late_ready,
    output wire [TAG_W-1:0]  late_tag,
    output wire [ROUND_W-1:0] late_round,
    output wire [DATA_W-1:0]  late_data,
    output wire [SEQ_W-1:0]   late_seq,   // per-channel marker/index (1-based)
    output wire              late_chan,   // 0 = A, 1 = B
    output wire [15:0]       late_total,  // cumulative accepted late samples
    output wire              late_gt32,   // late_total > LATE_THRESH

    //============================== Status ================================
    output wire [7:0]        a_count,     // A normal occupancy
    output wire [7:0]        b_count,     // B normal occupancy
    output wire [7:0]        a_late_count, // A late queue occupancy
    output wire [7:0]        b_late_count // B late queue occupancy
);

    localparam integer KW = TAG_W + ROUND_W;

    //--------------------------------------------------------------------------
    // Per-channel ingress submodules
    //--------------------------------------------------------------------------
    wire [KW-1:0]   a_nkey, a_lkey, a_pkey;
    wire [DATA_W-1:0] a_ndata, a_ldata;
    wire [SEQ_W-1:0] a_lseq;
    wire            a_nempty, a_lempty;
    wire            a_npop, a_lpop;
    wire            a_laccept;

    wire [KW-1:0]   b_nkey, b_lkey, b_pkey;
    wire [DATA_W-1:0] b_ndata, b_ldata;
    wire [SEQ_W-1:0] b_lseq;
    wire            b_nempty, b_lempty;
    wire            b_npop, b_lpop;
    wire            b_laccept;

    adc_channel #(
        .TAG_W   (TAG_W),
        .ROUND_W (ROUND_W),
        .DATA_W  (DATA_W),
        .FIFO_AW (FIFO_AW),
        .LATE_AW (LATE_AW),
        .SEQ_W   (SEQ_W)
    ) u_ch_a (
        .clk          (clk),
        .rst_n        (rst_n),
        .s_valid      (a_valid),
        .s_ready      (a_ready),
        .s_tag        (a_tag),
        .s_round      (a_round),
        .s_data       (a_data),
        .p_valid      (a_prog_valid),
        .p_tag        (a_prog_tag),
        .p_round      (a_prog_round),
        .p_ok         (a_prog_ok),
        .p_key        (a_pkey),
        .n_empty      (a_nempty),
        .n_key        (a_nkey),
        .n_data       (a_ndata),
        .n_pop        (a_npop),
        .l_empty      (a_lempty),
        .l_seq        (a_lseq),
        .l_key        (a_lkey),
        .l_data       (a_ldata),
        .l_pop        (a_lpop),
        .n_count      (a_count),
        .l_count      (a_late_count),
        .l_accept     (a_laccept)
    );

    adc_channel #(
        .TAG_W   (TAG_W),
        .ROUND_W (ROUND_W),
        .DATA_W  (DATA_W),
        .FIFO_AW (FIFO_AW),
        .LATE_AW (LATE_AW),
        .SEQ_W   (SEQ_W)
    ) u_ch_b (
        .clk          (clk),
        .rst_n        (rst_n),
        .s_valid      (b_valid),
        .s_ready      (b_ready),
        .s_tag        (b_tag),
        .s_round      (b_round),
        .s_data       (b_data),
        .p_valid      (b_prog_valid),
        .p_tag        (b_prog_tag),
        .p_round      (b_prog_round),
        .p_ok         (b_prog_ok),
        .p_key        (b_pkey),
        .n_empty      (b_nempty),
        .n_key        (b_nkey),
        .n_data       (b_ndata),
        .n_pop        (b_npop),
        .l_empty      (b_lempty),
        .l_seq        (b_lseq),
        .l_key        (b_lkey),
        .l_data       (b_ldata),
        .l_pop        (b_lpop),
        .n_count      (b_count),
        .l_count      (b_late_count),
        .l_accept     (b_laccept)
    );

    //--------------------------------------------------------------------------
    // Normal merge arbitration — actual chronological key order.
    //--------------------------------------------------------------------------
    wire a_has = ~a_nempty;
    wire b_has = ~b_nempty;

    // A is safe to grant when:
    //  (a) B has a buffered head: direct key comparison (tie -> A), or
    //  (b) B is empty but has CONFIRMED a progress watermark covering A's
    //      head key: B can no longer produce anything earlier.
    wire a_grant = a_has && (
        b_has ? (a_nkey <= b_nkey)
              : (b_prog_ok && (a_nkey <= b_pkey))
    );

    // B is granted only on a strictly smaller key when both heads exist
    // (equal keys go to A), or under the symmetric progress rule.
    wire b_grant = b_has && (
        a_has ? (b_nkey < a_nkey)
              : (a_prog_ok && (b_nkey <= a_pkey))
    );

    wire m_hs = m_valid && m_ready;

    assign m_valid = a_grant || b_grant;
    assign m_chan = a_grant ? 1'b0 : 1'b1;       // 0=A, 1=B

    wire [KW-1:0] m_key = a_grant ? a_nkey : b_nkey;
    assign m_tag   = m_key[TAG_W-1:0];
    assign m_round = m_key[KW-1:TAG_W];
    assign m_data  = a_grant ? a_ndata : b_ndata;

    // Tie marker: both channel heads sit on the same reconstructed instant.
    // The grant above selects A; m_tie is asserted on that A transfer.
    assign m_tie = m_valid && a_has && b_has && (a_nkey == b_nkey);

    // Pop the selected normal FIFO exactly on the output handshake.
    assign a_npop = m_hs && a_grant;
    assign b_npop = m_hs && b_grant;

    //--------------------------------------------------------------------------
    // Independent late-report arbiter.
    // Fixed priority A then B (fairness is irrelevant to correctness because
    // each late record is individually listed on the same report stream and
    // the two source queues have independent handshakes).  This logic shares
    // NO state with the normal merge: late transfers never stall or consume
    // a normal dequeue cycle.
    //--------------------------------------------------------------------------
    // Fixed priority A then B: B is selected only when the A late queue is
    // empty and the B late queue has a head.
    wire late_a_sel = ~a_lempty;
    wire late_b_sel = a_lempty && ~b_lempty;

    assign late_valid = late_a_sel || late_b_sel;
    assign late_chan  = late_a_sel ? 1'b0 : 1'b1;

    wire [KW-1:0] late_key = late_a_sel ? a_lkey : b_lkey;
    assign late_tag   = late_key[TAG_W-1:0];
    assign late_round = late_key[KW-1:TAG_W];
    assign late_data  = late_a_sel ? a_ldata : b_ldata;
    assign late_seq   = late_a_sel ? a_lseq  : b_lseq;

    wire late_hs = late_valid && late_ready;
    assign a_lpop = late_hs && late_a_sel;
    assign b_lpop = late_hs && late_b_sel;

    //--------------------------------------------------------------------------
    // System-wide marked-late accounting (both channels).
    //--------------------------------------------------------------------------
    reg [15:0] late_total_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            late_total_r <= 16'd0;
        else
            late_total_r <= late_total_r +
                            {15'b0, a_laccept} +
                            {15'b0, b_laccept};
    end

    assign late_total = late_total_r;
    assign late_gt32  = (late_total_r > LATE_THRESH);

endmodule

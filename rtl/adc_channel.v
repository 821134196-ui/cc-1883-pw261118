//==============================================================================
// adc_channel.v
//
// One ADC channel's time-calibration ingress.
//
// Reconstructed ordering key:
//     key[KW-1:0] = { round[ROUND_W-1:0], tag[TAG_W-1:0] }
// where tag is the low 12 bits of the free-running ADC timestamp (it wraps
// 4095 -> 0) and round is the independent wrap/round identifier.  Comparing
// the concatenation makes an old-round sample whose low tag equals a
// new-round tag unambiguously older.
//
// Progress report:
//   A one-cycle pulse on p_valid loads p_key = {p_round,p_tag} and sets
//   p_ok.  The report certifies that the source will no longer present valid
//   samples strictly older than p_key ("before the reported instant").
//
// Classification at ingress (only for samples arriving AFTER a confirmed
// progress report):
//   is_late = p_ok && (cur_key < p_key)
//   -> late FIFO  : independently reported on the late channel, with a
//                    per-channel monotonic sequence number (the marker/index)
//   -> normal FIFO: the 64-entry cache consumed by the global merge
//
// Backpressure:
//   s_ready selects !full of the FIFO that the current sample would enter.
//   A stalled source holds valid/data until ready; no accepted sample is
//   dropped.  If the late queue is full, late-classified samples also apply
//   backpressure to the source.
//
// Synthesizable Verilog-2001; every state element is clocked, no latches.
//==============================================================================
`timescale 1ns / 1ps

module adc_channel #(
    parameter integer TAG_W   = 12,
    parameter integer ROUND_W = 8,
    parameter integer DATA_W  = 16,
    parameter integer FIFO_AW = 6,    // normal cache depth = 64
    parameter integer LATE_AW = 6,    // late report queue depth = 64
    parameter integer SEQ_W   = 16
)(
    input  wire              clk,
    input  wire              rst_n,

    // ---------------- sample ingress (valid/ready) ----------------
    input  wire              s_valid,
    output wire              s_ready,
    input  wire [TAG_W-1:0]  s_tag,
    input  wire [ROUND_W-1:0] s_round,
    input  wire [DATA_W-1:0]  s_data,

    // ---------------- progress / watermark report ----------------
    input  wire              p_valid,   // one-cycle load pulse
    input  wire [TAG_W-1:0]  p_tag,
    input  wire [ROUND_W-1:0] p_round,
    output wire              p_ok,       // at least one report confirmed
    output wire [TAG_W+ROUND_W-1:0] p_key,

    // ---------------- normal FIFO head + merge pop ----------------
    output wire              n_empty,
    output wire [TAG_W+ROUND_W-1:0] n_key,
    output wire [DATA_W-1:0] n_data,
    input  wire              n_pop,

    // ---------------- late FIFO head + late arbiter pop -----------
    output wire              l_empty,
    output wire [SEQ_W-1:0]  l_seq,
    output wire [TAG_W+ROUND_W-1:0] l_key,
    output wire [DATA_W-1:0] l_data,
    input  wire              l_pop,

    // ---------------- status ----------------
    output wire [7:0]        n_count,   // normal occupancy (0..64)
    output wire [7:0]        l_count,    // late occupancy (0..64)
    output wire              l_accept   // pulse: a late sample accepted
);

    localparam integer KW      = TAG_W + ROUND_W;
    localparam integer NENTRY_W = KW + DATA_W;
    localparam integer LENTRY_W = SEQ_W + KW + DATA_W;

    // Reconstructed full ordering key from the independent round id + tag.
    wire [KW-1:0] cur_key = {s_round, s_tag};

    //--------------------------------------------------------------------------
    // Progress watermark register.  Only a confirmed (received) report may
    // gate classification / merge advancement.
    //--------------------------------------------------------------------------
    reg [KW-1:0] prog_key_r;
    reg          prog_seen_r;

    assign p_ok  = prog_seen_r;
    assign p_key = prog_key_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prog_seen_r <= 1'b0;
            prog_key_r  <= {KW{1'b0}};
        end else if (p_valid) begin
            prog_seen_r <= 1'b1;
            prog_key_r  <= {p_round, p_tag};
        end
    end

    // Late iff a confirmed progress point exists and this arrival is strictly
    // older than it (typical full-wrap old-round same-tag injection).
    wire is_late = prog_seen_r && (cur_key < prog_key_r);

    //--------------------------------------------------------------------------
    // Backpressure ready: the source may present a new sample only when the
    // destination queue for its classification has room.
    //--------------------------------------------------------------------------
    wire n_full;
    wire l_full;

    assign s_ready = is_late ? (~l_full) : (~n_full);

    wire s_hs     = s_valid && s_ready;
    wire n_wr_en  = s_hs && !is_late;
    wire l_wr_en  = s_hs &&  is_late;

    assign l_accept = l_wr_en;

    //--------------------------------------------------------------------------
    // Normal 64-entry cache.  Entry = {key, data}.
    //--------------------------------------------------------------------------
    wire [FIFO_AW:0] n_cnt;
    wire [NENTRY_W-1:0] n_rd;

    adc_fifo #(
        .WIDTH (NENTRY_W),
        .AW    (FIFO_AW)
    ) u_normal_fifo (
        .clk     (clk),
        .rst_n   (rst_n),
        .wr_en   (n_wr_en),
        .wr_data ({cur_key, s_data}),
        .full    (n_full),
        .rd_en   (n_pop),
        .rd_data (n_rd),
        .empty   (n_empty),
        .count   (n_cnt)
    );

    assign {n_key, n_data} = n_rd;
    assign n_count = {{(8-(FIFO_AW+1)){1'b0}}, n_cnt};

    //--------------------------------------------------------------------------
    // Late-report queue.  Entry = {per-channel sequence, key, data}.
    // The sequence is the per-record marker / listing index.
    //--------------------------------------------------------------------------
    reg [SEQ_W-1:0] lseq_cnt;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            lseq_cnt <= {SEQ_W{1'b0}};
        else if (l_wr_en)
            lseq_cnt <= lseq_cnt + 1'b1;
    end

    wire [LATE_AW:0] l_cnt;
    wire [LENTRY_W-1:0] l_rd;

    adc_fifo #(
        .WIDTH (LENTRY_W),
        .AW    (LATE_AW)
    ) u_late_fifo (
        .clk     (clk),
        .rst_n   (rst_n),
        .wr_en   (l_wr_en),
        .wr_data ({lseq_cnt + 1'b1, cur_key, s_data}),
        .full    (l_full),
        .rd_en   (l_pop),
        .rd_data (l_rd),
        .empty   (l_empty),
        .count   (l_cnt)
    );

    assign {l_seq, l_key, l_data} = l_rd;
    assign l_count = {{(8-(LATE_AW+1)){1'b0}}, l_cnt};

endmodule

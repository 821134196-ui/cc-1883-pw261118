//==============================================================================
// tb_adc_merge.v
//
// Self-checking testbench for adc_time_merge.
//
// The stimulus generator derives tag (low 12 bits) and round from a single
// monotonic FULL TIME integer:
//       tag   = full_time[11:0]
//       round = full_time >> 12
// so both channels physically cross 4095 -> 0 (round 0 -> round 1).
//
// Scenarios (each with independent expected-scoreboard checks on BOTH the
// normal ordered output and the independent late-report channel):
//   P1  Full wrap 4095->0 on both channels; in the new round inject an
//       old-round (round 0) sample carrying the SAME low tag 5 as the new
//       round normal sample at full time 4101; progress A confirms the
//       4102 boundary first.  The old sample must go to the late channel,
//       and a late transfer must occur in the same cycle as a normal
//       dequeue without consuming it.
//   P2  Normal same-instant pairs (identical reconstructed keys on A/B):
//       expected order is A then B at every equal key, with m_tie on A.
//   P3  Slow-channel idle + confirmed progress: B has no samples and no
//       progress initially; A must be held (no output) until B's watermark
//       is confirmed and covers A's head; then all A samples flow in order.
//   P4  More than 32 marked late samples (35 A + 3 B) queued with the late
//       consumer stalled; every record is individually listed with a
//       per-channel sequence marker; late_total == 39 and late_gt32 == 1.
//   P5/P6  Over-budget input bursts (80 on A, 70 on B) while the normal
//          output is stalled: each per-channel cache stops at exactly 64 and
//          deasserts ready (backpressure, valid held); after draining, all
//          samples arrive in order with zero loss.
//
// Run (Icarus):
//   iverilog -g2012 -Wall -o build/sim.vvp rtl/adc_fifo.v \
//       rtl/adc_time_merge.v tb/tb_adc_merge.v
//   vvp build/sim.vvp
//
// Outputs (written to the build/ directory when the run script is used):
//   build/adc_merge_wave.vcd   waveform for GTKWave
//   build/sim_output_log.txt   independent textual record of both streams
//==============================================================================
`timescale 1ns / 1ps

module tb_adc_merge;

    localparam integer TAG_W   = 12;
    localparam integer ROUND_W = 8;
    localparam integer DATA_W  = 16;
    localparam integer KW      = TAG_W + ROUND_W;   // 20
    localparam integer SEQ_W   = 16;
    localparam integer CAP     = 1024;

    //--------------------------------------------------------------------------
    // Clock / reset
    //--------------------------------------------------------------------------
    reg clk = 1'b0;
    always #5 clk = ~clk;          // 10 ns period (100 MHz)

    reg rst_n;

    //--------------------------------------------------------------------------
    // DUT interface signals
    //--------------------------------------------------------------------------
    reg               a_valid;
    wire              a_ready;
    reg  [TAG_W-1:0]  a_tag;
    reg  [ROUND_W-1:0] a_round;
    reg  [DATA_W-1:0]  a_data;
    reg               a_prog_valid;
    reg  [TAG_W-1:0]  a_prog_tag;
    reg  [ROUND_W-1:0] a_prog_round;
    wire              a_prog_ok;

    reg               b_valid;
    wire              b_ready;
    reg  [TAG_W-1:0]  b_tag;
    reg  [ROUND_W-1:0] b_round;
    reg  [DATA_W-1:0]  b_data;
    reg               b_prog_valid;
    reg  [TAG_W-1:0]  b_prog_tag;
    reg  [ROUND_W-1:0] b_prog_round;
    wire              b_prog_ok;

    wire              m_valid;
    reg               m_ready;
    wire [TAG_W-1:0]  m_tag;
    wire [ROUND_W-1:0] m_round;
    wire [DATA_W-1:0]  m_data;
    wire              m_chan;
    wire              m_tie;

    wire              late_valid;
    reg               late_ready;
    wire [TAG_W-1:0]  late_tag;
    wire [ROUND_W-1:0] late_round;
    wire [DATA_W-1:0]  late_data;
    wire [SEQ_W-1:0]   late_seq;
    wire              late_chan;
    wire [15:0]       late_total;
    wire              late_gt32;

    wire [7:0]        a_count, b_count;
    wire [7:0]        a_late_count, b_late_count;

    //--------------------------------------------------------------------------
    // DUT
    //--------------------------------------------------------------------------
    adc_time_merge #(
        .TAG_W       (TAG_W),
        .ROUND_W     (ROUND_W),
        .DATA_W      (DATA_W),
        .FIFO_AW     (6),     // 64 entries per channel
        .LATE_AW     (6),
        .SEQ_W       (SEQ_W),
        .LATE_THRESH (32)
    ) dut (
        .clk           (clk),
        .rst_n         (rst_n),

        .a_valid       (a_valid),
        .a_ready       (a_ready),
        .a_tag         (a_tag),
        .a_round       (a_round),
        .a_data        (a_data),
        .a_prog_valid  (a_prog_valid),
        .a_prog_tag    (a_prog_tag),
        .a_prog_round   (a_prog_round),
        .a_prog_ok     (a_prog_ok),

        .b_valid       (b_valid),
        .b_ready       (b_ready),
        .b_tag         (b_tag),
        .b_round       (b_round),
        .b_data        (b_data),
        .b_prog_valid  (b_prog_valid),
        .b_prog_tag    (b_prog_tag),
        .b_prog_round   (b_prog_round),
        .b_prog_ok     (b_prog_ok),

        .m_valid       (m_valid),
        .m_ready       (m_ready),
        .m_tag         (m_tag),
        .m_round       (m_round),
        .m_data        (m_data),
        .m_chan        (m_chan),
        .m_tie         (m_tie),

        .late_valid    (late_valid),
        .late_ready    (late_ready),
        .late_tag      (late_tag),
        .late_round    (late_round),
        .late_data     (late_data),
        .late_seq      (late_seq),
        .late_chan     (late_chan),
        .late_total    (late_total),
        .late_gt32     (late_gt32),

        .a_count       (a_count),
        .b_count       (b_count),
        .a_late_count  (a_late_count),
        .b_late_count  (b_late_count)
    );

    //--------------------------------------------------------------------------
    // Golden stimulus helpers: full time integer -> tag / round / data
    //--------------------------------------------------------------------------
    function [TAG_W-1:0] ftag;
        input integer t;
        ftag = t[TAG_W-1:0];
    endfunction

    function [ROUND_W-1:0] frnd;
        input integer t;
        frnd = t >> 12;                 // one round per 4096 low ticks
    endfunction

    // Reconstructed 20-bit key = {round[7:0], tag[11:0]} of a full time int.
    function [KW-1:0] fkey;
        input integer t;
        fkey = t[KW-1:0];
    endfunction

    function [DATA_W-1:0] dataA;
        input integer t;
        dataA = {4'hA, t[11:0]};        // 0xAxxx, low tag in the low 12 bits
    endfunction

    function [DATA_W-1:0] dataB;
        input integer t;
        dataB = {4'hB, t[11:0]};        // 0xBxxx
    endfunction

    function [DATA_W-1:0] lateDataA;
        input integer k;
        lateDataA = 16'hA500 | k[15:0];
    endfunction

    function [DATA_W-1:0] lateDataB;
        input integer k;
        lateDataB = 16'hB500 | k[15:0];
    endfunction

    //--------------------------------------------------------------------------
    // Captured output records (independent monitors)
    //--------------------------------------------------------------------------
    reg [KW-1:0]  g_m_key   [0:CAP-1];
    reg [DATA_W-1:0] g_m_data [0:CAP-1];
    reg           g_m_chan  [0:CAP-1];
    reg           g_m_tie   [0:CAP-1];
    integer       g_m_cnt;

    reg [KW-1:0]  g_l_key   [0:CAP-1];
    reg [DATA_W-1:0] g_l_data [0:CAP-1];
    reg [SEQ_W-1:0] g_l_seq  [0:CAP-1];
    reg           g_l_chan  [0:CAP-1];
    integer       g_l_cnt;

    // Expected (scoreboard) records for the current phase slice
    reg [KW-1:0]  e_m_key   [0:CAP-1];
    reg [DATA_W-1:0] e_m_data [0:CAP-1];
    reg           e_m_chan  [0:CAP-1];
    reg           e_m_tie   [0:CAP-1];
    integer       e_m_n;

    reg [KW-1:0]  e_l_key   [0:CAP-1];
    reg [DATA_W-1:0] e_l_data [0:CAP-1];
    reg [SEQ_W-1:0] e_l_seq  [0:CAP-1];
    reg           e_l_chan  [0:CAP-1];
    integer       e_l_n;

    integer m_base;
    integer l_base;

    integer errors;
    integer checks;
    integer ing_both;
    integer out_both;
    integer a_stall_cyc;
    integer b_stall_cyc;

    integer logfd;

    initial begin
        errors      = 0;
        checks      = 0;
        g_m_cnt     = 0;
        g_l_cnt     = 0;
        e_m_n       = 0;
        e_l_n       = 0;
        ing_both    = 0;
        out_both    = 0;
        a_stall_cyc = 0;
        b_stall_cyc = 0;
        logfd = $fopen("build/sim_output_log.txt", "w");
        if (logfd == 0)
            logfd = $fopen("sim_output_log.txt", "w");
    end

    // Waveform dump
    initial begin
        $dumpfile("build/adc_merge_wave.vcd");
        $dumpvars(0, tb_adc_merge);
    end

    // Global watchdog
    initial begin
        #2000000;
        $display("WATCHDOG TIMEOUT: errors=%0d normal=%0d late=%0d",
                 errors, g_m_cnt, g_l_cnt);
        if (logfd != 0) $fclose(logfd);
        $finish(1);
    end

    //--------------------------------------------------------------------------
    // Independent passive monitors: capture both output streams, count the
    // special same-cycle events, and log an independent ordered record.
    //--------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst_n) begin
            // ---- normal stream ----
            if (m_valid && m_ready) begin
                g_m_key[g_m_cnt]  = {m_round, m_tag};
                g_m_data[g_m_cnt] = m_data;
                g_m_chan[g_m_cnt] = m_chan;
                g_m_tie[g_m_cnt] = m_tie;
                if (logfd != 0)
                    $fdisplay(logfd,
                        "%0t NORMAL #%0d chan=%0d round=%0d tag=%03x key=%05x data=%04x tie=%0d",
                        $time, g_m_cnt, m_chan, m_round, m_tag,
                        {m_round, m_tag}, m_data, m_tie);
                g_m_cnt = g_m_cnt + 1;
            end

            // ---- late stream ----
            if (late_valid && late_ready) begin
                g_l_key[g_l_cnt]  = {late_round, late_tag};
                g_l_data[g_l_cnt] = late_data;
                g_l_seq[g_l_cnt]  = late_seq;
                g_l_chan[g_l_cnt] = late_chan;
                if (logfd != 0)
                    $fdisplay(logfd,
                        "%0t LATE   #%0d chan=%0d seq=%05d round=%0d tag=%03x key=%05x data=%04x",
                        $time, g_l_cnt, late_chan, late_seq, late_round,
                        late_tag, {late_round, late_tag}, late_data);
                g_l_cnt = g_l_cnt + 1;
            end

            // ---- same-cycle event counters ----
            if ((a_valid && a_ready) && (b_valid && b_ready))
                ing_both = ing_both + 1;
            if ((m_valid && m_ready) && (late_valid && late_ready))
                out_both = out_both + 1;
            if (a_valid && !a_ready)
                a_stall_cyc = a_stall_cyc + 1;
            if (b_valid && !b_ready)
                b_stall_cyc = b_stall_cyc + 1;
        end
    end

    //--------------------------------------------------------------------------
    // Handshake payload-stability protocol checker: while valid is asserted
    // and ready is low, payload/chan must not change.
    //--------------------------------------------------------------------------
    reg [KW-1:0]   pm_key, pl_key;
    reg [DATA_W-1:0] pm_data, pl_data;
    reg            pm_chan, pm_valid, pm_ready;
    reg            pl_chan, pl_valid, pl_ready;

    always @(posedge clk) begin
        if (!rst_n) begin
            pm_valid <= 1'b0; pm_ready <= 1'b0;
            pl_valid <= 1'b0; pl_ready <= 1'b0;
            pm_key <= {KW{1'bx}}; pl_key <= {KW{1'bx}};
        end else begin
            if (pm_valid && !pm_ready) begin
                checks = checks + 1;
                if (({m_round, m_tag} !== pm_key) ||
                    (m_data !== pm_data) || (m_chan !== pm_chan)) begin
                    errors = errors + 1;
                    $display("PROTO ERROR: normal payload changed during stall @%0t", $time);
                end
            end
            if (pl_valid && !pl_ready) begin
                checks = checks + 1;
                if (({late_round, late_tag} !== pl_key) ||
                    (late_data !== pl_data) || (late_chan !== pl_chan)) begin
                    errors = errors + 1;
                    $display("PROTO ERROR: late payload changed during stall @%0t", $time);
                end
            end
            pm_valid <= m_valid;
            pm_ready <= m_ready;
            pm_key   <= {m_round, m_tag};
            pm_data  <= m_data;
            pm_chan  <= m_chan;
            pl_valid <= late_valid;
            pl_ready <= late_ready;
            pl_key   <= {late_round, late_tag};
            pl_data  <= late_data;
            pl_chan  <= late_chan;
        end
    end

    //--------------------------------------------------------------------------
    // Stimulus tasks
    //--------------------------------------------------------------------------
    // One blocking, fully-handshaked sample on A (payload driven at negedge,
    // held until the posedge handshake, deasserted at the following negedge).
    task send_a;
        input [TAG_W-1:0]  tag;
        input [ROUND_W-1:0] rnd;
        input [DATA_W-1:0] dat;
        begin
            @(negedge clk);
            a_tag   = tag;
            a_round = rnd;
            a_data  = dat;
            a_valid = 1'b1;
            wait (a_ready === 1'b1);
            @(posedge clk);
            @(negedge clk);
            a_valid = 1'b0;
        end
    endtask

    task send_b;
        input [TAG_W-1:0]  tag;
        input [ROUND_W-1:0] rnd;
        input [DATA_W-1:0] dat;
        begin
            @(negedge clk);
            b_tag   = tag;
            b_round = rnd;
            b_data  = dat;
            b_valid = 1'b1;
            wait (b_ready === 1'b1);
            @(posedge clk);
            @(negedge clk);
            b_valid = 1'b0;
        end
    endtask

    // One-cycle progress pulse on A / B, boundary given as a full time int.
    task prog_a;
        input [TAG_W-1:0]  tag;
        input [ROUND_W-1:0] rnd;
        begin
            @(negedge clk);
            a_prog_tag   = tag;
            a_prog_round = rnd;
            a_prog_valid = 1'b1;
            @(posedge clk);
            @(negedge clk);
            a_prog_valid = 1'b0;
        end
    endtask

    task prog_b;
        input [TAG_W-1:0]  tag;
        input [ROUND_W-1:0] rnd;
        begin
            @(negedge clk);
            b_prog_tag   = tag;
            b_prog_round = rnd;
            b_prog_valid = 1'b1;
            @(posedge clk);
            @(negedge clk);
            b_prog_valid = 1'b0;
        end
    endtask

    task prog_a_t;
        input integer t;
        begin prog_a(ftag(t), frnd(t)); end
    endtask

    task prog_b_t;
        input integer t;
        begin prog_b(ftag(t), frnd(t)); end
    endtask

    // P1 directed same-cycle INGRESS pair:
    //   A: old-round (round 0) tag 5  -> must classify as late
    //   B: new-round (round 1) tag 6 at full time 4102 -> normal
    // Both valid are launched at one negedge and handshake together.
    task send_p1_dual;
        begin
            @(negedge clk);
            a_tag   = 12'd5;
            a_round = 8'd0;
            a_data  = dataA(5);          // 0xA005, same low tag as t=4101
            a_valid = 1'b1;

            b_tag   = 12'd6;              // 4102 -> tag 6, round 1
            b_round = 8'd1;
            b_data  = dataB(4102);        // 0xB006
            b_valid = 1'b1;

            wait ((a_ready === 1'b1) && (b_ready === 1'b1));
            @(posedge clk);
            @(negedge clk);
            a_valid = 1'b0;
            b_valid = 1'b0;
        end
    endtask

    // Full-rate burst driver (one candidate sample per cycle).  Holds valid
    // and payload while the channel ready is low, so the DUT backpressure is
    // exercised exactly as a real over-budget source would experience it.
    task burst_a;
        input integer n;
        input integer t0;
        integer i;
        begin
            i = 0;
            @(negedge clk);
            a_tag   = ftag(t0);
            a_round = frnd(t0);
            a_data  = dataA(t0);
            a_valid = 1'b1;
            while (i < n) begin
                @(posedge clk);
                if (a_ready === 1'b1) begin
                    i = i + 1;
                    if (i < n) begin
                        @(negedge clk);
                        a_tag   = ftag(t0 + i);
                        a_round = frnd(t0 + i);
                        a_data  = dataA(t0 + i);
                    end else begin
                        @(negedge clk);
                        a_valid = 1'b0;
                    end
                end
            end
        end
    endtask

    task burst_b;
        input integer n;
        input integer t0;
        integer i;
        begin
            i = 0;
            @(negedge clk);
            b_tag   = ftag(t0);
            b_round = frnd(t0);
            b_data  = dataB(t0);
            b_valid = 1'b1;
            while (i < n) begin
                @(posedge clk);
                if (b_ready === 1'b1) begin
                    i = i + 1;
                    if (i < n) begin
                        @(negedge clk);
                        b_tag   = ftag(t0 + i);
                        b_round = frnd(t0 + i);
                        b_data  = dataB(t0 + i);
                    end else begin
                        @(negedge clk);
                        b_valid = 1'b0;
                    end
                end
            end
        end
    endtask

    // Background burst drivers triggered by the main sequence.
    reg bp_a_go   = 1'b0;
    reg bp_a_done = 1'b0;
    reg bp_b_go   = 1'b0;
    reg bp_b_done = 1'b0;

    initial begin
        wait (bp_a_go === 1'b1);
        burst_a(80, 7000);
        bp_a_done = 1'b1;
    end

    initial begin
        wait (bp_b_go === 1'b1);
        burst_b(70, 7200);
        bp_b_done = 1'b1;
    end

    //--------------------------------------------------------------------------
    // Scoreboard construction / checking
    //--------------------------------------------------------------------------
    task em_add;
        input [KW-1:0]    k;
        input             ch;
        input [DATA_W-1:0] d;
        input             tie;
        begin
            e_m_key[e_m_n]   = k;
            e_m_data[e_m_n]  = d;
            e_m_chan[e_m_n]  = ch;
            e_m_tie[e_m_n]   = tie;
            e_m_n = e_m_n + 1;
        end
    endtask

    task el_add;
        input             ch;
        input [KW-1:0]    k;
        input [DATA_W-1:0] d;
        input [SEQ_W-1:0]  sq;
        begin
            e_l_key[e_l_n]  = k;
            e_l_data[e_l_n] = d;
            e_l_seq[e_l_n]  = sq;
            e_l_chan[e_l_n] = ch;
            e_l_n = e_l_n + 1;
        end
    endtask

    task wait_m_to;
        input integer target;
        input integer maxcyc;
        integer c;
        begin
            c = 0;
            while ((g_m_cnt < target) && (c < maxcyc)) begin
                @(negedge clk);
                c = c + 1;
            end
            if (g_m_cnt < target) begin
                errors = errors + 1;
                $display("TIMEOUT waiting normal count %0d (got %0d) @%0t",
                         target, g_m_cnt, $time);
            end
        end
    endtask

    task wait_l_to;
        input integer target;
        input integer maxcyc;
        integer c;
        begin
            c = 0;
            while ((g_l_cnt < target) && (c < maxcyc)) begin
                @(negedge clk);
                c = c + 1;
            end
            if (g_l_cnt < target) begin
                errors = errors + 1;
                $display("TIMEOUT waiting late count %0d (got %0d) @%0t",
                         target, g_l_cnt, $time);
            end
        end
    endtask

    // Wait until an output stream is actually idle; flag a stuck stream.
    task wait_m_idle;
        input integer pid;
        integer c;
        begin
            c = 0;
            while ((m_valid !== 1'b0) && (c < 1000)) begin
                @(negedge clk);
                c = c + 1;
            end
            if (m_valid !== 1'b0) begin
                errors = errors + 1;
                $display("[P%0d] FAIL: normal output still valid after drain", pid);
            end
        end
    endtask

    task wait_l_idle;
        input integer pid;
        integer c;
        begin
            c = 0;
            while ((late_valid !== 1'b0) && (c < 1000)) begin
                @(negedge clk);
                c = c + 1;
            end
            if (late_valid !== 1'b0) begin
                errors = errors + 1;
                $display("[P%0d] FAIL: late output still valid after drain", pid);
            end
        end
    endtask

    task check_m_phase;
        input integer pid;
        integer i;
        integer idx;
        begin
            if (g_m_cnt < m_base + e_m_n) begin
                errors = errors + 1;
                $display("[P%0d] FAIL: normal records missing: got=%0d expected_end=%0d",
                         pid, g_m_cnt, m_base + e_m_n);
            end
            for (i = 0; i < e_m_n; i = i + 1) begin
                idx = m_base + i;
                checks = checks + 1;
                if (g_m_cnt <= idx) begin
                    errors = errors + 1;
                    $display("[P%0d] normal #%0d missing", pid, i);
                end else begin
                    if (g_m_key[idx] !== e_m_key[i]) begin
                        errors = errors + 1;
                        $display("[P%0d] normal #%0d key mismatch: got %05x exp %05x",
                                 pid, i, g_m_key[idx], e_m_key[i]);
                    end
                    if (g_m_data[idx] !== e_m_data[i]) begin
                        errors = errors + 1;
                        $display("[P%0d] normal #%0d data mismatch: got %04x exp %04x",
                                 pid, i, g_m_data[idx], e_m_data[i]);
                    end
                    if (g_m_chan[idx] !== e_m_chan[i]) begin
                        errors = errors + 1;
                        $display("[P%0d] normal #%0d chan mismatch: got %0d exp %0d",
                                 pid, i, g_m_chan[idx], e_m_chan[i]);
                    end
                    if (g_m_tie[idx] !== e_m_tie[i]) begin
                        errors = errors + 1;
                        $display("[P%0d] normal #%0d tie flag mismatch: got %0d exp %0d",
                                 pid, i, g_m_tie[idx], e_m_tie[i]);
                    end
                end
            end
            if (g_m_cnt != m_base + e_m_n) begin
                errors = errors + 1;
                $display("[P%0d] FAIL: normal count got %0d expected %0d (slice base %0d)",
                         pid, g_m_cnt, m_base + e_m_n, m_base);
            end
            $display("[P%0d] normal scoreboard: %0d records checked (slice %0d..%0d)",
                     pid, e_m_n, m_base, m_base + e_m_n - 1);
        end
    endtask

    task check_l_phase;
        input integer pid;
        integer i;
        integer idx;
        begin
            if (g_l_cnt < l_base + e_l_n) begin
                errors = errors + 1;
                $display("[P%0d] FAIL: late records missing: got=%0d expected_end=%0d",
                         pid, g_l_cnt, l_base + e_l_n);
            end
            for (i = 0; i < e_l_n; i = i + 1) begin
                idx = l_base + i;
                checks = checks + 1;
                if (g_l_cnt <= idx) begin
                    errors = errors + 1;
                    $display("[P%0d] late #%0d missing", pid, i);
                end else begin
                    if (g_l_chan[idx] !== e_l_chan[i]) begin
                        errors = errors + 1;
                        $display("[P%0d] late #%0d chan mismatch: got %0d exp %0d",
                                 pid, i, g_l_chan[idx], e_l_chan[i]);
                    end
                    if (g_l_key[idx] !== e_l_key[i]) begin
                        errors = errors + 1;
                        $display("[P%0d] late #%0d key mismatch: got %05x exp %05x",
                                 pid, i, g_l_key[idx], e_l_key[i]);
                    end
                    if (g_l_data[idx] !== e_l_data[i]) begin
                        errors = errors + 1;
                        $display("[P%0d] late #%0d data mismatch: got %04x exp %04x",
                                 pid, i, g_l_data[idx], e_l_data[i]);
                    end
                    if (g_l_seq[idx] !== e_l_seq[i]) begin
                        errors = errors + 1;
                        $display("[P%0d] late #%0d seq mismatch: got %05d exp %05d",
                                 pid, i, g_l_seq[idx], e_l_seq[i]);
                    end
                end
            end
            if (g_l_cnt != l_base + e_l_n) begin
                errors = errors + 1;
                $display("[P%0d] FAIL: late count got %0d expected %0d (slice base %0d)",
                         pid, g_l_cnt, l_base + e_l_n, l_base);
            end
            $display("[P%0d] late scoreboard: %0d records checked (slice %0d..%0d)",
                     pid, e_l_n, l_base, l_base + e_l_n - 1);
        end
    endtask

    task check_global_order;
        integer i;
        begin
            for (i = 1; i < g_m_cnt; i = i + 1) begin
                checks = checks + 1;
                if (g_m_key[i] < g_m_key[i-1]) begin
                    errors = errors + 1;
                    $display("ORDER ERROR: normal key regress at #%0d: %05x after %05x",
                             i, g_m_key[i], g_m_key[i-1]);
                end
                if (g_m_key[i] == g_m_key[i-1]) begin
                    // Same instant must be A first then B (one sample/channel
                    // in this stimulus).
                    if ((g_m_chan[i-1] !== 1'b0) || (g_m_chan[i] !== 1'b1)) begin
                        errors = errors + 1;
                        $display("TIE ORDER ERROR at key %05x: chan[%0d]=%0d chan[%0d]=%0d",
                                 g_m_key[i], i-1, g_m_chan[i-1], i, g_m_chan[i]);
                    end
                end
                if (g_m_tie[i] === 1'b1 && g_m_chan[i] !== 1'b0) begin
                    errors = errors + 1;
                    $display("TIE FLAG ERROR: tie marker on non-A record #%0d", i);
                end
            end
            $display("Global order invariant checked over %0d normal records", g_m_cnt);
        end
    endtask

    //--------------------------------------------------------------------------
    // Main stimulus sequence
    //--------------------------------------------------------------------------
    integer i;
    integer sa0, sb0;
    integer c;

    initial begin : STIM
        // ---- initialize ----
        rst_n          = 1'b0;
        a_valid        = 1'b0;
        b_valid        = 1'b0;
        a_prog_valid   = 1'b0;
        b_prog_valid   = 1'b0;
        a_prog_tag     = 12'd0; a_prog_round = 8'd0;
        b_prog_tag     = 12'd0; b_prog_round = 8'd0;
        a_tag = 12'd0; a_round = 8'd0; a_data = 16'd0;
        b_tag = 12'd0; b_round = 8'd0; b_data = 16'd0;
        m_ready        = 1'b0;
        late_ready     = 1'b0;

        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (3) @(posedge clk);
        @(negedge clk);

        $display("==============================================================");
        $display(" tb_adc_merge start  (TAG_W=12 ROUND_W=8 cache=64)");
        $display("==============================================================");

        // Reset idle check
        checks = checks + 1;
        if ((m_valid !== 1'b0) || (late_valid !== 1'b0)) begin
            errors = errors + 1;
            $display("RESET ERROR: outputs not idle after reset");
        end
        checks = checks + 1;
        if ((g_m_cnt !== 0) || (g_l_cnt !== 0) || (late_total !== 16'd0)) begin
            errors = errors + 1;
            $display("RESET ERROR: capture/accounting not zero");
        end

        //======================================================================
        // P1: full 4095->0 wrap + one-round-old same-tag late injection
        //======================================================================
        $display("---- P1: wrap 4095->0, old-round same-tag late, simultaneous xfer ----");
        m_base = g_m_cnt;
        l_base = g_l_cnt;
        e_m_n  = 0;
        e_l_n  = 0;

        @(negedge clk);
        m_ready    = 1'b0;     // stall normal output while queueing
        late_ready = 1'b0;     // stall late output too (force same-cycle pair)

        // Expected normal order: identical full times 4090..4101 on both
        // channels -> A(t,tie) then B(t) for each instant; then B at 4102.
        for (i = 4090; i <= 4101; i = i + 1) begin
            em_add(fkey(i), 1'b0, dataA(i), 1'b1);
            em_add(fkey(i), 1'b1, dataB(i), 1'b0);
        end
        em_add(fkey(4102), 1'b1, dataB(4102), 1'b0);

        // Expected late record: A round0 tag5 (full key 5), data 0xA005,
        // A per-channel sequence 1.
        el_add(1'b0, {8'd0, 12'd5}, dataA(5), 16'd1);

        // Drive both channels across the wrap tail.
        for (i = 4090; i <= 4101; i = i + 1)
            send_a(ftag(i), frnd(i), dataA(i));
        for (i = 4090; i <= 4101; i = i + 1)
            send_b(ftag(i), frnd(i), dataB(i));

        // A progress confirms boundary full time 4102 (key {r1,tag6}).
        prog_a_t(4102);

        // Same-cycle ingress: old-round late A(tag5) + new-round normal B(4102).
        send_p1_dual();

        // Release BOTH output consumers at one negedge: the first drain cycle
        // performs a normal A@4090 transfer and the late key=5 transfer in
        // the same clock cycle.
        @(negedge clk);
        m_ready    = 1'b1;
        late_ready = 1'b1;

        wait_m_to(m_base + e_m_n, 6000);
        wait_l_to(l_base + e_l_n, 2000);
        @(negedge clk);

        check_m_phase(1);
        check_l_phase(1);

        checks = checks + 1;
        if (ing_both < 1) begin
            errors = errors + 1;
            $display("P1 FAIL: no same-cycle A+B ingress handshake observed");
        end
        checks = checks + 1;
        if (out_both < 1) begin
            errors = errors + 1;
            $display("P1 FAIL: no same-cycle normal+late output transfer observed");
        end
        checks = checks + 1;
        if (late_total !== 16'd1) begin
            errors = errors + 1;
            $display("P1 FAIL: late_total=%0d expected 1", late_total);
        end
        $display("P1 event counters: ing_both=%0d out_both=%0d", ing_both, out_both);

        // Wait until both streams are fully idle.
        wait_m_idle(1);
        wait_l_idle(1);

        //======================================================================
        // P2: normal same-instant pairs, A first at equal keys
        //======================================================================
        $display("---- P2: normal same-timestamp pairs (tie -> A first) ----");
        m_base = g_m_cnt;
        l_base = g_l_cnt;
        e_m_n  = 0;
        e_l_n  = 0;

        @(negedge clk);
        m_ready    = 1'b0;     // queue the whole tie burst first
        late_ready = 1'b1;

        for (i = 5000; i <= 5009; i = i + 1) begin
            em_add(fkey(i), 1'b0, dataA(i), 1'b1);
            em_add(fkey(i), 1'b1, dataB(i), 1'b0);
        end

        for (i = 5000; i <= 5009; i = i + 1)
            send_a(ftag(i), frnd(i), dataA(i));
        for (i = 5000; i <= 5009; i = i + 1)
            send_b(ftag(i), frnd(i), dataB(i));

        // The tie run ends with B@5009 as the lone B head after A's last
        // equal-key transfer.  Confirm A's progress at boundary 5010 so the
        // merge is allowed to emit that final B sample (the direct tie
        // comparisons for keys 5000..5009 are unaffected while both heads
        // exist).
        prog_a_t(5010);

        @(negedge clk);
        m_ready = 1'b1;
        wait_m_to(m_base + e_m_n, 6000);
        @(negedge clk);
        check_m_phase(2);
        check_l_phase(2);      // no late records expected in this slice
        wait_m_idle(2);

        //======================================================================
        // P3: slow channel B idle + progress confirmed -> A may continue
        //======================================================================
        $display("---- P3: slow B idle; merge gated until B progress covers A ----");
        m_base = g_m_cnt;
        l_base = g_l_cnt;
        e_m_n  = 0;
        e_l_n  = 0;

        @(negedge clk);
        m_ready = 1'b1;        // consumer ready, but B has no progress yet

        // First three A samples: B empty and B progress never confirmed, so
        // the merge must NOT emit anything (no declaration of B "ended").
        for (i = 6000; i <= 6002; i = i + 1)
            send_a(ftag(i), frnd(i), dataA(i));

        c = 0;
        while (c < 12) begin
            @(posedge clk); c = c + 1;
        end
        @(negedge clk);
        checks = checks + 1;
        if (g_m_cnt != m_base) begin
            errors = errors + 1;
            $display("P3 FAIL: A leaked %0d records before B progress (base=%0d)",
                     g_m_cnt - m_base, m_base);
        end
        checks = checks + 1;
        if (m_valid !== 1'b0) begin
            errors = errors + 1;
            $display("P3 FAIL: m_valid asserted while waiting for B progress");
        end

        // Full A run expected in order once the watermark is sufficient.
        for (i = 6000; i <= 6009; i = i + 1)
            em_add(fkey(i), 1'b0, dataA(i), 1'b0);

        // B progress confirms boundary full time 6010 (covers A head ..6009).
        prog_b_t(6010);

        for (i = 6003; i <= 6009; i = i + 1)
            send_a(ftag(i), frnd(i), dataA(i));

        wait_m_to(m_base + e_m_n, 6000);
        @(negedge clk);
        check_m_phase(3);
        check_l_phase(3);
        checks = checks + 1;
        if (b_prog_ok !== 1'b1) begin
            errors = errors + 1;
            $display("P3 FAIL: b_prog_ok not set");
        end
        wait_m_idle(3);

        //======================================================================
        // P4: >32 marked late samples must be listed individually
        //======================================================================
        $display("---- P4: 35 A + 3 B marked late samples (threshold 32) ----");
        m_base = g_m_cnt;
        l_base = g_l_cnt;
        e_m_n  = 0;
        e_l_n  = 0;

        @(negedge clk);
        m_ready    = 1'b1;
        late_ready = 1'b0;     // queue late reports, then check listing state

        // Advance A watermark to full time 6200; old round-0 keys 100..134
        // are all strictly older -> late.
        prog_a_t(6200);

        for (i = 0; i < 35; i = i + 1) begin
            // A per-channel late sequence continues from 1 (P1 record) -> 2..36
            send_a(12'd100 + i[11:0], 8'd0, lateDataA(100 + i));
            el_add(1'b0, {8'd0, 12'd100 + i[11:0]},
                   lateDataA(100 + i), i + 2);
        end

        // Three B late records, B sequence 1..3 (B has no prior late).
        for (i = 0; i < 3; i = i + 1) begin
            send_b(12'd200 + i[11:0], 8'd0, lateDataB(200 + i));
            el_add(1'b1, {8'd0, 12'd200 + i[11:0]},
                   lateDataB(200 + i), i + 1);
        end

        @(negedge clk);
        checks = checks + 1;
        if (late_total !== 16'd39) begin      // 1 (P1 A) + 35 + 3
            errors = errors + 1;
            $display("P4 FAIL: late_total=%0d expected 39", late_total);
        end
        checks = checks + 1;
        if (late_gt32 !== 1'b1) begin
            errors = errors + 1;
            $display("P4 FAIL: late_gt32=%0d expected 1 (total>32)", late_gt32);
        end
        checks = checks + 1;
        if (a_late_count !== 8'd35) begin
            errors = errors + 1;
            $display("P4 FAIL: a_late_count=%0d expected 35", a_late_count);
        end
        checks = checks + 1;
        if (b_late_count !== 8'd3) begin
            errors = errors + 1;
            $display("P4 FAIL: b_late_count=%0d expected 3", b_late_count);
        end

        // Release late consumer: A queue (priority) drains first, then B.
        late_ready = 1'b1;
        wait_l_to(l_base + e_l_n, 4000);
        @(negedge clk);
        check_l_phase(4);
        check_m_phase(4);      // no normal records in this phase slice
        wait_l_idle(4);

        //======================================================================
        // P5: A over-budget burst (80 > 64) with normal output stalled
        //======================================================================
        $display("---- P5: A burst 80 into 64-entry cache; expect backpressure ----");
        m_base = g_m_cnt;
        l_base = g_l_cnt;
        e_m_n  = 0;
        e_l_n  = 0;

        @(negedge clk);
        m_ready    = 1'b0;
        late_ready = 1'b1;

        // Raise B watermark to 7100 so the A-only merge grants keys 7000..7079
        // once draining starts (B itself stays idle).
        prog_b_t(7100);

        for (i = 0; i < 80; i = i + 1)
            em_add(fkey(7000 + i), 1'b0, dataA(7000 + i), 1'b0);

        bp_a_go = 1'b1;

        c = 0;
        while ((!(a_count === 8'd64) || (a_ready === 1'b1)) && (c < 3000)) begin
            @(posedge clk); c = c + 1;
        end
        checks = checks + 1;
        if (c >= 3000) begin
            errors = errors + 1;
            $display("P5 FAIL: A never reached full=64 (a_count=%0d a_ready=%0d)",
                     a_count, a_ready);
        end

        sa0 = a_stall_cyc;
        repeat (8) @(posedge clk);
        @(negedge clk);
        checks = checks + 1;
        if ((a_valid !== 1'b1) || (a_ready !== 1'b0)) begin
            errors = errors + 1;
            $display("P5 FAIL: backpressure not held: a_valid=%0d a_ready=%0d",
                     a_valid, a_ready);
        end
        checks = checks + 1;
        if ((a_stall_cyc - sa0) < 5) begin
            errors = errors + 1;
            $display("P5 FAIL: insufficient stalled cycles (%0d)", a_stall_cyc - sa0);
        end
        $display("P5: cache full at 64, ready low while valid held (stall delta=%0d)",
                 a_stall_cyc - sa0);

        // Release the normal output; the blocked burst completes and every
        // one of the 80 samples must emerge in key order.
        m_ready = 1'b1;
        wait (bp_a_done === 1'b1);
        wait_m_to(m_base + e_m_n, 8000);
        @(negedge clk);
        check_m_phase(5);
        check_l_phase(5);
        checks = checks + 1;
        if (a_count !== 8'd0) begin
            errors = errors + 1;
            $display("P5 FAIL: A occupancy after drain = %0d expected 0", a_count);
        end
        wait_m_idle(5);

        //======================================================================
        // P6: B over-budget burst (70 > 64), symmetric backpressure check
        //======================================================================
        $display("---- P6: B burst 70 into 64-entry cache; expect backpressure ----");
        m_base = g_m_cnt;
        l_base = g_l_cnt;
        e_m_n  = 0;
        e_l_n  = 0;

        @(negedge clk);
        m_ready = 1'b0;

        // Raise A watermark to 7300 so B-only grants keys 7200..7269.
        prog_a_t(7300);

        for (i = 0; i < 70; i = i + 1)
            em_add(fkey(7200 + i), 1'b1, dataB(7200 + i), 1'b0);

        bp_b_go = 1'b1;

        c = 0;
        while ((!(b_count === 8'd64) || (b_ready === 1'b1)) && (c < 3000)) begin
            @(posedge clk); c = c + 1;
        end
        checks = checks + 1;
        if (c >= 3000) begin
            errors = errors + 1;
            $display("P6 FAIL: B never reached full=64 (b_count=%0d b_ready=%0d)",
                     b_count, b_ready);
        end

        sb0 = b_stall_cyc;
        repeat (8) @(posedge clk);
        @(negedge clk);
        checks = checks + 1;
        if ((b_valid !== 1'b1) || (b_ready !== 1'b0)) begin
            errors = errors + 1;
            $display("P6 FAIL: backpressure not held: b_valid=%0d b_ready=%0d",
                     b_valid, b_ready);
        end
        checks = checks + 1;
        if ((b_stall_cyc - sb0) < 5) begin
            errors = errors + 1;
            $display("P6 FAIL: insufficient stalled cycles (%0d)", b_stall_cyc - sb0);
        end
        $display("P6: cache full at 64, ready low while valid held (stall delta=%0d)",
                 b_stall_cyc - sb0);

        m_ready = 1'b1;
        wait (bp_b_done === 1'b1);
        wait_m_to(m_base + e_m_n, 8000);
        @(negedge clk);
        check_m_phase(6);
        check_l_phase(6);
        checks = checks + 1;
        if (b_count !== 8'd0) begin
            errors = errors + 1;
            $display("P6 FAIL: B occupancy after drain = %0d expected 0", b_count);
        end
        wait_m_idle(6);

        //======================================================================
        // Global independent ordering audit + final accounting
        //======================================================================
        check_global_order();

        checks = checks + 1;
        if (late_total !== 16'd39) begin
            errors = errors + 1;
            $display("FINAL FAIL: late_total=%0d expected 39", late_total);
        end
        checks = checks + 1;
        if (late_gt32 !== 1'b1) begin
            errors = errors + 1;
            $display("FINAL FAIL: late_gt32=%0d", late_gt32);
        end
        checks = checks + 1;
        if (g_m_cnt !== 205) begin   // 25+20+10+80+70
            errors = errors + 1;
            $display("FINAL FAIL: total normal records=%0d expected 205", g_m_cnt);
        end
        checks = checks + 1;
        if (g_l_cnt !== 39) begin     // 1+35+3
            errors = errors + 1;
            $display("FINAL FAIL: total late records=%0d expected 39", g_l_cnt);
        end

        $display("==============================================================");
        $display(" SIMULATION SUMMARY: checks=%0d errors=%0d", checks, errors);
        $display(" normal_outputs=%0d (expect 205)  late_outputs=%0d (expect 39)",
                 g_m_cnt, g_l_cnt);
        $display(" same_cycle_ingress_pairs=%0d  same_cycle_output_pairs=%0d",
                 ing_both, out_both);
        if (errors == 0)
            $display(" RESULT: PASS");
        else
            $display(" RESULT: FAIL");
        $display(" waveform: build/adc_merge_wave.vcd");
        $display(" log:      build/sim_output_log.txt");
        $display("==============================================================");

        if (logfd != 0) $fclose(logfd);
        repeat (20) @(posedge clk);
        if (errors == 0)
            $finish(0);
        else
            $finish(1);
    end

endmodule

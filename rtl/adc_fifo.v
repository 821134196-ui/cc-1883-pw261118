//==============================================================================
// adc_fifo.v
//
// Generic single-clock synchronous FIFO with:
//   - depth = 2**AW (default AW=6 -> 64 entries, matching the per-channel
//     64-item cache budget)
//   - one-cycle synchronous write, combinational head read (FWFT style)
//   - Gray-free binary pointers with an extra wrap bit for full/empty
//   - occupancy count
//
// The module is written in synthesizable Verilog-2001 style.  There are no
// combinational always blocks and therefore no inferred latches.
//==============================================================================
`timescale 1ns / 1ps

module adc_fifo #(
    parameter integer WIDTH = 32,   // entry width in bits
    parameter integer AW    = 6     // address width; depth = 2**AW
)(
    input  wire             clk,
    input  wire             rst_n,      // asynchronous, active low

    input  wire             wr_en,      // write request (qualified by !full)
    input  wire [WIDTH-1:0] wr_data,
    output wire             full,

    input  wire             rd_en,      // pop current head (qualified by !empty)
    output wire [WIDTH-1:0] rd_data,    // head entry, combinational

    output wire             empty,
    output wire [AW:0]      count       // occupancy 0 .. 2**AW
);

    // Memory array: infers distributed RAM / block RAM / flip-flops depending
    // on the target and synthesis options.
    reg [WIDTH-1:0] mem [0:(1<<AW)-1];

    reg [AW:0] wr_ptr;
    reg [AW:0] rd_ptr;

    wire [AW-1:0] wr_addr = wr_ptr[AW-1:0];
    wire [AW-1:0] rd_addr = rd_ptr[AW-1:0];

    // Extra pointer bit distinguishes full from empty after a full wrap.
    assign full  = (wr_ptr[AW] != rd_ptr[AW]) &&
                   (wr_ptr[AW-1:0] == rd_ptr[AW-1:0]);
    assign empty = (wr_ptr == rd_ptr);

    // Unsigned modulo-2^(AW+1) subtraction yields the real occupancy.
    assign count = wr_ptr - rd_ptr;

    // Combinational head read.  The head is valid when !empty.
    assign rd_data = mem[rd_addr];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr <= {(AW+1){1'b0}};
            rd_ptr <= {(AW+1){1'b0}};
        end else begin
            if (wr_en && !full) begin
                mem[wr_addr] <= wr_data;
                wr_ptr <= wr_ptr + 1'b1;
            end
            if (rd_en && !empty) begin
                rd_ptr <= rd_ptr + 1'b1;
            end
        end
    end

endmodule

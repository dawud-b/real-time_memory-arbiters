module bram #(
  parameter ADDR_WIDTH = 10,
  parameter DATA_WIDTH = 32,
  parameter BE_WIDTH   = DATA_WIDTH / 8
)(
  input  wire                  clk,
  input  wire                  en_i,
  input  wire                  wr_en_i,
  input  wire [BE_WIDTH-1:0]   be_i,
  input  wire [ADDR_WIDTH-1:0] addr_i,
  input  wire [DATA_WIDTH-1:0] data_i,
  output reg  [DATA_WIDTH-1:0] data_o
);

localparam DEPTH = (1 << ADDR_WIDTH);

// No reset on mem/data_o so synthesis infers Block RAM
(* ram_style = "block" *) reg [DATA_WIDTH-1:0] mem [0:DEPTH-1];

integer k;
always @(posedge clk) begin
  if (en_i) begin
    if (wr_en_i) begin
      for (k = 0; k < BE_WIDTH; k = k + 1) begin
        if (be_i[k]) begin
          mem[addr_i][k*8 +: 8] <= data_i[k*8 +: 8];
        end
      end
    end
    data_o <= mem[addr_i];
  end
end

endmodule

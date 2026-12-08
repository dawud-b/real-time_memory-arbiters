module resource #(
  parameter TRANSACTION_CYCLES = 4,
  parameter ADDR_WIDTH         = 10,
  parameter DATA_WIDTH         = 32,
  parameter BE_WIDTH           = DATA_WIDTH / 8
)(
  input  wire                  clk,
  input  wire                  rstn,

  input  wire                  req_i,
  output reg                   ack_o,

  input  wire [ADDR_WIDTH-1:0] addr_i,
  input  wire [DATA_WIDTH-1:0] data_i,
  input  wire [BE_WIDTH-1:0]   be_i,
  input  wire                  wr_en_i,
  output wire [DATA_WIDTH-1:0] data_o
);

localparam RES_IDLE    = 2'd0;
localparam RES_BUSY    = 2'd1;
localparam RES_RELEASE = 2'd2;

reg [1:0]  state;
reg [15:0] cnt;

wire mem_en;
assign mem_en = (state == RES_IDLE) && req_i;

bram #(
  .ADDR_WIDTH(ADDR_WIDTH),
  .DATA_WIDTH(DATA_WIDTH),
  .BE_WIDTH  (BE_WIDTH)
) MEM (
  .clk     (clk),
  .en_i    (mem_en),
  .wr_en_i (wr_en_i),
  .be_i    (be_i),
  .addr_i  (addr_i),
  .data_i  (data_i),
  .data_o  (data_o)
);

always @(posedge clk, negedge rstn) begin
  if (!rstn) begin
    state <= RES_IDLE;
    ack_o <= 1'b0;
    cnt   <= 16'd0;
  end else begin
    case (state)
      RES_IDLE: begin
        ack_o <= 1'b0;
        if (req_i) begin
          ack_o <= 1'b1;
          cnt   <= TRANSACTION_CYCLES - 1;
          state <= (TRANSACTION_CYCLES > 1) ? RES_BUSY : RES_RELEASE;
        end
      end

      RES_BUSY: begin
        if (cnt == 16'd0) begin
          ack_o <= 1'b0;
          state <= RES_RELEASE;
        end else begin
          ack_o <= 1'b1;
          cnt   <= cnt - 16'd1;
        end
      end

      RES_RELEASE: begin
        ack_o <= 1'b0;
        if (!req_i) begin
          state <= RES_IDLE;
        end
      end

      default: begin
        state <= RES_IDLE;
        ack_o <= 1'b0;
        cnt   <= 16'd0;
      end
    endcase
  end
end

endmodule

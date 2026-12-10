module arb_system #(
  parameter NUM_REQUESTERS     = 4,
  parameter TRANSACTION_CYCLES = 4,
  parameter ADDR_WIDTH         = 10,
  parameter DATA_WIDTH         = 32,
  parameter BE_WIDTH           = DATA_WIDTH / 8,
  parameter DEADLINE_WIDTH     = 16
)(
  input  wire                                     clk,
  input  wire                                     rstn,
  input  wire [1:0]                               policy,

  input  wire [NUM_REQUESTERS-1:0]                s_req_i,
  input  wire [NUM_REQUESTERS*ADDR_WIDTH-1:0]     s_addr_i,
  input  wire [NUM_REQUESTERS*DATA_WIDTH-1:0]     s_data_i,
  input  wire [NUM_REQUESTERS*BE_WIDTH-1:0]       s_be_i,
  input  wire [NUM_REQUESTERS-1:0]                s_wr_en_i,
  input  wire [NUM_REQUESTERS*DEADLINE_WIDTH-1:0] s_deadline_i,
  output wire [NUM_REQUESTERS-1:0]                s_ack_o,
  output wire [DATA_WIDTH-1:0]                    s_data_o
);

wire                  m_req;
wire                  m_ack;
wire [ADDR_WIDTH-1:0] m_addr;
wire [DATA_WIDTH-1:0] m_wdata;
wire [DATA_WIDTH-1:0] m_rdata;
wire [BE_WIDTH-1:0]   m_be;
wire                  m_wr_en;

arbiter #(
  .NUM_REQUESTERS(NUM_REQUESTERS),
  .ADDR_WIDTH    (ADDR_WIDTH),
  .DATA_WIDTH    (DATA_WIDTH),
  .BE_WIDTH      (BE_WIDTH),
  .DEADLINE_WIDTH(DEADLINE_WIDTH)
) u_arbiter (
  .clk         (clk),
  .rstn        (rstn),
  .policy      (policy),
  .s_req_i     (s_req_i),
  .s_addr_i    (s_addr_i),
  .s_data_i    (s_data_i),
  .s_be_i      (s_be_i),
  .s_wr_en_i   (s_wr_en_i),
  .s_deadline_i(s_deadline_i),
  .s_data_o    (s_data_o),
  .s_ack_o     (s_ack_o),
  .m_ack_i   (m_ack),
  .m_data_i  (m_rdata),
  .m_req_o   (m_req),
  .m_addr_o  (m_addr),
  .m_data_o  (m_wdata),
  .m_be_o    (m_be),
  .m_wr_en_o (m_wr_en)
);

resource #(
  .TRANSACTION_CYCLES(TRANSACTION_CYCLES),
  .ADDR_WIDTH        (ADDR_WIDTH),
  .DATA_WIDTH        (DATA_WIDTH),
  .BE_WIDTH          (BE_WIDTH)
) u_resource (
  .clk     (clk),
  .rstn    (rstn),
  .req_i   (m_req),
  .ack_o   (m_ack),
  .addr_i  (m_addr),
  .data_i  (m_wdata),
  .be_i    (m_be),
  .wr_en_i (m_wr_en),
  .data_o  (m_rdata)
);

endmodule

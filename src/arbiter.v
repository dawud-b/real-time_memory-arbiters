module arbiter #(
  parameter NUM_REQUESTERS = 4,
  parameter ADDR_WIDTH     = 10,
  parameter DATA_WIDTH     = 32,
  parameter BE_WIDTH       = DATA_WIDTH / 8,
  parameter DEADLINE_WIDTH = 16
)(
  input clk,
  input rstn,
  input [1:0] policy, // 0: highest_priority, 1: round_robin, 2: FIFO, 3: EDF

  input   [NUM_REQUESTERS-1:0]                s_req_i, // each bit corresponds to one requester
  input   [NUM_REQUESTERS*ADDR_WIDTH-1:0]     s_addr_i,
  input   [NUM_REQUESTERS*DATA_WIDTH-1:0]     s_data_i,
  input   [NUM_REQUESTERS*BE_WIDTH-1:0]       s_be_i,
  input   [NUM_REQUESTERS-1:0]                s_wr_en_i,
  input   [NUM_REQUESTERS*DEADLINE_WIDTH-1:0] s_deadline_i,
  output  [DATA_WIDTH-1:0]                    s_data_o,
  output reg [NUM_REQUESTERS-1:0]             s_ack_o, // one-hot. While high, indicates requester granted and transaction in progress.

  input                                   m_ack_i,
  input   [DATA_WIDTH-1:0]                m_data_i,
  output reg                              m_req_o,
  output  [ADDR_WIDTH-1:0]                m_addr_o,
  output  [DATA_WIDTH-1:0]                m_data_o,
  output  [BE_WIDTH-1:0]                  m_be_o,
  output                                  m_wr_en_o
);

reg [1:0] state;
localparam IDLE = 0;
localparam WAIT_ACK = 1;
localparam BUSY = 2;
localparam DONE = 3;

// --- Policy Determination ---
wire [NUM_REQUESTERS-1:0] granted; // one-hot selects granted requester
wire [NUM_REQUESTERS-1:0] HP_granted;
wire [NUM_REQUESTERS-1:0] RR_granted;
wire [NUM_REQUESTERS-1:0] FIFO_granted;
wire [NUM_REQUESTERS-1:0] EDF_granted;
wire                      rr_update;
wire                      fifo_update;

assign rr_update   = (state == BUSY) && (m_ack_i == 0) && (policy == 2'd1);
assign fifo_update = (state == BUSY) && (m_ack_i == 0) && (policy == 2'd2);

highest_priority #(NUM_REQUESTERS) HP
(
  .requesters(s_req_i),
  .granted(HP_granted)
);

round_robin #(NUM_REQUESTERS) RR
(
  .clk(clk),
  .rstn(rstn),
  .update(rr_update),
  .serviced(s_ack_o),
  .requesters(s_req_i),
  .granted(RR_granted)
);

fifo_arb #(NUM_REQUESTERS) FIFO
(
  .clk(clk),
  .rstn(rstn),
  .update(fifo_update),
  .serviced(s_ack_o),
  .requesters(s_req_i),
  .granted(FIFO_granted)
);

edf_arb #(NUM_REQUESTERS, DEADLINE_WIDTH) EDF
(
  .requesters(s_req_i),
  .deadlines(s_deadline_i),
  .granted(EDF_granted)
);

assign granted = (policy == 2'd1) ? RR_granted   :
                 (policy == 2'd2) ? FIFO_granted :
                 (policy == 2'd3) ? EDF_granted  : HP_granted;


// --- Granted Request Info Mux (controlled by latched one-hot s_ack_o) ---
wire [ADDR_WIDTH-1:0] addr_or [0:NUM_REQUESTERS];
wire [DATA_WIDTH-1:0] data_or [0:NUM_REQUESTERS];
wire [BE_WIDTH-1:0]   be_or   [0:NUM_REQUESTERS];
wire                  wren_or [0:NUM_REQUESTERS];

assign addr_or[0] = {ADDR_WIDTH{1'b0}};
assign data_or[0] = {DATA_WIDTH{1'b0}};
assign be_or[0]   = {BE_WIDTH{1'b0}};
assign wren_or[0] = 1'b0;

genvar g;
generate
  for (g = 0; g < NUM_REQUESTERS; g = g + 1) begin : gen_req_mux
    assign addr_or[g+1] = addr_or[g] | ({ADDR_WIDTH{s_ack_o[g]}} & s_addr_i[g*ADDR_WIDTH +: ADDR_WIDTH]);
    assign data_or[g+1] = data_or[g] | ({DATA_WIDTH{s_ack_o[g]}} & s_data_i[g*DATA_WIDTH +: DATA_WIDTH]);
    assign be_or[g+1]   = be_or[g]   | ({BE_WIDTH{s_ack_o[g]}}   & s_be_i[g*BE_WIDTH +: BE_WIDTH]);
    assign wren_or[g+1] = wren_or[g] | (s_ack_o[g]               & s_wr_en_i[g]);
  end
endgenerate

assign m_addr_o  = addr_or[NUM_REQUESTERS];
assign m_data_o  = data_or[NUM_REQUESTERS];
assign m_be_o    = be_or[NUM_REQUESTERS];
assign m_wr_en_o = wren_or[NUM_REQUESTERS];
assign s_data_o  = m_data_i;

// --- FSM --- 
always @(posedge clk, negedge rstn) begin
  if (rstn == 0) begin
    state   <= IDLE;
    s_ack_o <= 0;
    m_req_o <= 0;
  end
  else begin
    case (state)
      
      IDLE: begin
        // idle
        s_ack_o <= 0;
        m_req_o <= 0;
        
        // slave-side req seen. Set master-side req
        if (s_req_i != 0) begin
          s_ack_o <= granted;
          m_req_o <= 1;
          state   <= WAIT_ACK;
        end    
      end

      WAIT_ACK: begin
        // check
        if (s_req_i == 0) begin
          s_ack_o <= 0;
          m_req_o <= 0;
          state   <= IDLE;
        end
        
        // wait for ack on mem
        else begin
          m_req_o <= 1;
          if (m_ack_i == 1) state <= BUSY;
        end
      end

      BUSY: begin
        // wait for ack low
        if (m_ack_i == 0) begin
          m_req_o <= 0;
          s_ack_o <= 0;
          state   <= DONE;
        end
      end

      DONE: begin
        // wait one cycle to let requester lower req
        s_ack_o <= 0;
        state   <= IDLE;
      end
      
      default: 
        state <= IDLE;
    endcase
  end
end
  
endmodule
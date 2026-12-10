module fifo_arb #(
  parameter NUM_REQUESTERS = 4
)(
  input  wire                      clk,
  input  wire                      rstn,
  input  wire                      update,
  input  wire [NUM_REQUESTERS-1:0] serviced,
  input  wire [NUM_REQUESTERS-1:0] requesters,
  output wire [NUM_REQUESTERS-1:0] granted
);

// older[i*N + j] == 1 means requester i arrived strictly earlier than requester j
reg [NUM_REQUESTERS*NUM_REQUESTERS-1:0] older;

wire [NUM_REQUESTERS-1:0] has_older_waiter;
wire [NUM_REQUESTERS-1:0] oldest_candidates;

genvar i, j;
generate
  for (i = 0; i < NUM_REQUESTERS; i = i + 1) begin : gen_cand
    wire [NUM_REQUESTERS-1:0] older_than_i;
    for (j = 0; j < NUM_REQUESTERS; j = j + 1) begin : gen_col
      if (i == j) begin : gen_self
        assign older_than_i[j] = 1'b0;
      end else begin : gen_other
        assign older_than_i[j] = older[j*NUM_REQUESTERS + i] & requesters[j];
      end
    end
    assign has_older_waiter[i]  = |older_than_i;
    assign oldest_candidates[i] = requesters[i] & ~has_older_waiter[i];
  end
endgenerate

// Deterministic fixed-priority tie-breaker when multiple requests arrive on the same cycle
highest_priority #(NUM_REQUESTERS) HP_TIE (
  .requesters(oldest_candidates),
  .granted   (granted)
);

integer r, c;
always @(posedge clk, negedge rstn) begin
  if (!rstn) begin
    older <= {(NUM_REQUESTERS*NUM_REQUESTERS){1'b0}};
  end else begin
    for (r = 0; r < NUM_REQUESTERS; r = r + 1) begin
      for (c = 0; c < NUM_REQUESTERS; c = c + 1) begin
        if (r == c) begin
          older[r*NUM_REQUESTERS + c] <= 1'b0;
        end else if (update && serviced[r]) begin
          // Serviced requester r drops behind any other currently waiting requester c
          older[r*NUM_REQUESTERS + c] <= 1'b0;
        end else if (update && serviced[c] && requesters[r]) begin
          // Waiting requester r becomes strictly older than re-entering requester c
          older[r*NUM_REQUESTERS + c] <= 1'b1;
        end else if (!requesters[r]) begin
          older[r*NUM_REQUESTERS + c] <= 1'b0;
        end else if (!requesters[c]) begin
          older[r*NUM_REQUESTERS + c] <= 1'b1;
        end
      end
    end
  end
end

endmodule

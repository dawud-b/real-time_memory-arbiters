module round_robin #(
  parameter NUM_REQUESTERS = 4
)(
  input wire                       clk,
  input wire                       rstn,
  input wire                       update,
  input wire  [NUM_REQUESTERS-1:0] serviced,
  input wire  [NUM_REQUESTERS-1:0] requesters,
  output wire [NUM_REQUESTERS-1:0] granted
);

localparam REQ_BITS = $clog2(NUM_REQUESTERS);

reg  [REQ_BITS-1:0]       prev_req;
wire [REQ_BITS-1:0]       accept_req;
wire [REQ_BITS-1:0]       serviced_idx;
wire [NUM_REQUESTERS-1:0] mask;
wire [NUM_REQUESTERS-1:0] masked_req;
wire [NUM_REQUESTERS-1:0] masked_grant;
wire [NUM_REQUESTERS-1:0] unmasked_grant;

// counter
assign accept_req = (prev_req == NUM_REQUESTERS - 1) ? {REQ_BITS{1'b0}} : (prev_req + 1'b1);

assign mask       = {NUM_REQUESTERS{1'b1}} << accept_req;
assign masked_req = requesters & mask;

// use HP to pick whatever after current select
highest_priority #(NUM_REQUESTERS) HP_MASKED (
  .requesters(masked_req),
  .granted(masked_grant)
);

highest_priority #(NUM_REQUESTERS) HP_UNMASKED (
  .requesters(requesters),
  .granted(unmasked_grant)
);

assign granted = (|masked_req) ? masked_grant : unmasked_grant;

// encoder
genvar b, j;
generate
  for (b = 0; b < REQ_BITS; b = b + 1) begin : gen_enc_bit
    wire [NUM_REQUESTERS-1:0] bit_terms;
    for (j = 0; j < NUM_REQUESTERS; j = j + 1) begin : gen_enc_term
      assign bit_terms[j] = ((j >> b) & 1) ? serviced[j] : 1'b0;
    end
    assign serviced_idx[b] = |bit_terms;
  end
endgenerate

always @(posedge clk, negedge rstn) begin
  if (!rstn) begin
    prev_req <= NUM_REQUESTERS - 1;
  end
  else if (update && (|serviced)) begin
    prev_req <= serviced_idx;
  end
end

endmodule

module edf_arb #(
  parameter NUM_REQUESTERS = 4,
  parameter DEADLINE_WIDTH = 16
)(
  input  wire [NUM_REQUESTERS-1:0]                requesters,
  input  wire [NUM_REQUESTERS*DEADLINE_WIDTH-1:0] deadlines,
  output wire [NUM_REQUESTERS-1:0]                granted
);

genvar i, j;
generate
  for (i = 0; i < NUM_REQUESTERS; i = i + 1) begin : gen_edf_row
    wire [DEADLINE_WIDTH-1:0] dl_i;
    wire [NUM_REQUESTERS-1:0] beats;

    assign dl_i = deadlines[i*DEADLINE_WIDTH +: DEADLINE_WIDTH];

    for (j = 0; j < NUM_REQUESTERS; j = j + 1) begin : gen_edf_col
      if (i == j) begin : gen_self
        assign beats[j] = 1'b1;
      end else begin : gen_cmp
        wire [DEADLINE_WIDTH-1:0] dl_j;
        wire [DEADLINE_WIDTH-1:0] diff;
        wire                      earlier_or_tie;

        assign dl_j = deadlines[j*DEADLINE_WIDTH +: DEADLINE_WIDTH];
        assign diff = dl_i - dl_j; // modular signed difference for wrapping timestamps

        if (i < j) begin : gen_tie_win
          assign earlier_or_tie = diff[DEADLINE_WIDTH-1] | (diff == {DEADLINE_WIDTH{1'b0}});
        end else begin : gen_tie_lose
          assign earlier_or_tie = diff[DEADLINE_WIDTH-1];
        end

        assign beats[j] = ~requesters[j] | earlier_or_tie;
      end
    end

    assign granted[i] = requesters[i] & (&beats);
  end
endgenerate

endmodule

`timescale 1ns/1ps

module tb_arbiter #(
  parameter int NUM_REQUESTERS = 4
);

  localparam int ADDR_WIDTH         = 10;
  localparam int DATA_WIDTH         = 32;
  localparam int BE_WIDTH           = DATA_WIDTH / 8;
  localparam int DEADLINE_WIDTH     = 16;
  localparam int TRANSACTION_CYCLES = 4;
  localparam int CLK_PERIOD         = 10;

  logic                                     clk;
  logic                                     rstn;
  logic [1:0]                               policy;
  logic [NUM_REQUESTERS-1:0]                s_req_i;
  logic [NUM_REQUESTERS*ADDR_WIDTH-1:0]     s_addr_i;
  logic [NUM_REQUESTERS*DATA_WIDTH-1:0]     s_data_i;
  logic [NUM_REQUESTERS*BE_WIDTH-1:0]       s_be_i;
  logic [NUM_REQUESTERS-1:0]                s_wr_en_i;
  logic [NUM_REQUESTERS*DEADLINE_WIDTH-1:0] s_deadline_i;
  logic [DATA_WIDTH-1:0]                    s_data_o;
  logic [NUM_REQUESTERS-1:0]                s_ack_o;

  logic                                     m_ack_i;
  logic [DATA_WIDTH-1:0]                    m_data_i;
  logic                                     m_req_o;
  logic [ADDR_WIDTH-1:0]                    m_addr_o;
  logic [DATA_WIDTH-1:0]                    m_data_o;
  logic [BE_WIDTH-1:0]                      m_be_o;
  logic                                     m_wr_en_o;

  // Testbench control flags for the behavioral BFMs
  logic auto_release;
  logic res_stall;

  logic [NUM_REQUESTERS-1:0]                prev_s_ack;
  logic [NUM_REQUESTERS-1:0]                prev_s_req;
  logic [NUM_REQUESTERS*DEADLINE_WIDTH-1:0] prev_s_dl;
  int unsigned                              rr_exp_ptr;
  int unsigned                              err_count;
  int unsigned                              tx_count;
  int unsigned                              g_idx;

  typedef enum logic [1:0] {RES_IDLE, RES_BUSY, RES_RELEASE} res_state_t;
  res_state_t res_state;
  int unsigned res_cnt;

  arbiter #(
    .NUM_REQUESTERS(NUM_REQUESTERS),
    .ADDR_WIDTH    (ADDR_WIDTH),
    .DATA_WIDTH    (DATA_WIDTH),
    .DEADLINE_WIDTH(DEADLINE_WIDTH)
  ) dut (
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
    .m_ack_i     (m_ack_i),
    .m_data_i    (m_data_i),
    .m_req_o     (m_req_o),
    .m_addr_o    (m_addr_o),
    .m_data_o    (m_data_o),
    .m_be_o      (m_be_o),
    .m_wr_en_o   (m_wr_en_o)
  );

  initial clk = 1'b0;
  always #(CLK_PERIOD/2) clk = ~clk;

  function automatic logic [NUM_REQUESTERS-1:0] bit_oh(input int idx);
    return ({{(NUM_REQUESTERS-1){1'b0}}, 1'b1} << idx);
  endfunction

  function automatic int unsigned popcount(input logic [NUM_REQUESTERS-1:0] vec);
    int unsigned cnt;
    cnt = 0;
    for (int i = 0; i < NUM_REQUESTERS; i++) begin
      if (vec[i] === 1'b1) cnt++;
    end
    return cnt;
  endfunction

  function automatic logic [NUM_REQUESTERS-1:0] expected_hp_grant(input logic [NUM_REQUESTERS-1:0] req);
    for (int i = 0; i < NUM_REQUESTERS; i++) begin
      if (req[i]) return bit_oh(i);
    end
    return '0;
  endfunction

  function automatic logic [NUM_REQUESTERS-1:0] expected_rr_grant(
    input logic [NUM_REQUESTERS-1:0] req,
    input int unsigned               ptr
  );
    int idx;
    for (int offset = 0; offset < NUM_REQUESTERS; offset++) begin
      idx = (ptr + offset) % NUM_REQUESTERS;
      if (req[idx]) return bit_oh(idx);
    end
    return '0;
  endfunction

  function automatic logic [NUM_REQUESTERS-1:0] expected_edf_grant(
    input logic [NUM_REQUESTERS-1:0]                req,
    input logic [NUM_REQUESTERS*DEADLINE_WIDTH-1:0] dls
  );
    int best_idx;
    logic found;
    logic [DEADLINE_WIDTH-1:0] best_dl, cur_dl, diff;
    found    = 1'b0;
    best_idx = 0;
    best_dl  = '0;
    for (int i = 0; i < NUM_REQUESTERS; i++) begin
      if (req[i]) begin
        cur_dl = dls[i*DEADLINE_WIDTH +: DEADLINE_WIDTH];
        if (!found) begin
          found    = 1'b1;
          best_idx = i;
          best_dl  = cur_dl;
        end else begin
          diff = cur_dl - best_dl;
          if (diff != '0 && diff[DEADLINE_WIDTH-1]) begin
            best_idx = i;
            best_dl  = cur_dl;
          end
        end
      end
    end
    return found ? bit_oh(best_idx) : '0;
  endfunction

  function automatic int unsigned onehot_to_idx(input logic [NUM_REQUESTERS-1:0] vec);
    for (int i = 0; i < NUM_REQUESTERS; i++) begin
      if (vec[i]) return i;
    end
    return 0;
  endfunction

  task automatic check_cond(input logic cond, input string msg);
    if (!cond) begin
      $error("[%0t] FAIL: %s", $time, msg);
      err_count++;
    end
  endtask

  task automatic apply_reset(input int cycles);
    rstn         = 1'b0;
    s_req_i      = '0;
    auto_release = 1'b1;
    res_stall    = 1'b0;
    repeat (cycles) @(posedge clk);
    #1;
    check_cond(s_ack_o === '0, "s_ack_o not 0 after reset");
    check_cond(m_req_o === 1'b0, "m_req_o not 0 after reset");
    @(negedge clk);
    rstn = 1'b1;
  endtask

  // Behavioral shared resource BFM
  always @(posedge clk, negedge rstn) begin
    if (!rstn) begin
      res_state <= RES_IDLE;
      res_cnt   <= 0;
      m_ack_i   <= 1'b0;
    end 
    else begin
      case (res_state)
        RES_IDLE: begin
          m_ack_i <= 1'b0;
          if (m_req_o && !res_stall) begin
            m_ack_i   <= 1'b1;
            res_cnt   <= TRANSACTION_CYCLES - 1;
            res_state <= (TRANSACTION_CYCLES > 1) ? RES_BUSY : RES_RELEASE;
          end
        end

        RES_BUSY: begin
          if (res_cnt == 0) begin
            m_ack_i   <= 1'b0;
            res_state <= RES_RELEASE;
          end
          else begin
            m_ack_i <= 1'b1;
            res_cnt <= res_cnt - 1;
          end
        end

        RES_RELEASE: begin
          m_ack_i <= 1'b0;
          if (!m_req_o) res_state <= RES_IDLE;
        end

        default: res_state <= RES_IDLE;
      endcase
    end
  end

  // Behavioral requester release + pipeline history for registered checks
  always @(posedge clk, negedge rstn) begin
    if (!rstn) begin
      prev_s_ack <= '0;
      prev_s_req <= '0;
      prev_s_dl  <= '0;
      rr_exp_ptr <= 0;
    end else begin
      prev_s_ack <= s_ack_o;
      prev_s_req <= s_req_i;
      prev_s_dl  <= s_deadline_i;
      if (policy == 2'd1 && prev_s_ack != '0 && s_ack_o == '0) begin
        if (prev_s_req != '0) begin
          rr_exp_ptr <= (onehot_to_idx(prev_s_ack) + 1) % NUM_REQUESTERS;
        end
      end
      if (auto_release) begin
        for (int i = 0; i < NUM_REQUESTERS; i++) begin
          if (prev_s_ack[i] && !s_ack_o[i]) begin
            s_req_i[i] <= 1'b0;
          end
        end
      end
    end
  end

  // Continuous protocol, data-mux, & policy invariants
  always @(posedge clk) begin
    if (rstn) begin
      check_cond(!$isunknown(s_ack_o), "s_ack_o contains X/Z");
      check_cond(!$isunknown(m_req_o), "m_req_o contains X/Z");
      check_cond(popcount(s_ack_o) <= 1, $sformatf("s_ack_o not one-hot0: %b", s_ack_o));

      if (s_ack_o != '0) begin
        g_idx = onehot_to_idx(s_ack_o);
        check_cond(m_req_o === 1'b1, "m_req_o must be high while s_ack_o is asserted");
        check_cond(m_addr_o  === s_addr_i[g_idx*ADDR_WIDTH +: ADDR_WIDTH], "m_addr_o mux mismatch");
        check_cond(m_data_o  === s_data_i[g_idx*DATA_WIDTH +: DATA_WIDTH], "m_data_o mux mismatch");
        check_cond(m_be_o    === s_be_i[g_idx*BE_WIDTH +: BE_WIDTH],       "m_be_o mux mismatch");
        check_cond(m_wr_en_o === s_wr_en_i[g_idx],                         "m_wr_en_o mux mismatch");
      end
      check_cond(s_data_o === m_data_i, "s_data_o passthrough mismatch");

      if (prev_s_ack != '0 && s_ack_o != '0) begin
        check_cond(s_ack_o === prev_s_ack,
          $sformatf("s_ack_o changed mid-transaction: %b -> %b", prev_s_ack, s_ack_o));
      end

      if (prev_s_ack == '0 && s_ack_o != '0) begin
        if (policy == 2'd0) begin
          check_cond(s_ack_o === expected_hp_grant(prev_s_req),
            $sformatf("Wrong HP grant: prev_req=%b, got=%b", prev_s_req, s_ack_o));
        end else if (policy == 2'd1) begin
          check_cond(s_ack_o === expected_rr_grant(prev_s_req, rr_exp_ptr),
            $sformatf("Wrong RR grant (ptr=%0d): prev_req=%b, got=%b", rr_exp_ptr, prev_s_req, s_ack_o));
        end else if (policy == 2'd2) begin
          check_cond((s_ack_o & prev_s_req) == s_ack_o, "FIFO granted inactive requester");
        end else if (policy == 2'd3) begin
          check_cond(s_ack_o === expected_edf_grant(prev_s_req, prev_s_dl),
            $sformatf("Wrong EDF grant: prev_req=%b, got=%b", prev_s_req, s_ack_o));
        end
      end
    end
  end

  task automatic expect_grant_and_complete(
    input logic [NUM_REQUESTERS-1:0] exp_grant,
    input string                     label
  );
    int timeout;
    timeout = 0;
    while (s_ack_o == '0 && timeout < 20) begin
      @(posedge clk);
      #1;
      timeout++;
    end
    check_cond(s_ack_o === exp_grant,
      $sformatf("%s: expected grant %b, got %b", label, exp_grant, s_ack_o));

    timeout = 0;
    while (s_ack_o != '0 && timeout < 30) begin
      @(posedge clk);
      #1;
      timeout++;
    end
    check_cond(s_ack_o === '0 && m_req_o === 1'b0,
      $sformatf("%s: transaction did not complete cleanly", label));
    tx_count++;
  endtask

  initial begin
`ifdef DUMP_VCD
    $dumpfile("output/tb_arbiter.vcd");
    $dumpvars(0, tb_arbiter);
`endif
    err_count    = 0;
    tx_count     = 0;
    policy       = 2'd0;
    s_req_i      = '0;
    s_deadline_i = '0;
    m_data_i     = 32'hA5A5_5A5A;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH]         = 10'h100 + r;
      s_data_i[r*DATA_WIDTH +: DATA_WIDTH]         = 32'h1111_0000 + r;
      s_be_i[r*BE_WIDTH +: BE_WIDTH]               = (4'h1 << (r % BE_WIDTH));
      s_wr_en_i[r]                                 = r[0];
      s_deadline_i[r*DEADLINE_WIDTH +: DEADLINE_WIDTH] = 16'd100 + r;
    end
    auto_release = 1'b1;
    res_stall    = 1'b0;

    // 1. Reset and idle test
    apply_reset(3);
    repeat (5) begin
      @(posedge clk);
      #1;
      check_cond(s_ack_o === '0 && m_req_o === 1'b0, "Arbiter left IDLE with no requests");
    end
    $display("PASS [N=%0d]: Test 1 - Reset and idle", NUM_REQUESTERS);

    // 2. Individual requesters 0..N-1
    for (int i = 0; i < NUM_REQUESTERS; i++) begin
      @(negedge clk);
      s_req_i = bit_oh(i);
      expect_grant_and_complete(bit_oh(i), $sformatf("Single requester %0d", i));
      repeat (3) begin
        @(posedge clk);
        #1;
        check_cond(s_ack_o === '0, $sformatf("Duplicate grant after requester %0d", i));
      end
    end
    $display("PASS [N=%0d]: Test 2 - Individual requesters 0..%0d", NUM_REQUESTERS, NUM_REQUESTERS-1);

    // 3. HP: All simultaneous requests -> 0..N-1
    @(negedge clk);
    s_req_i = {NUM_REQUESTERS{1'b1}};
    for (int i = 0; i < NUM_REQUESTERS; i++) begin
      expect_grant_and_complete(bit_oh(i), $sformatf("HP All-req #%0d", i));
    end
    repeat (2) @(posedge clk);
    #1;
    check_cond(s_req_i === '0 && s_ack_o === '0, "All-req should drain to idle");
    $display("PASS [N=%0d]: Test 3 - HP simultaneous requests", NUM_REQUESTERS);

    // 4. HP: Mid-transaction higher-priority arrival
    @(negedge clk);
    s_req_i = bit_oh(NUM_REQUESTERS - 1);
    wait (s_ack_o === bit_oh(NUM_REQUESTERS - 1) && m_ack_i === 1'b1);
    @(negedge clk);
    s_req_i[0] = 1'b1;
    wait (s_ack_o === '0);
    tx_count++;
    expect_grant_and_complete(bit_oh(0), "HP mid-tx req 0");
    $display("PASS [N=%0d]: Test 4 - HP mid-transaction stability", NUM_REQUESTERS);

    // 5. Reset while busy & WAIT_ACK abort
    @(negedge clk);
    s_req_i = bit_oh(1);
    wait (s_ack_o === bit_oh(1) && m_ack_i === 1'b1);
    @(negedge clk);
    rstn = 1'b0;
    #1;
    check_cond(s_ack_o === '0 && m_req_o === 1'b0, "Async reset failed during BUSY");
    apply_reset(2);

    @(negedge clk);
    auto_release = 1'b0;
    res_stall    = 1'b1;
    s_req_i      = bit_oh(0);
    wait (s_ack_o === bit_oh(0) && m_req_o === 1'b1);
    @(negedge clk);
    s_req_i = '0;
    repeat (2) @(posedge clk);
    #1;
    check_cond(s_ack_o === '0 && m_req_o === 1'b0, "WAIT_ACK abort cleanup failed");
    res_stall    = 1'b0;
    auto_release = 1'b1;
    $display("PASS [N=%0d]: Test 5 - Reset while busy & WAIT_ACK abort", NUM_REQUESTERS);

    // 6. RR: Simultaneous requests & wraparound
    apply_reset(3);
    policy = 2'd1;
    @(negedge clk);
    s_req_i = {NUM_REQUESTERS{1'b1}};
    for (int i = 0; i < NUM_REQUESTERS; i++) begin
      expect_grant_and_complete(bit_oh(i), $sformatf("RR All-req #%0d", i));
    end
    @(posedge clk);
    @(negedge clk);
    s_req_i = bit_oh(0);
    expect_grant_and_complete(bit_oh(0), "RR advance ptr to 1");
    @(posedge clk);
    @(negedge clk);
    s_req_i = bit_oh(0) | bit_oh(2);
    expect_grant_and_complete(bit_oh(2), "RR circular search ptr=1 -> req 2");
    expect_grant_and_complete(bit_oh(0), "RR wraparound -> req 0");
    $display("PASS [N=%0d]: Test 6 - RR simultaneous, circular search, wraparound", NUM_REQUESTERS);

    // 7. FIFO: Staggered arrivals beat priority order (N-1 -> 2 -> 0)
    apply_reset(3);
    policy = 2'd2;
    @(negedge clk);
    s_req_i = bit_oh(NUM_REQUESTERS - 1);
    wait (s_ack_o === bit_oh(NUM_REQUESTERS - 1) && m_ack_i === 1'b1);
    @(negedge clk);
    s_req_i[2] = 1'b1; // arrives second
    repeat (2) @(posedge clk);
    @(negedge clk);
    s_req_i[0] = 1'b1; // arrives third (highest static index, must wait last!)
    wait (s_ack_o === '0);
    tx_count++;
    expect_grant_and_complete(bit_oh(2), "FIFO second arrival -> req 2");
    expect_grant_and_complete(bit_oh(0), "FIFO third arrival -> req 0");
    $display("PASS [N=%0d]: Test 7 - FIFO staggered arrival order", NUM_REQUESTERS);

    // 8. FIFO: Simultaneous tie-break + sustained contention without starvation
    apply_reset(2);
    policy       = 2'd2;
    auto_release = 1'b0;
    @(negedge clk);
    s_req_i = {NUM_REQUESTERS{1'b1}};
    for (int round = 0; round < 2; round++) begin
      for (int i = 0; i < NUM_REQUESTERS; i++) begin
        expect_grant_and_complete(bit_oh(i), $sformatf("FIFO sustained r%0d req%0d", round, i));
      end
    end
    @(negedge clk);
    s_req_i      = '0;
    auto_release = 1'b1;
    $display("PASS [N=%0d]: Test 8 - FIFO simultaneous tie-break & fairness", NUM_REQUESTERS);

    // 9. EDF: Earliest deadline wins, equal-deadline tie-break, wrapping timestamps
    apply_reset(3);
    policy = 2'd3;
    @(negedge clk);
    s_deadline_i[0*DEADLINE_WIDTH +: DEADLINE_WIDTH]                    = 16'd50;
    s_deadline_i[1*DEADLINE_WIDTH +: DEADLINE_WIDTH]                    = 16'd20;
    s_deadline_i[2*DEADLINE_WIDTH +: DEADLINE_WIDTH]                    = 16'd50; // tie with req 0
    s_deadline_i[(NUM_REQUESTERS-1)*DEADLINE_WIDTH +: DEADLINE_WIDTH]   = 16'd10; // earliest!
    s_req_i = bit_oh(0) | bit_oh(1) | bit_oh(2) | bit_oh(NUM_REQUESTERS - 1);
    expect_grant_and_complete(bit_oh(NUM_REQUESTERS - 1), "EDF earliest deadline (10)");
    expect_grant_and_complete(bit_oh(1),                  "EDF second deadline (20)");
    expect_grant_and_complete(bit_oh(0),                  "EDF tie-break 50 -> req 0");
    expect_grant_and_complete(bit_oh(2),                  "EDF tie-break 50 -> req 2");

    // 16-bit timestamp wraparound check: 16'hFFFC is earlier than 16'h0008
    @(posedge clk);
    @(negedge clk);
    s_deadline_i[0*DEADLINE_WIDTH +: DEADLINE_WIDTH] = 16'h0008;
    s_deadline_i[3*DEADLINE_WIDTH +: DEADLINE_WIDTH] = 16'hFFFC;
    s_req_i = bit_oh(0) | bit_oh(3);
    expect_grant_and_complete(bit_oh(3), "EDF 16-bit wraparound (FFFC before 0008)");
    expect_grant_and_complete(bit_oh(0), "EDF remaining (0008)");
    $display("PASS [N=%0d]: Test 9 - EDF priority, tie-break, and wraparound", NUM_REQUESTERS);

    $display("\nArbiter unit simulation [N=%0d] finished: %0d transactions, %0d errors",
             NUM_REQUESTERS, tx_count, err_count);
    if (err_count == 0) begin
      $display("ALL ARBITER TESTS PASSED [N=%0d]", NUM_REQUESTERS);
    end else begin
      $fatal(1, "ARBITER TESTBENCH FAILED with %0d errors", err_count);
    end
    $finish;
  end

endmodule

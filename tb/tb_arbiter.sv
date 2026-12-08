`timescale 1ns/1ps

module tb_arbiter;

  localparam int NUM_REQUESTERS     = 4;
  localparam int ADDR_WIDTH         = 10;
  localparam int DATA_WIDTH         = 32;
  localparam int BE_WIDTH           = DATA_WIDTH / 8;
  localparam int TRANSACTION_CYCLES = 4;
  localparam int CLK_PERIOD         = 10;

  logic                                clk;
  logic                                rstn;
  logic [1:0]                          policy;
  logic [NUM_REQUESTERS-1:0]           s_req_i;
  logic [NUM_REQUESTERS*ADDR_WIDTH-1:0] s_addr_i;
  logic [NUM_REQUESTERS*DATA_WIDTH-1:0] s_data_i;
  logic [NUM_REQUESTERS*BE_WIDTH-1:0]   s_be_i;
  logic [NUM_REQUESTERS-1:0]           s_wr_en_i;
  logic [DATA_WIDTH-1:0]               s_data_o;
  logic [NUM_REQUESTERS-1:0]           s_ack_o;

  logic                                m_ack_i;
  logic [DATA_WIDTH-1:0]               m_data_i;
  logic                                m_req_o;
  logic [ADDR_WIDTH-1:0]               m_addr_o;
  logic [DATA_WIDTH-1:0]               m_data_o;
  logic [BE_WIDTH-1:0]                 m_be_o;
  logic                                m_wr_en_o;

  // Testbench control flags for the behavioral BFMs
  logic auto_release;
  logic res_stall;

  logic [NUM_REQUESTERS-1:0] prev_s_ack;
  logic [NUM_REQUESTERS-1:0] prev_s_req;
  int unsigned               rr_exp_ptr;
  int unsigned               err_count;
  int unsigned               tx_count;

  // Resource BFM state: wait for m_req_o low after completion to avoid double-accept
  typedef enum logic [1:0] {RES_IDLE, RES_BUSY, RES_RELEASE} res_state_t;
  res_state_t res_state;
  int unsigned res_cnt;

  arbiter #(
    .NUM_REQUESTERS(NUM_REQUESTERS),
    .ADDR_WIDTH    (ADDR_WIDTH),
    .DATA_WIDTH    (DATA_WIDTH)
  ) dut (
    .clk       (clk),
    .rstn      (rstn),
    .policy    (policy),
    .s_req_i   (s_req_i),
    .s_addr_i  (s_addr_i),
    .s_data_i  (s_data_i),
    .s_be_i    (s_be_i),
    .s_wr_en_i (s_wr_en_i),
    .s_data_o  (s_data_o),
    .s_ack_o   (s_ack_o),
    .m_ack_i   (m_ack_i),
    .m_data_i  (m_data_i),
    .m_req_o   (m_req_o),
    .m_addr_o  (m_addr_o),
    .m_data_o  (m_data_o),
    .m_be_o    (m_be_o),
    .m_wr_en_o (m_wr_en_o)
  );

  initial clk = 1'b0;
  always #(CLK_PERIOD/2) clk = ~clk;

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
      if (req[i]) return ({{(NUM_REQUESTERS-1){1'b0}}, 1'b1} << i);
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
      if (req[idx]) return ({{(NUM_REQUESTERS-1){1'b0}}, 1'b1} << idx);
    end
    return '0;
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
    m_data_i     = 32'hA5A5_5A5A;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH] = 10'h100 + r;
      s_data_i[r*DATA_WIDTH +: DATA_WIDTH] = 32'h1111_0000 + r;
      s_be_i[r*BE_WIDTH +: BE_WIDTH]       = (4'h1 << r);
      s_wr_en_i[r]                         = r[0];
    end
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

  // Behavioral requester release: drop request bit after observing s_ack_o fall
  always @(posedge clk, negedge rstn) begin
    if (!rstn) begin
      prev_s_ack <= '0;
      prev_s_req <= '0;
      rr_exp_ptr <= 0;
    end else begin
      prev_s_ack <= s_ack_o;
      prev_s_req <= s_req_i;
      if (policy == 2'd1 && prev_s_ack != '0 && s_ack_o == '0) begin
        // Advance reference pointer after a completed RR transaction (not WAIT_ACK abort)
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

  // Continuous protocol & priority invariants
  always @(posedge clk) begin
    if (rstn) begin
      check_cond(!$isunknown(s_ack_o), "s_ack_o contains X/Z");
      check_cond(!$isunknown(m_req_o), "m_req_o contains X/Z");
      check_cond(popcount(s_ack_o) <= 1, $sformatf("s_ack_o not one-hot0: %b", s_ack_o));

      if (s_ack_o != '0) begin
        int unsigned g_idx;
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
            $sformatf("Wrong HP grant: prev_req=%b, got=%b, exp=%b",
                      prev_s_req, s_ack_o, expected_hp_grant(prev_s_req)));
        end else if (policy == 2'd1) begin
          check_cond(s_ack_o === expected_rr_grant(prev_s_req, rr_exp_ptr),
            $sformatf("Wrong RR grant (ptr=%0d): prev_req=%b, got=%b, exp=%b",
                      rr_exp_ptr, prev_s_req, s_ack_o, expected_rr_grant(prev_s_req, rr_exp_ptr)));
        end
      end
    end
  end

  // Wait for next grant and return granted mask, then wait for completion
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
    err_count    = 0;
    tx_count     = 0;
    policy       = 2'd0;
    s_req_i      = '0;
    m_data_i     = 32'hA5A5_5A5A;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH] = 10'h100 + r;
      s_data_i[r*DATA_WIDTH +: DATA_WIDTH] = 32'h1111_0000 + r;
      s_be_i[r*BE_WIDTH +: BE_WIDTH]       = (4'h1 << r);
      s_wr_en_i[r]                         = r[0];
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
    $display("PASS: Test 1 - Reset and idle");

    // 2. Individual requesters 0..3 and no duplicate service
    for (int i = 0; i < NUM_REQUESTERS; i++) begin
      @(negedge clk);
      s_req_i = ({{(NUM_REQUESTERS-1){1'b0}}, 1'b1} << i);
      expect_grant_and_complete(({{(NUM_REQUESTERS-1){1'b0}}, 1'b1} << i),
                                $sformatf("Single requester %0d", i));
      repeat (3) begin
        @(posedge clk);
        #1;
        check_cond(s_ack_o === '0, $sformatf("Duplicate grant after requester %0d", i));
      end
    end
    $display("PASS: Test 2 - Individual requesters 0..3");

    // 3. All simultaneous requests (4'b1111) -> order 0, 1, 2, 3
    @(negedge clk);
    s_req_i = 4'b1111;
    expect_grant_and_complete(4'b0001, "All-req #1 (req 0)");
    expect_grant_and_complete(4'b0010, "All-req #2 (req 1)");
    expect_grant_and_complete(4'b0100, "All-req #3 (req 2)");
    expect_grant_and_complete(4'b1000, "All-req #4 (req 3)");
    repeat (2) @(posedge clk);
    #1;
    check_cond(s_req_i === 4'b0000 && s_ack_o === 4'b0000, "All-req should drain to idle");
    $display("PASS: Test 3 - Simultaneous requests priority order");

    // 4. Competing subset (4'b1010) -> requester 1 then 3
    @(negedge clk);
    s_req_i = 4'b1010;
    expect_grant_and_complete(4'b0010, "Subset 1010 #1 (req 1)");
    expect_grant_and_complete(4'b1000, "Subset 1010 #2 (req 3)");
    $display("PASS: Test 4 - Competing subset 4'b1010");

    // 5. Higher-priority request arrives mid-transaction: active grant must hold
    @(negedge clk);
    s_req_i = 4'b0100;
    wait (s_ack_o === 4'b0100 && m_ack_i === 1'b1);
    @(negedge clk);
    s_req_i[0] = 1'b1; // Higher-priority requester 0 arrives while req 2 is BUSY
    wait (s_ack_o === 4'b0000);
    tx_count++;
    expect_grant_and_complete(4'b0001, "Mid-tx higher-priority req 0");
    $display("PASS: Test 5 - Active grant stability on mid-transaction request change");

    // 6. Reset while busy
    @(negedge clk);
    s_req_i = 4'b0010;
    wait (s_ack_o === 4'b0010 && m_ack_i === 1'b1);
    @(negedge clk);
    rstn = 1'b0;
    #1;
    check_cond(s_ack_o === 4'b0000 && m_req_o === 1'b0, "Async reset failed during BUSY");
    apply_reset(2);
    // Verify recovery after reset
    @(negedge clk);
    s_req_i = 4'b1000;
    expect_grant_and_complete(4'b1000, "Post-reset recovery req 3");
    $display("PASS: Test 6 - Reset while busy and recovery");

    // 7. Request dropped during WAIT_ACK (before resource acks)
    @(negedge clk);
    auto_release = 1'b0;
    res_stall    = 1'b1;
    s_req_i      = 4'b0001;
    wait (s_ack_o === 4'b0001 && m_req_o === 1'b1);
    @(negedge clk);
    s_req_i = 4'b0000;
    repeat (2) @(posedge clk);
    #1;
    check_cond(s_ack_o === 4'b0000 && m_req_o === 1'b0,
               "Arbiter did not return to IDLE when s_req_i dropped in WAIT_ACK");
    res_stall    = 1'b0;
    auto_release = 1'b1;
    $display("PASS: Test 7 - WAIT_ACK abort cleanup");

    // 8. Round-robin: simultaneous requests from reset pointer (0->1->2->3)
    apply_reset(3);
    policy = 2'd1;
    @(negedge clk);
    s_req_i = 4'b1111;
    expect_grant_and_complete(4'b0001, "RR All-req #1 (req 0)");
    expect_grant_and_complete(4'b0010, "RR All-req #2 (req 1)");
    expect_grant_and_complete(4'b0100, "RR All-req #3 (req 2)");
    expect_grant_and_complete(4'b1000, "RR All-req #4 (req 3, wrap)");
    $display("PASS: Test 8 - RR simultaneous requests and wraparound");

    // 9. Round-robin: circular search & wraparound (ptr=0 -> grant 0 -> ptr=1 -> 4'b0101 grants 2)
    @(posedge clk); // allow DONE turnaround auto_release to finish
    @(negedge clk);
    s_req_i = 4'b0001;
    expect_grant_and_complete(4'b0001, "RR advance ptr to 1");
    @(posedge clk); // allow DONE turnaround auto_release to clear req 0
    @(negedge clk);
    s_req_i = 4'b0101;
    expect_grant_and_complete(4'b0100, "RR circular search ptr=1 on 0101 -> req 2");
    expect_grant_and_complete(4'b0001, "RR wraparound ptr=3 on 0001 -> req 0");
    $display("PASS: Test 9 - RR circular search and wraparound");

    // 10. Round-robin: mid-transaction request change must advance pointer from serviced req
    // Current rr_exp_ptr is 1. Start req 2, assert req 0 while BUSY -> completes req 2, next ptr=3
    @(negedge clk);
    s_req_i = 4'b0100;
    wait (s_ack_o === 4'b0100 && m_ack_i === 1'b1);
    @(negedge clk);
    s_req_i = 4'b1101; // req 0 and req 3 arrive while req 2 is active
    wait (s_ack_o === 4'b0000);
    tx_count++;
    expect_grant_and_complete(4'b1000, "RR after req 2 (ptr=3) selects req 3 before req 0");
    expect_grant_and_complete(4'b0001, "RR then wraps to req 0");
    $display("PASS: Test 10 - RR mid-transaction request change");

    // 11. Round-robin: sustained contention with immediate re-requests (no starvation)
    apply_reset(2);
    policy = 2'd1;
    auto_release = 1'b0;
    @(negedge clk);
    s_req_i = 4'b1111;
    for (int round = 0; round < 2; round++) begin
      for (int r = 0; r < NUM_REQUESTERS; r++) begin
        expect_grant_and_complete(({{(NUM_REQUESTERS-1){1'b0}}, 1'b1} << r),
                                  $sformatf("RR sustained round %0d req %0d", round, r));
      end
    end
    @(negedge clk);
    s_req_i = 4'b0000;
    auto_release = 1'b1;
    $display("PASS: Test 11 - RR sustained contention fairness");
    
    $display("\n Simulation finished: %0d transactions, %0d errors", tx_count, err_count);
    if (err_count == 0) begin
      $display("ALL TESTS PASSED");
    end else begin
      $fatal(1, "TESTBENCH FAILED with %0d errors", err_count);
    end
    $finish;
  end

endmodule

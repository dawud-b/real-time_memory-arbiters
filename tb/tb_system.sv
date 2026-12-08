`timescale 1ns/1ps

module tb_system;

  localparam int NUM_REQUESTERS     = 4;
  localparam int TRANSACTION_CYCLES = 4;
  localparam int ADDR_WIDTH         = 10;
  localparam int DATA_WIDTH         = 32;
  localparam int BE_WIDTH           = DATA_WIDTH / 8;
  localparam int CLK_PERIOD         = 10;

  typedef enum logic [1:0] {MODE_MANUAL, MODE_PERIODIC, MODE_SUSTAINED} traffic_mode_t;

  logic                                 clk;
  logic                                 rstn;
  logic [1:0]                           policy;
  logic [NUM_REQUESTERS-1:0]            s_req_i;
  logic [NUM_REQUESTERS*ADDR_WIDTH-1:0] s_addr_i;
  logic [NUM_REQUESTERS*DATA_WIDTH-1:0] s_data_i;
  logic [NUM_REQUESTERS*BE_WIDTH-1:0]   s_be_i;
  logic [NUM_REQUESTERS-1:0]            s_wr_en_i;
  logic [NUM_REQUESTERS-1:0]            s_ack_o;
  logic [DATA_WIDTH-1:0]                s_data_o;

  // Second instance with TRANSACTION_CYCLES = 2 for duration parameterization check
  logic                                 rstn_2c;
  logic [NUM_REQUESTERS-1:0]            s_req_2c;
  logic [NUM_REQUESTERS-1:0]            s_ack_2c;
  logic [DATA_WIDTH-1:0]                s_data_2c;

  arb_system #(
    .NUM_REQUESTERS    (NUM_REQUESTERS),
    .TRANSACTION_CYCLES(TRANSACTION_CYCLES),
    .ADDR_WIDTH        (ADDR_WIDTH),
    .DATA_WIDTH        (DATA_WIDTH)
  ) dut (
    .clk       (clk),
    .rstn      (rstn),
    .policy    (policy),
    .s_req_i   (s_req_i),
    .s_addr_i  (s_addr_i),
    .s_data_i  (s_data_i),
    .s_be_i    (s_be_i),
    .s_wr_en_i (s_wr_en_i),
    .s_ack_o   (s_ack_o),
    .s_data_o  (s_data_o)
  );

  arb_system #(
    .NUM_REQUESTERS    (NUM_REQUESTERS),
    .TRANSACTION_CYCLES(2),
    .ADDR_WIDTH        (ADDR_WIDTH),
    .DATA_WIDTH        (DATA_WIDTH)
  ) dut_2c (
    .clk       (clk),
    .rstn      (rstn_2c),
    .policy    (2'd0),
    .s_req_i   (s_req_2c),
    .s_addr_i  ('0),
    .s_data_i  ('0),
    .s_be_i    ('0),
    .s_wr_en_i ('0),
    .s_ack_o   (s_ack_2c),
    .s_data_o  (s_data_2c)
  );

  initial clk = 1'b0;
  always #(CLK_PERIOD/2) clk = ~clk;

  // Experiment & monitor state
  traffic_mode_t mode;
  logic          monitor_en;
  int unsigned   sim_cycle;
  int unsigned   err_count;

  int unsigned   period_cfg    [NUM_REQUESTERS];
  int unsigned   deadline_cfg  [NUM_REQUESTERS];
  logic          pending       [NUM_REQUESTERS];
  logic          granted_seen  [NUM_REQUESTERS];
  logic          just_released [NUM_REQUESTERS];
  logic [NUM_REQUESTERS-1:0] prev_ack;

  int unsigned   cur_release   [NUM_REQUESTERS];
  int unsigned   cur_grant     [NUM_REQUESTERS];
  int unsigned   cur_deadline  [NUM_REQUESTERS];

  int unsigned   released_cnt  [NUM_REQUESTERS];
  int unsigned   completed_cnt [NUM_REQUESTERS];
  int unsigned   missed_cnt    [NUM_REQUESTERS];
  int unsigned   sum_req_lat   [NUM_REQUESTERS];
  int unsigned   sum_comp_lat  [NUM_REQUESTERS];
  int unsigned   max_req_lat   [NUM_REQUESTERS];
  int unsigned   max_comp_lat  [NUM_REQUESTERS];
  int unsigned   last_req_lat;
  int unsigned   last_comp_lat;
  logic          last_missed;

  task automatic check_cond(input logic cond, input string msg);
    if (!cond) begin
      $error("[%0t] FAIL: %s", $time, msg);
      err_count++;
    end
  endtask

  task automatic clear_metrics();
    sim_cycle     = 0;
    last_req_lat  = 0;
    last_comp_lat = 0;
    last_missed   = 1'b0;
    prev_ack      = '0;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      pending[r]       = 1'b0;
      granted_seen[r]  = 1'b0;
      just_released[r] = 1'b0;
      cur_release[r]   = 0;
      cur_grant[r]     = 0;
      cur_deadline[r]  = 0;
      released_cnt[r]  = 0;
      completed_cnt[r] = 0;
      missed_cnt[r]    = 0;
      sum_req_lat[r]   = 0;
      sum_comp_lat[r]  = 0;
      max_req_lat[r]   = 0;
      max_comp_lat[r]  = 0;
    end
  endtask

  task automatic reset_dut(input logic [1:0] pol, input int cycles);
    monitor_en = 1'b0;
    mode       = MODE_MANUAL;
    policy     = pol;
    rstn       = 1'b0;
    rstn_2c    = 1'b0;
    s_req_i    = '0;
    s_req_2c   = '0;
    s_addr_i   = '0;
    s_data_i   = '0;
    s_be_i     = '0;
    s_wr_en_i  = '0;
    repeat (cycles) @(posedge clk);
    #1;
    check_cond(s_ack_o === '0, "s_ack_o not 0 after reset");
    clear_metrics();
    @(negedge clk);
    rstn    = 1'b1;
    rstn_2c = 1'b1;
  endtask

  // Helper to submit a single request on the current cycle (driven at negedge)
  task automatic issue_request(
    input int                    r,
    input logic [ADDR_WIDTH-1:0] addr,
    input logic [DATA_WIDTH-1:0] wdata,
    input logic [BE_WIDTH-1:0]   be,
    input logic                  wr_en,
    input int unsigned           rel_deadline
  );
    s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH] = addr;
    s_data_i[r*DATA_WIDTH +: DATA_WIDTH] = wdata;
    s_be_i[r*BE_WIDTH +: BE_WIDTH]       = be;
    s_wr_en_i[r]                         = wr_en;
    s_req_i[r]                           = 1'b1;
    pending[r]                           = 1'b1;
    granted_seen[r]                      = 1'b0;
    cur_release[r]                       = sim_cycle;
    cur_deadline[r]                      = sim_cycle + rel_deadline;
    released_cnt[r]++;
  endtask

  // Finalize pending/overdue counts at end of an experiment and print summary
  task automatic finalize_and_report(input string exp_name);
    int unsigned tot_rel, tot_comp, tot_pend, tot_miss;
    int unsigned end_cyc;
    real         miss_rate;

    monitor_en = 1'b0;
    end_cyc    = sim_cycle;
    tot_rel    = 0;
    tot_comp   = 0;
    tot_pend   = 0;
    tot_miss   = 0;

    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      if (pending[r]) begin
        tot_pend++;
        if (end_cyc > cur_deadline[r]) begin
          missed_cnt[r]++;
        end
      end
      tot_rel  += released_cnt[r];
      tot_comp += completed_cnt[r];
      tot_miss += missed_cnt[r];
    end

    check_cond(tot_rel == (tot_comp + tot_pend),
      $sformatf("%s: count mismatch rel=%0d comp=%0d pend=%0d",
                exp_name, tot_rel, tot_comp, tot_pend));

    miss_rate = (tot_rel > 0) ? (100.0 * tot_miss / tot_rel) : 0.0;
    $display("\n=== %s (policy=%0d, cycles=%0d) ===", exp_name, policy, end_cyc);
    $display("Totals: released=%0d completed=%0d pending=%0d missed=%0d miss_rate=%.2f%% (denom=released)",
             tot_rel, tot_comp, tot_pend, tot_miss, miss_rate);
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      real avg_rl, avg_cl;
      avg_rl = (completed_cnt[r] > 0) ? (1.0 * sum_req_lat[r] / completed_cnt[r]) : 0.0;
      avg_cl = (completed_cnt[r] > 0) ? (1.0 * sum_comp_lat[r] / completed_cnt[r]) : 0.0;
      $display("  Req %0d: rel=%0d comp=%0d pend=%0d miss=%0d avg_req_lat=%.2f max_req_lat=%0d avg_comp_lat=%.2f max_comp_lat=%0d",
               r, released_cnt[r], completed_cnt[r], pending[r] ? 1 : 0, missed_cnt[r],
               avg_rl, max_req_lat[r], avg_cl, max_comp_lat[r]);
    end
  endtask

  // Monitor grant/completion timestamps (Cycle 7 convention: s_ack_o falling edge)
  // and drive requester release / periodic / sustained traffic
  always @(posedge clk) begin
    if (rstn && monitor_en) begin
      int unsigned next_cyc;
      next_cyc = sim_cycle + 1;

      for (int r = 0; r < NUM_REQUESTERS; r++) begin
        just_released[r] = 1'b0;

        // Grant observed: s_ack_o[r] rose 0 -> 1
        if (!prev_ack[r] && s_ack_o[r]) begin
          check_cond(pending[r], $sformatf("Req %0d granted without pending request", r));
          granted_seen[r] = 1'b1;
          cur_grant[r]    = sim_cycle;
        end

        // Completion observed: s_ack_o[r] fell 1 -> 0 (Cycle 7)
        if (prev_ack[r] && !s_ack_o[r]) begin
          int unsigned r_lat, c_lat;
          r_lat = cur_grant[r] - cur_release[r];
          c_lat = sim_cycle - cur_release[r];
          last_req_lat  = r_lat;
          last_comp_lat = c_lat;
          last_missed   = (sim_cycle > cur_deadline[r]);

          completed_cnt[r]++;
          sum_req_lat[r]  += r_lat;
          sum_comp_lat[r] += c_lat;
          if (r_lat > max_req_lat[r])  max_req_lat[r]  = r_lat;
          if (c_lat > max_comp_lat[r]) max_comp_lat[r] = c_lat;
          if (last_missed)             missed_cnt[r]++;

          // Requester deasserts s_req_i[r] on the posedge after observing s_ack_o[r] == 0
          s_req_i[r]       <= 1'b0;
          pending[r]        = 1'b0;
          granted_seen[r]   = 1'b0;
          just_released[r]  = 1'b1;
        end

        // Traffic generators for next cycle
        if (mode == MODE_PERIODIC) begin
          if ((next_cyc % period_cfg[r]) == 0 && !pending[r] && !just_released[r]) begin
            s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH] <= (r * 10'h010) + released_cnt[r][3:0];
            s_data_i[r*DATA_WIDTH +: DATA_WIDTH] <= 32'hA000_0000 + (r << 16) + released_cnt[r];
            s_be_i[r*BE_WIDTH +: BE_WIDTH]       <= 4'b1111;
            s_wr_en_i[r]                         <= 1'b1;
            s_req_i[r]                           <= 1'b1;
            pending[r]                            = 1'b1;
            granted_seen[r]                       = 1'b0;
            cur_release[r]                        = next_cyc;
            cur_deadline[r]                       = next_cyc + deadline_cfg[r];
            released_cnt[r]++;
          end
        end else if (mode == MODE_SUSTAINED) begin
          // Re-request immediately on the cycle after releasing previous request
          if (!pending[r] && !just_released[r]) begin
            s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH] <= (r * 10'h010);
            s_data_i[r*DATA_WIDTH +: DATA_WIDTH] <= 32'hB000_0000 + (r << 16) + released_cnt[r];
            s_be_i[r*BE_WIDTH +: BE_WIDTH]       <= 4'b1111;
            s_wr_en_i[r]                         <= 1'b1;
            s_req_i[r]                           <= 1'b1;
            pending[r]                            = 1'b1;
            granted_seen[r]                       = 1'b0;
            cur_release[r]                        = next_cyc;
            cur_deadline[r]                       = next_cyc + deadline_cfg[r];
            released_cnt[r]++;
          end
        end
      end

      prev_ack  <= s_ack_o;
      sim_cycle <= next_cyc;
    end
  end

  task automatic run_periodic_experiment(input logic [1:0] pol, input int total_cycles, input string label);
    reset_dut(pol, 3);
    period_cfg[0]   = 20; deadline_cfg[0] = 12;
    period_cfg[1]   = 30; deadline_cfg[1] = 20;
    period_cfg[2]   = 40; deadline_cfg[2] = 30;
    period_cfg[3]   = 60; deadline_cfg[3] = 45;

    // Start at cycle 0 with all 4 releasing on cycle 0
    mode       = MODE_PERIODIC;
    monitor_en = 1'b1;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      issue_request(r, r * 10'h010, 32'hA000_0000 + (r << 16), 4'b1111, 1'b1, deadline_cfg[r]);
    end

    repeat (total_cycles) @(posedge clk);
    #1;
    finalize_and_report(label);
  endtask

  task automatic run_sustained_experiment(
    input logic [1:0] pol,
    input int         total_cycles,
    input string      label
  );
    reset_dut(pol, 3);
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      deadline_cfg[r] = 25;
    end

    mode       = MODE_SUSTAINED;
    monitor_en = 1'b1;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      issue_request(r, r * 10'h010, 32'hB000_0000 + (r << 16), 4'b1111, 1'b1, deadline_cfg[r]);
    end

    repeat (total_cycles) @(posedge clk);
    #1;
    finalize_and_report(label);
  endtask

  task automatic run_simultaneous_experiment(input logic [1:0] pol, input string label);
    reset_dut(pol, 3);
    mode       = MODE_MANUAL;
    monitor_en = 1'b1;

    // Issue 4 simultaneous BRAM writes at cycle 0
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      issue_request(r, 10'h040 + r, 32'hDEAD_0000 + r, 4'b1111, 1'b1, 30);
    end
    while (completed_cnt[0] < 1 || completed_cnt[1] < 1 ||
           completed_cnt[2] < 1 || completed_cnt[3] < 1) begin
      @(posedge clk);
    end
    repeat (2) @(posedge clk);
    #1;
    finalize_and_report(label);
  endtask

  initial begin
    int unsigned hp_comp [NUM_REQUESTERS];
    int unsigned rr_comp [NUM_REQUESTERS];

    err_count = 0;
    policy    = 2'd0;

    // -------------------------------------------------------------------------
    // Metric Validation Tests (handoff Section 11.5) + Integrated BRAM Check
    // -------------------------------------------------------------------------
    reset_dut(2'd0, 3);
    mode       = MODE_MANUAL;
    monitor_en = 1'b1;

    // Exact on-deadline: single write takes req_lat=1, comp_lat=7 (Cycle 7 convention)
    issue_request(2, 10'h008, 32'h1234_ABCD, 4'b1111, 1'b1, 7);
    while (completed_cnt[2] < 1) @(posedge clk);
    @(posedge clk);
    #1;
    check_cond(last_req_lat == 1,  $sformatf("Single-tx req_lat expected 1, got %0d", last_req_lat));
    check_cond(last_comp_lat == 7, $sformatf("Single-tx comp_lat expected 7, got %0d", last_comp_lat));
    check_cond(!last_missed,       "On-deadline completion (7 <= 7) must not count as miss");

    // 1 cycle past deadline + BRAM readback verification
    repeat (2) @(posedge clk);
    @(negedge clk);
    issue_request(1, 10'h008, 32'h0000_0000, 4'b0000, 1'b0, 6);
    while (completed_cnt[1] < 1) @(posedge clk);
    @(posedge clk);
    #1;
    check_cond(last_missed, "Completion 1 cycle past deadline (7 > 6) must count as miss");
    check_cond(s_data_o === 32'h1234_ABCD,
      $sformatf("Integrated BRAM readback mismatch: got %h", s_data_o));
    finalize_and_report("Metric Validation");

    // Unfinished overdue request at simulation termination
    reset_dut(2'd0, 2);
    mode       = MODE_MANUAL;
    monitor_en = 1'b1;
    issue_request(0, 10'h001, 32'h0, 4'b0, 1'b0, 4);
    repeat (6) @(posedge clk); // sim_cycle = 6 > deadline 4 while still BUSY
    #1;
    finalize_and_report("Pending Overdue Termination");
    check_cond(missed_cnt[0] == 1 && completed_cnt[0] == 0 && released_cnt[0] == 1,
      "Pending overdue request not counted accurately");

    // Integrated parameterization check: TRANSACTION_CYCLES = 2 -> faster completion
    reset_dut(2'd0, 2);
    @(negedge clk);
    s_req_2c = 4'b0001;
    repeat (1) @(posedge clk); // grant
    repeat (4) @(posedge clk); // 1 wait_ack + 2 ack_o + 1 busy->done = 4 cycles later
    #1;
    check_cond(s_ack_2c === 4'b0000, "2-cycle integrated system did not finish in 5 cycles from grant");
    @(negedge clk);
    s_req_2c = 4'b0000;

    // Reset while active in integrated system + recovery
    reset_dut(2'd1, 2);
    mode       = MODE_MANUAL;
    monitor_en = 1'b1;
    issue_request(3, 10'h010, 32'h5555_AAAA, 4'b1111, 1'b1, 20);
    wait (s_ack_o === 4'b1000);
    repeat (2) @(posedge clk);
    @(negedge clk);
    rstn = 1'b0;
    #1;
    check_cond(s_ack_o === 4'b0000, "Integrated async reset failed during active tx");
    reset_dut(2'd1, 2);
    $display("PASS: Metric validation, BRAM integration, 2-cycle duration, and reset recovery");

    // -------------------------------------------------------------------------
    // Experiment 1: Simultaneous Requests (FP vs RR)
    // -------------------------------------------------------------------------
    run_simultaneous_experiment(2'd0, "Experiment 1: Simultaneous (Fixed Priority)");
    run_simultaneous_experiment(2'd1, "Experiment 1: Simultaneous (Round Robin)");

    // -------------------------------------------------------------------------
    // Experiment 2: Periodic Requests (FP vs RR)
    // -------------------------------------------------------------------------
    run_periodic_experiment(2'd0, 240, "Experiment 2: Periodic (Fixed Priority)");
    run_periodic_experiment(2'd1, 240, "Experiment 2: Periodic (Round Robin)");

    // -------------------------------------------------------------------------
    // Experiment 3: Sustained Contention (FP starvation vs RR fairness)
    // -------------------------------------------------------------------------
    run_sustained_experiment(2'd0, 160, "Experiment 3: Sustained Contention (Fixed Priority)");
    for (int r = 0; r < NUM_REQUESTERS; r++) hp_comp[r] = completed_cnt[r];
    run_sustained_experiment(2'd1, 160, "Experiment 3: Sustained Contention (Round Robin)");
    for (int r = 0; r < NUM_REQUESTERS; r++) rr_comp[r] = completed_cnt[r];

    check_cond(hp_comp[0] > 0 && hp_comp[3] == 0,
      $sformatf("Expected FP starvation of req 3 under sustained contention (hp_comp[0]=%0d, [3]=%0d)",
                hp_comp[0], hp_comp[3]));
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      check_cond(rr_comp[r] > 0, $sformatf("RR starved req %0d under sustained contention", r));
    end

    $display("\nSystem simulation finished: %0d errors", err_count);
    if (err_count == 0) begin
      $display("ALL SYSTEM TESTS & EXPERIMENTS PASSED");
    end else begin
      $fatal(1, "SYSTEM TESTBENCH FAILED with %0d errors", err_count);
    end
    $finish;
  end

endmodule

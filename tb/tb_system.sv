`timescale 1ns/1ps

module tb_system #(
  parameter int NUM_REQUESTERS     = 4,
  parameter int TRANSACTION_CYCLES = 4
);

  localparam int ADDR_WIDTH     = 10;
  localparam int DATA_WIDTH     = 32;
  localparam int BE_WIDTH       = DATA_WIDTH / 8;
  localparam int DEADLINE_WIDTH = 16;
  localparam int CLK_PERIOD     = 10;
  localparam int BUS_OCC_CYCLES = TRANSACTION_CYCLES + 4; // 1 arb + 1 wait_ack + TX + 1 done + 1 rel
  localparam int UNCONT_COMP    = TRANSACTION_CYCLES + 3; // Cycle 7 when TRANSACTION_CYCLES=4
  localparam int SCALE          = (NUM_REQUESTERS > 4) ? (NUM_REQUESTERS / 4) : 1;

  typedef enum logic [1:0] {MODE_MANUAL, MODE_PERIODIC, MODE_SUSTAINED, MODE_APERIODIC} traffic_mode_t;

  logic                                     clk;
  logic                                     rstn;
  logic [1:0]                               policy;
  logic [NUM_REQUESTERS-1:0]                s_req_i;
  logic [NUM_REQUESTERS*ADDR_WIDTH-1:0]     s_addr_i;
  logic [NUM_REQUESTERS*DATA_WIDTH-1:0]     s_data_i;
  logic [NUM_REQUESTERS*BE_WIDTH-1:0]       s_be_i;
  logic [NUM_REQUESTERS-1:0]                s_wr_en_i;
  logic [NUM_REQUESTERS*DEADLINE_WIDTH-1:0] s_deadline_i;
  logic [NUM_REQUESTERS-1:0]                s_ack_o;
  logic [DATA_WIDTH-1:0]                    s_data_o;

  // Second instance with TRANSACTION_CYCLES = 2 for duration check
  logic                                     rstn_2c;
  logic [NUM_REQUESTERS-1:0]                s_req_2c;
  logic [NUM_REQUESTERS-1:0]                s_ack_2c;
  logic [DATA_WIDTH-1:0]                    s_data_2c;

  arb_system #(
    .NUM_REQUESTERS    (NUM_REQUESTERS),
    .TRANSACTION_CYCLES(TRANSACTION_CYCLES),
    .ADDR_WIDTH        (ADDR_WIDTH),
    .DATA_WIDTH        (DATA_WIDTH),
    .DEADLINE_WIDTH    (DEADLINE_WIDTH)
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
    .s_ack_o     (s_ack_o),
    .s_data_o    (s_data_o)
  );

  arb_system #(
    .NUM_REQUESTERS    (NUM_REQUESTERS),
    .TRANSACTION_CYCLES(2),
    .ADDR_WIDTH        (ADDR_WIDTH),
    .DATA_WIDTH        (DATA_WIDTH),
    .DEADLINE_WIDTH    (DEADLINE_WIDTH)
  ) dut_2c (
    .clk         (clk),
    .rstn        (rstn_2c),
    .policy      (2'd0),
    .s_req_i     (s_req_2c),
    .s_addr_i    ('0),
    .s_data_i    ('0),
    .s_be_i      ('0),
    .s_wr_en_i   ('0),
    .s_deadline_i('0),
    .s_ack_o     (s_ack_2c),
    .s_data_o    (s_data_2c)
  );

  initial clk = 1'b0;
  always #(CLK_PERIOD/2) clk = ~clk;

  traffic_mode_t mode;
  logic          monitor_en;
  int unsigned   sim_cycle;
  int unsigned   err_count;

  int unsigned   period_cfg    [NUM_REQUESTERS];
  int unsigned   deadline_cfg  [NUM_REQUESTERS];
  logic          pending       [NUM_REQUESTERS];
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
  int unsigned   exp_max_comp;
  int unsigned   exp_total_miss;
  real           exp_fairness;
  real           exp_throughput;

  function automatic string policy_name(input logic [1:0] pol);
    case (pol)
      2'd0: return "FP";
      2'd1: return "RR";
      2'd2: return "FIFO";
      2'd3: return "EDF";
      default: return "UNK";
    endcase
  endfunction

  function automatic logic is_aperiodic_trigger(input int r, input int unsigned cyc);
    int grp, base_off;
    grp = r / 4;
    if (cyc < grp * 3) return 1'b0;
    base_off = cyc - (grp * 3);
    if ((base_off % SCALE) != 0) return 1'b0;
    base_off = base_off / SCALE;
    case (r % 4)
      0: return (base_off == 2 || base_off == 12 || base_off == 22 || base_off == 68 ||
                 base_off == 78 || base_off == 130 || base_off == 140 || base_off == 148);
      1: return (base_off == 5 || base_off == 34 || base_off == 71 ||
                 base_off == 105 || base_off == 142 || base_off == 175);
      2: return (base_off == 17 || base_off == 50 || base_off == 85 ||
                 base_off == 118 || base_off == 155 || base_off == 182);
      3: return (base_off == 12 || base_off == 68 || base_off == 140 || base_off == 175);
      default: return 1'b0;
    endcase
  endfunction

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
    monitor_en   = 1'b0;
    mode         = MODE_MANUAL;
    policy       = pol;
    rstn         = 1'b0;
    rstn_2c      = 1'b0;
    s_req_i      = '0;
    s_req_2c     = '0;
    s_addr_i     = '0;
    s_data_i     = '0;
    s_be_i       = '0;
    s_wr_en_i    = '0;
    s_deadline_i = '0;
    repeat (cycles) @(posedge clk);
    #1;
    check_cond(s_ack_o === '0, "s_ack_o not 0 after reset");
    clear_metrics();
    @(negedge clk);
    rstn    = 1'b1;
    rstn_2c = 1'b1;
  endtask

  task automatic issue_request(
    input int                    r,
    input logic [ADDR_WIDTH-1:0] addr,
    input logic [DATA_WIDTH-1:0] wdata,
    input logic [BE_WIDTH-1:0]   be,
    input logic                  wr_en,
    input int unsigned           rel_deadline
  );
    int unsigned abs_dl;
    abs_dl = sim_cycle + rel_deadline;
    s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH]             = addr;
    s_data_i[r*DATA_WIDTH +: DATA_WIDTH]             = wdata;
    s_be_i[r*BE_WIDTH +: BE_WIDTH]                   = be;
    s_wr_en_i[r]                                     = wr_en;
    s_deadline_i[r*DEADLINE_WIDTH +: DEADLINE_WIDTH] = abs_dl[DEADLINE_WIDTH-1:0];
    s_req_i[r]                                       = 1'b1;
    pending[r]                                       = 1'b1;
    cur_release[r]                                   = sim_cycle;
    cur_deadline[r]                                  = abs_dl;
    released_cnt[r]++;
  endtask

  task automatic finalize_and_report(input string exp_name, input logic verbose);
    int unsigned tot_rel, tot_comp, tot_pend, tot_miss;
    int unsigned end_cyc, g_max_req, g_max_comp;
    real         miss_rate, avg_req_all, avg_comp_all, sum_c, sum_c2;

    monitor_en = 1'b0;
    end_cyc    = sim_cycle;
    tot_rel    = 0;
    tot_comp   = 0;
    tot_pend   = 0;
    tot_miss   = 0;
    g_max_req  = 0;
    g_max_comp = 0;
    avg_req_all  = 0.0;
    avg_comp_all = 0.0;
    sum_c        = 0.0;
    sum_c2       = 0.0;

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
      avg_req_all  += sum_req_lat[r];
      avg_comp_all += sum_comp_lat[r];
      if (max_req_lat[r]  > g_max_req)  g_max_req  = max_req_lat[r];
      if (max_comp_lat[r] > g_max_comp) g_max_comp = max_comp_lat[r];
      sum_c  += completed_cnt[r];
      sum_c2 += (1.0 * completed_cnt[r] * completed_cnt[r]);
    end

    check_cond(tot_rel == (tot_comp + tot_pend),
      $sformatf("%s: count mismatch rel=%0d comp=%0d pend=%0d",
                exp_name, tot_rel, tot_comp, tot_pend));

    miss_rate      = (tot_rel > 0) ? (100.0 * tot_miss / tot_rel) : 0.0;
    exp_throughput = (end_cyc > 0) ? (1.0 * tot_comp / end_cyc) : 0.0;
    exp_fairness   = (sum_c2 > 0.0) ? ((sum_c * sum_c) / (NUM_REQUESTERS * sum_c2)) : 1.0;
    exp_max_comp   = g_max_comp;
    exp_total_miss = tot_miss;

    $display("[%s | N=%0d | TX=%0d | %s] cyc=%0d rel=%0d comp=%0d pend=%0d miss=%0d (%.2f%%) avg_rl=%.2f max_rl=%0d avg_cl=%.2f max_cl=%0d thr=%.4f jain=%.3f",
             exp_name, NUM_REQUESTERS, TRANSACTION_CYCLES, policy_name(policy),
             end_cyc, tot_rel, tot_comp, tot_pend, tot_miss, miss_rate,
             (tot_comp > 0) ? (avg_req_all / tot_comp) : 0.0, g_max_req,
             (tot_comp > 0) ? (avg_comp_all / tot_comp) : 0.0, g_max_comp,
             exp_throughput, exp_fairness);

    if (verbose) begin
      for (int r = 0; r < NUM_REQUESTERS; r++) begin
        real avg_rl, avg_cl;
        avg_rl = (completed_cnt[r] > 0) ? (1.0 * sum_req_lat[r] / completed_cnt[r]) : 0.0;
        avg_cl = (completed_cnt[r] > 0) ? (1.0 * sum_comp_lat[r] / completed_cnt[r]) : 0.0;
        $display("    Req %0d: rel=%0d comp=%0d pend=%0d miss=%0d avg_rl=%.2f max_rl=%0d avg_cl=%.2f max_cl=%0d",
                 r, released_cnt[r], completed_cnt[r], pending[r] ? 1 : 0, missed_cnt[r],
                 avg_rl, max_req_lat[r], avg_cl, max_comp_lat[r]);
      end
    end
  endtask

  always @(posedge clk) begin
    if (rstn && monitor_en) begin
      int unsigned next_cyc;
      int unsigned r_lat, c_lat, abs_dl;
      next_cyc = sim_cycle + 1;

      for (int r = 0; r < NUM_REQUESTERS; r++) begin
        just_released[r] = 1'b0;

        if (!prev_ack[r] && s_ack_o[r]) begin
          check_cond(pending[r], $sformatf("Req %0d granted without pending request", r));
          cur_grant[r] = sim_cycle;
        end

        if (prev_ack[r] && !s_ack_o[r]) begin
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

          s_req_i[r]       <= 1'b0;
          pending[r]        = 1'b0;
          just_released[r]  = 1'b1;
        end

        if (mode == MODE_PERIODIC) begin
          if ((next_cyc % period_cfg[r]) == 0 && !pending[r] && !just_released[r]) begin
            abs_dl = next_cyc + deadline_cfg[r];
            s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH]             <= ((r & 10'h3FF) << 4) | released_cnt[r][3:0];
            s_data_i[r*DATA_WIDTH +: DATA_WIDTH]             <= 32'hA000_0000 + (r << 16) + released_cnt[r];
            s_be_i[r*BE_WIDTH +: BE_WIDTH]                   <= 4'b1111;
            s_wr_en_i[r]                                     <= 1'b1;
            s_deadline_i[r*DEADLINE_WIDTH +: DEADLINE_WIDTH] <= abs_dl[DEADLINE_WIDTH-1:0];
            s_req_i[r]                                       <= 1'b1;
            pending[r]                                        = 1'b1;
            cur_release[r]                                    = next_cyc;
            cur_deadline[r]                                   = abs_dl;
            released_cnt[r]++;
          end
        end else if (mode == MODE_SUSTAINED) begin
          if (!pending[r] && !just_released[r]) begin
            abs_dl = next_cyc + deadline_cfg[r];
            s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH]             <= ((r & 10'h3FF) << 4);
            s_data_i[r*DATA_WIDTH +: DATA_WIDTH]             <= 32'hB000_0000 + (r << 16) + released_cnt[r];
            s_be_i[r*BE_WIDTH +: BE_WIDTH]                   <= 4'b1111;
            s_wr_en_i[r]                                     <= 1'b1;
            s_deadline_i[r*DEADLINE_WIDTH +: DEADLINE_WIDTH] <= abs_dl[DEADLINE_WIDTH-1:0];
            s_req_i[r]                                       <= 1'b1;
            pending[r]                                        = 1'b1;
            cur_release[r]                                    = next_cyc;
            cur_deadline[r]                                   = abs_dl;
            released_cnt[r]++;
          end
        end else if (mode == MODE_APERIODIC) begin
          if (is_aperiodic_trigger(r, next_cyc) && !pending[r] && !just_released[r]) begin
            abs_dl = next_cyc + deadline_cfg[r];
            s_addr_i[r*ADDR_WIDTH +: ADDR_WIDTH]             <= ((r & 10'h3FF) << 4) | released_cnt[r][3:0];
            s_data_i[r*DATA_WIDTH +: DATA_WIDTH]             <= 32'hE000_0000 + (r << 16) + released_cnt[r];
            s_be_i[r*BE_WIDTH +: BE_WIDTH]                   <= 4'b1111;
            s_wr_en_i[r]                                     <= 1'b1;
            s_deadline_i[r*DEADLINE_WIDTH +: DEADLINE_WIDTH] <= abs_dl[DEADLINE_WIDTH-1:0];
            s_req_i[r]                                       <= 1'b1;
            pending[r]                                        = 1'b1;
            cur_release[r]                                    = next_cyc;
            cur_deadline[r]                                   = abs_dl;
            released_cnt[r]++;
          end
        end
      end

      prev_ack  <= s_ack_o;
      sim_cycle <= next_cyc;
    end
  end

  task automatic wait_all_completed();
    int done_all;
    done_all = 0;
    while (!done_all) begin
      done_all = 1;
      for (int r = 0; r < NUM_REQUESTERS; r++) begin
        if (completed_cnt[r] == 0) done_all = 0;
      end
      if (!done_all) @(posedge clk);
    end
  endtask

  // Exp 1: Simultaneous burst with non-zero RR start phase and reverse-index deadlines
  task automatic run_exp1_simultaneous(input logic [1:0] pol);
    int unsigned anal_bound;
    reset_dut(pol, 3);
    mode       = MODE_MANUAL;
    monitor_en = 1'b1;

    // Warm-up request from req 0 so RR pointer starts at 1 (contrasting with FP)
    issue_request(0, 10'h001, 32'h1111_1111, 4'b1111, 1'b1, 100);
    while (completed_cnt[0] < 1) @(posedge clk);
    repeat (2) @(posedge clk);
    clear_metrics();

    @(negedge clk);
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      // Tightest deadline on highest index (NUM_REQUESTERS-1)
      int unsigned dl;
      dl = UNCONT_COMP + (NUM_REQUESTERS - 1 - r) * BUS_OCC_CYCLES;
      issue_request(r, 10'h040 + r, 32'hDEAD_0000 + r, 4'b1111, 1'b1, dl);
    end
    wait_all_completed();
    repeat (2) @(posedge clk);
    #1;
    finalize_and_report("Exp1_Simultaneous", (NUM_REQUESTERS <= 8));

    anal_bound = (NUM_REQUESTERS - 1) * BUS_OCC_CYCLES + UNCONT_COMP;
    check_cond(exp_max_comp == anal_bound,
      $sformatf("Exp1 max_cl mismatch for %s: got %0d, analytical=%0d",
                policy_name(pol), exp_max_comp, anal_bound));
    if (pol == 2'd3) begin
      check_cond(exp_total_miss == 0, "EDF should achieve 0 misses on reverse-deadline burst");
    end
  endtask

  // Exp 2: Harmonic Periodic (Kramer et al. 2015) with low-priority tight-deadline class
  task automatic run_exp2_harmonic(input logic [1:0] pol);
    int total_cyc;
    reset_dut(pol, 3);
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      case (r % 4)
        0: begin period_cfg[r] = 32 * SCALE; deadline_cfg[r] = 24 * SCALE; end
        1: begin period_cfg[r] = 32 * SCALE; deadline_cfg[r] = 28 * SCALE; end
        2: begin period_cfg[r] = 64 * SCALE; deadline_cfg[r] = 48 * SCALE; end
        3: begin period_cfg[r] = 64 * SCALE; deadline_cfg[r] = 18 * SCALE; end
      endcase
    end
    total_cyc  = 256 * SCALE;
    mode       = MODE_PERIODIC;
    monitor_en = 1'b1;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      issue_request(r, ((r & 10'h3FF) << 4), 32'hA000_0000 + r, 4'b1111, 1'b1, deadline_cfg[r]);
    end
    repeat (total_cyc) @(posedge clk);
    #1;
    finalize_and_report("Exp2_Harmonic", (NUM_REQUESTERS <= 4));
  endtask

  // Exp 3: Non-Harmonic (Coprime) Periodic (Emberson et al. 2010)
  task automatic run_exp3_nonharmonic(input logic [1:0] pol);
    int total_cyc;
    reset_dut(pol, 3);
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      case (r % 4)
        0: begin period_cfg[r] = 19 * SCALE; deadline_cfg[r] = 15 * SCALE; end
        1: begin period_cfg[r] = 29 * SCALE; deadline_cfg[r] = 24 * SCALE; end
        2: begin period_cfg[r] = 41 * SCALE; deadline_cfg[r] = 32 * SCALE; end
        3: begin period_cfg[r] = 59 * SCALE; deadline_cfg[r] = 40 * SCALE; end
      endcase
    end
    total_cyc  = 320 * SCALE;
    mode       = MODE_PERIODIC;
    monitor_en = 1'b1;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      issue_request(r, ((r & 10'h3FF) << 4), 32'hC000_0000 + r, 4'b1111, 1'b1, deadline_cfg[r]);
    end
    repeat (total_cyc) @(posedge clk);
    #1;
    finalize_and_report("Exp3_NonHarmonic", (NUM_REQUESTERS <= 4));
  endtask

  // Exp 4: Asymmetric Bursty Interference (Davis et al. 2018; Kramer et al. 2015)
  task automatic run_exp4_bursty(input logic [1:0] pol);
    int total_cyc;
    reset_dut(pol, 3);
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      if (r == 0) begin
        // High-rate DMA burst requester with loose deadline
        period_cfg[r]   = 10 * SCALE;
        deadline_cfg[r] = 48 * SCALE;
      end else if (r == NUM_REQUESTERS - 1) begin
        // Low-rate critical sensor with tight deadline
        period_cfg[r]   = 48 * SCALE;
        deadline_cfg[r] = 16 * SCALE;
      end else begin
        period_cfg[r]   = 36 * SCALE;
        deadline_cfg[r] = 30 * SCALE;
      end
    end
    total_cyc  = 240 * SCALE;
    mode       = MODE_PERIODIC;
    monitor_en = 1'b1;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      issue_request(r, ((r & 10'h3FF) << 4), 32'hD000_0000 + r, 4'b1111, 1'b1, deadline_cfg[r]);
    end
    repeat (total_cyc) @(posedge clk);
    #1;
    finalize_and_report("Exp4_BurstyAsym", (NUM_REQUESTERS <= 4));
  endtask

  // Exp 5: Sustained Saturation Contention
  task automatic run_exp5_sustained(input logic [1:0] pol);
    int total_cyc;
    reset_dut(pol, 3);
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      deadline_cfg[r] = BUS_OCC_CYCLES * NUM_REQUESTERS + 4;
    end
    total_cyc  = 40 * NUM_REQUESTERS;
    mode       = MODE_SUSTAINED;
    monitor_en = 1'b1;
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      issue_request(r, ((r & 10'h3FF) << 4), 32'hB000_0000 + r, 4'b1111, 1'b1, deadline_cfg[r]);
    end
    repeat (total_cyc) @(posedge clk);
    #1;
    finalize_and_report("Exp5_Sustained", (NUM_REQUESTERS <= 4));
    if (pol == 2'd0) begin
      check_cond(completed_cnt[0] > 0 && completed_cnt[NUM_REQUESTERS-1] == 0,
        "Expected FP starvation of lowest-priority requester under sustained contention");
    end else begin
      check_cond(exp_fairness > 0.95,
        $sformatf("Expected near-1.0 Jain fairness for %s, got %.3f", policy_name(pol), exp_fairness));
    end
  endtask

  // Exp 6: Aperiodic / Irregular Event-Driven Arrivals
  task automatic run_exp6_aperiodic(input logic [1:0] pol);
    int total_cyc;
    reset_dut(pol, 3);
    for (int r = 0; r < NUM_REQUESTERS; r++) begin
      case (r % 4)
        0: deadline_cfg[r] = 40 * SCALE;
        1: deadline_cfg[r] = 28 * SCALE;
        2: deadline_cfg[r] = 32 * SCALE;
        3: deadline_cfg[r] = 16 * SCALE;
      endcase
    end
    total_cyc  = 200 * SCALE;
    mode       = MODE_APERIODIC;
    monitor_en = 1'b1;
    repeat (total_cyc) @(posedge clk);
    #1;
    finalize_and_report("Exp6_Aperiodic", (NUM_REQUESTERS <= 4));
  endtask

  initial begin
`ifdef DUMP_VCD
    $dumpfile("output/tb_system.vcd");
    $dumpvars(0, tb_system);
`endif
    err_count = 0;
    policy    = 2'd0;

    // -------------------------------------------------------------------------
    // Metric Validation + BRAM Integration + 2-Cycle Parameter + Reset Recovery
    // -------------------------------------------------------------------------
    reset_dut(2'd0, 3);
    mode       = MODE_MANUAL;
    monitor_en = 1'b1;

    issue_request(2, 10'h008, 32'h1234_ABCD, 4'b1111, 1'b1, UNCONT_COMP);
    while (completed_cnt[2] < 1) @(posedge clk);
    @(posedge clk);
    #1;
    check_cond(last_req_lat == 1,
      $sformatf("Single-tx req_lat expected 1, got %0d", last_req_lat));
    check_cond(last_comp_lat == UNCONT_COMP,
      $sformatf("Single-tx comp_lat expected %0d, got %0d", UNCONT_COMP, last_comp_lat));
    check_cond(!last_missed, "On-deadline completion must not count as miss");

    repeat (2) @(posedge clk);
    @(negedge clk);
    issue_request(1, 10'h008, 32'h0000_0000, 4'b0000, 1'b0, UNCONT_COMP - 1);
    while (completed_cnt[1] < 1) @(posedge clk);
    @(posedge clk);
    #1;
    check_cond(last_missed, "Completion 1 cycle past deadline must count as miss");
    check_cond(s_data_o === 32'h1234_ABCD,
      $sformatf("Integrated BRAM readback mismatch: got %h", s_data_o));

    // Pending overdue termination check
    reset_dut(2'd0, 2);
    mode       = MODE_MANUAL;
    monitor_en = 1'b1;
    issue_request(0, 10'h001, 32'h0, 4'b0, 1'b0, 3);
    repeat (5) @(posedge clk);
    #1;
    finalize_and_report("Metric_PendingOverdue", 1'b0);
    check_cond(missed_cnt[0] == 1 && completed_cnt[0] == 0 && released_cnt[0] == 1,
      "Pending overdue request accounting failed");

    // 2-cycle parameterization check
    reset_dut(2'd0, 2);
    @(negedge clk);
    s_req_2c = 'b1;
    repeat (5) @(posedge clk);
    #1;
    check_cond(s_ack_2c === '0, "2-cycle integrated system did not complete on schedule");
    @(negedge clk);
    s_req_2c = '0;

    // -------------------------------------------------------------------------
    // Run All 5 Workload Experiments Across All 4 Policies (FP, RR, FIFO, EDF)
    // -------------------------------------------------------------------------
    $display("\n=== Running 6 Workloads x 4 Policies (N=%0d, TRANSACTION_CYCLES=%0d) ===",
             NUM_REQUESTERS, TRANSACTION_CYCLES);

    for (int p = 0; p < 4; p++) run_exp1_simultaneous(p[1:0]);
    for (int p = 0; p < 4; p++) run_exp2_harmonic(p[1:0]);
    for (int p = 0; p < 4; p++) run_exp3_nonharmonic(p[1:0]);
    for (int p = 0; p < 4; p++) run_exp4_bursty(p[1:0]);
    for (int p = 0; p < 4; p++) run_exp5_sustained(p[1:0]);
    for (int p = 0; p < 4; p++) run_exp6_aperiodic(p[1:0]);

    $display("\nSystem simulation [N=%0d, TX=%0d] finished: %0d errors",
             NUM_REQUESTERS, TRANSACTION_CYCLES, err_count);
    if (err_count == 0) begin
      $display("ALL SYSTEM TESTS & EXPERIMENTS PASSED [N=%0d, TX=%0d]",
               NUM_REQUESTERS, TRANSACTION_CYCLES);
    end else begin
      $fatal(1, "SYSTEM TESTBENCH FAILED with %0d errors", err_count);
    end
    $finish;
  end

endmodule

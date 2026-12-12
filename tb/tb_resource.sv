`timescale 1ns/1ps
module tb_resource;

  localparam int TRANSACTION_CYCLES = 4;
  localparam int ADDR_WIDTH         = 10;
  localparam int DATA_WIDTH         = 32;
  localparam int BE_WIDTH           = DATA_WIDTH / 8;
  localparam int CLK_PERIOD         = 10;

  logic                  clk;
  logic                  rstn;
  logic                  req_i;
  logic                  ack_o;
  logic [ADDR_WIDTH-1:0] addr_i;
  logic [DATA_WIDTH-1:0] data_i;
  logic [BE_WIDTH-1:0]   be_i;
  logic                  wr_en_i;
  logic [DATA_WIDTH-1:0] data_o;

  logic                  req_1c;
  logic                  ack_1c;
  logic [DATA_WIDTH-1:0] data_o_1c;

  int unsigned err_count;

  resource #(
    .TRANSACTION_CYCLES(TRANSACTION_CYCLES),
    .ADDR_WIDTH        (ADDR_WIDTH),
    .DATA_WIDTH        (DATA_WIDTH)
  ) dut (
    .clk     (clk),
    .rstn    (rstn),
    .req_i   (req_i),
    .ack_o   (ack_o),
    .addr_i  (addr_i),
    .data_i  (data_i),
    .be_i    (be_i),
    .wr_en_i (wr_en_i),
    .data_o  (data_o)
  );

  resource #(
    .TRANSACTION_CYCLES(1),
    .ADDR_WIDTH        (ADDR_WIDTH),
    .DATA_WIDTH        (DATA_WIDTH)
  ) dut_1cyc (
    .clk     (clk),
    .rstn    (rstn),
    .req_i   (req_1c),
    .ack_o   (ack_1c),
    .addr_i  ('0),
    .data_i  ('0),
    .be_i    ('0),
    .wr_en_i (1'b0),
    .data_o  (data_o_1c)
  );

  initial clk = 1'b0;
  always #(CLK_PERIOD/2) clk = ~clk;

  task automatic check_cond(input logic cond, input string msg);
    if (!cond) begin
      $error("[%0t] FAIL: %s", $time, msg);
      err_count++;
    end
  endtask

  task automatic apply_reset(input int cycles);
    rstn    = 1'b0;
    req_i   = 1'b0;
    req_1c  = 1'b0;
    addr_i  = '0;
    data_i  = '0;
    be_i    = '0;
    wr_en_i = 1'b0;
    repeat (cycles) @(posedge clk);
    #1;
    check_cond(ack_o === 1'b0, "ack_o not 0 after reset");
    check_cond(ack_1c === 1'b0, "ack_1c not 0 after reset");
    @(negedge clk);
    rstn = 1'b1;
  endtask

  // Run one transaction (keeps req_i high until after ack_o falls, then releases)
  task automatic run_tx(
    input logic [ADDR_WIDTH-1:0] addr,
    input logic [DATA_WIDTH-1:0] wdata,
    input logic [BE_WIDTH-1:0]   be,
    input logic                  wr_en,
    input int                    hold_after_done,
    input string                 label
  );
    int high_cycles;

    @(negedge clk);
    addr_i  = addr;
    data_i  = wdata;
    be_i    = be;
    wr_en_i = wr_en;
    req_i   = 1'b1;

    // Resource samples req_i at next posedge and asserts ack_o
    @(posedge clk);
    #1;
    check_cond(ack_o === 1'b1, $sformatf("%s: ack_o did not assert on acceptance", label));

    high_cycles = 0;
    while (ack_o === 1'b1 && high_cycles < 20) begin
      high_cycles++;
      @(posedge clk);
      #1;
    end
    check_cond(high_cycles == TRANSACTION_CYCLES,
      $sformatf("%s: expected %0d ack_o high cycles, got %0d",
                label, TRANSACTION_CYCLES, high_cycles));
    check_cond(ack_o === 1'b0, $sformatf("%s: ack_o did not deassert", label));

    // Hold req_i high to verify no duplicate acceptance
    repeat (hold_after_done) begin
      @(posedge clk);
      #1;
      check_cond(ack_o === 1'b0, $sformatf("%s: duplicate transaction while req_i held", label));
    end

    @(negedge clk);
    req_i   = 1'b0;
    wr_en_i = 1'b0;
    @(posedge clk);
    #1;
    check_cond(ack_o === 1'b0, $sformatf("%s: ack_o asserted on release", label));
  endtask

  initial begin
`ifdef DUMP_VCD
    $dumpfile("output/tb_resource.vcd");
    $dumpvars(0, tb_resource);
`endif
    err_count = 0;
    req_i     = 1'b0;
    req_1c    = 1'b0;
    addr_i    = '0;
    data_i    = '0;
    be_i      = '0;
    wr_en_i   = 1'b0;

    // 1. Reset & no-request idle
    apply_reset(3);
    repeat (5) begin
      @(posedge clk);
      #1;
      check_cond(ack_o === 1'b0, "ack_o rose without req_i");
    end
    $display("PASS: Test 1 - Reset and idle");

    // 2. Single write transaction, exact 4-cycle duration, request held high (no double-accept)
    run_tx(10'h015, 32'hDEAD_BEEF, 4'b1111, 1'b1, 4, "Write 0x015 + hold req");
    $display("PASS: Test 2 - Duration (4 cycles) and held-request guard");

    // 3. Back-to-back read transaction verifying BRAM write + readback
    run_tx(10'h015, 32'h0000_0000, 4'b0000, 1'b0, 0, "Back-to-back read 0x015");
    check_cond(data_o === 32'hDEAD_BEEF,
      $sformatf("BRAM readback mismatch: got %h, exp DEADBEEF", data_o));
    $display("PASS: Test 3 - Back-to-back transaction and BRAM readback");

    // 4. Byte-enable partial write (bytes 0 and 2) + second address isolation
    run_tx(10'h015, 32'h1234_5678, 4'b0101, 1'b1, 0, "Partial write be=0101");
    run_tx(10'h02A, 32'hCAFE_BABE, 4'b1111, 1'b1, 0, "Write addr 0x02A");
    run_tx(10'h015, 32'h0000_0000, 4'b0000, 1'b0, 0, "Read modified 0x015");
    check_cond(data_o === 32'hDE34_BE78,
      $sformatf("BRAM byte-enable mismatch: got %h, exp DE34BE78", data_o));
    run_tx(10'h02A, 32'h0000_0000, 4'b0000, 1'b0, 0, "Read addr 0x02A");
    check_cond(data_o === 32'hCAFE_BABE,
      $sformatf("BRAM addr 0x02A mismatch: got %h, exp CAFEBABE", data_o));
    $display("PASS: Test 4 - BRAM byte-enables and address isolation");

    // 5. Reset while busy and recovery
    @(negedge clk);
    req_i = 1'b1;
    @(posedge clk);
    #1;
    check_cond(ack_o === 1'b1, "Reset-while-busy: ack_o failed to assert");
    @(posedge clk); // still in RES_BUSY
    @(negedge clk);
    rstn = 1'b0;
    #1;
    check_cond(ack_o === 1'b0, "Async reset failed to clear ack_o during BUSY");
    apply_reset(2);
    run_tx(10'h015, 32'h0000_0000, 4'b0000, 1'b0, 0, "Post-reset read 0x015");
    check_cond(data_o === 32'hDE34_BE78,
      $sformatf("BRAM contents lost across reset: got %h", data_o));
    $display("PASS: Test 5 - Reset while busy and BRAM retention");

    // 6. TRANSACTION_CYCLES = 1 parameterization check
    @(negedge clk);
    req_1c = 1'b1;
    @(posedge clk);
    #1;
    check_cond(ack_1c === 1'b1, "1-cycle resource: ack_1c did not assert");
    @(posedge clk);
    #1;
    check_cond(ack_1c === 1'b0, "1-cycle resource: ack_1c stayed high > 1 cycle");
    @(posedge clk);
    #1;
    check_cond(ack_1c === 1'b0, "1-cycle resource: duplicate accept while req_1c high");
    @(negedge clk);
    req_1c = 1'b0;
    @(posedge clk);
    #1;
    $display("PASS: Test 6 - TRANSACTION_CYCLES=1 edge case");

    $display("\nResource simulation finished: %0d errors", err_count);
    if (err_count == 0) begin
      $display("ALL RESOURCE TESTS PASSED");
    end else begin
      $fatal(1, "RESOURCE TESTBENCH FAILED with %0d errors", err_count);
    end
    $finish;
  end

endmodule

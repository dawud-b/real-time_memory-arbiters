# Real-Time Memory Arbitration

## Objectives
1. At least two functioning Verilog arbiter implementations: fixed-priority and round-robin.
2. A testbench that generates controlled request traffic and evaluates deadline satisfaction.
3. Questa simulation results comparing both policies under multiple contention and workload scenarios.
4. An evaluation of the strengths and limitations of each policy for real-time shared-resource access.

And, if time permits,

5. Vivado synthesis results comparing FPGA resource utilization and timing characteristics.
6. A third arbiter (deadline based policy) Verilog implementation and evaluation.

## Evaluation
The evaluation will use four simulated requesters competing for a single resource. Experiments will vary request arrival patterns, transaction durations, and deadline constraints. Test scenarios will include simultaneous requests, periodic traffic, aperiodic traffic, and continuous requests from multiple requesters.

Many metrics will recorded to properly evaluate and analyze each arbitration. The focus will be on real-time metrics and a few hardware design metrics:

- Request latency: Clock cycles between a request becoming pending and the start of its service.
- Completion latency: Clock cycles between a request becoming pending and its transaction completing.
- Worst observed latency: Maximum measured request and completion latency for each requester during a test.
- Deadline-miss rate: Percentage of requests that complete after their assigned deadlines.
- Fairness: Distribution of completed transactions and waiting times across requesters.
- Throughput: Number of completed transactions per unit of simulated time.
- Hardware cost: If synthesis is completed, FPGA resource utilization and estimated timing for each arbiter.

# Implementation

## Modules

Using a custom bus to simplify the project, focussing on real-time scheduling rather than established bus communication.

### Custom Bus Protocol (Arbiter Perspective)
Level-based handshake using active-low asynchronous reset (`rstn`):
1. `IDLE`: `s_req_i=0`, `s_ack_o=0`, `m_req_o=0`, `m_ack_i=0`.
2. Requester asserts `s_req_i[x]=1` and holds it until observing `s_ack_o[x]` return low after service.
3. Arbiter samples `s_req_i != 0`, latches one-hot `s_ack_o[y]=1`, and asserts `m_req_o=1` (`WAIT_ACK`).
4. Resource samples `req_i == 1` (`m_req_o`), performs the synchronous BRAM read/write, and holds `ack_o=1` (`m_ack_i`) for `TRANSACTION_CYCLES` cycles (`RES_BUSY`).
5. Resource drops `ack_o=0` and waits in `RES_RELEASE` until `req_i == 0` so the same transaction cannot be accepted twice.
6. Arbiter samples `m_ack_i == 0`, clears `s_ack_o=0` and `m_req_o=0` (`DONE`) for 1 turnaround cycle so the requester drops `s_req_i[y]=0` and the resource returns to `RES_IDLE`.

#### Cycle-by-Cycle Timing Table (`TRANSACTION_CYCLES = 4`)
Cycle `k` denotes the period `[Ck, Ck+1)` driven at rising edge `Ck` (sampled at `Ck+1`):

| Cycle | `s_req_i[0]` | Arbiter State | `s_ack_o[0]` | `m_req_o` | Resource State | `m_ack_i` | Event |
|---:|:---:|---|:---:|:---:|---|:---:|---|
| 0 | 1 | `IDLE` | 0 | 0 | `RES_IDLE` | 0 | Requester 0 asserts `s_req_i[0]` (Release cycle = 0) |
| 1 | 1 | `WAIT_ACK` | 1 | 1 | `RES_IDLE` | 0 | Arbiter grants req 0 (Grant cycle = 1) |
| 2 | 1 | `WAIT_ACK` | 1 | 1 | `RES_BUSY` | 1 | Resource accepts, runs BRAM access (`cnt=3`, busy 1/4) |
| 3 | 1 | `BUSY` | 1 | 1 | `RES_BUSY` | 1 | Arbiter sees `m_ack_i=1` (`cnt=2`, busy 2/4) |
| 4 | 1 | `BUSY` | 1 | 1 | `RES_BUSY` | 1 | Processing (`cnt=1`, busy 3/4) |
| 5 | 1 | `BUSY` | 1 | 1 | `RES_BUSY` | 1 | Processing (`cnt=0`, busy 4/4) |
| 6 | 1 | `BUSY` | 1 | 1 | `RES_RELEASE` | 0 | Resource drops `m_ack_i=0` (`data_o` valid; Resource completion = 6) |
| 7 | 1 | `DONE` | 0 | 0 | `RES_RELEASE` | 0 | Arbiter clears `s_ack_o`/`m_req_o`, advances RR ptr (Requester sees `s_ack_o=0`) |
| 8 | 0 | `IDLE` | 0 | 0 | `RES_IDLE` | 0 | Requester drops `s_req_i[0]=0`; resource & arbiter return idle |
| 9 | 0 | `IDLE` | 0 | 0 | `RES_IDLE` | 0 | Ready for next grant if another `s_req_i` bit is pending |

#### Timing & Latency Conventions
- **`TRANSACTION_CYCLES`**: Exact number of clock cycles `resource.ack_o` stays high (`4` by default, valid for `>= 1`).
- **Request Release Cycle**: First cycle `s_req_i[x]` is high (`0` above).
- **Grant Cycle**: First cycle `s_ack_o[x]` is asserted (`1` above; uncontended request latency = `1` cycle).
- **Completion Cycle**: Cycle `s_ack_o[x]` drops low to the requester (`7` above; uncontended completion latency = `7` cycles, with total bus turnaround before next grant = `8` cycles).
- **Reset (`rstn = 0`)**: Asynchronously clears all control FSM states, `s_ack_o`, `m_req_o`, `resource.ack_o`, and `round_robin.prev_req` (`accept_req -> 0`), aborting any in-flight transaction. BRAM memory contents (`mem`) are unreset so Vivado infers Block RAM.

### Arbiters (`src/arbiter.v`)
Slave to requesters, Master to shared resource (`parameter NUM_REQUESTERS = 4, ADDR_WIDTH = 10, DATA_WIDTH = 32, BE_WIDTH = DATA_WIDTH / 8`).

IO:
- `clk`
- `rstn` (active-low asynchronous reset)
- `policy[1:0]` (`0`: fixed-priority, `1`: round-robin)
- Requester side (`s_`):
  - `s_req_i[NUM_REQUESTERS-1:0]`
  - `s_addr_i[NUM_REQUESTERS*ADDR_WIDTH-1:0]`, `s_data_i[NUM_REQUESTERS*DATA_WIDTH-1:0]`, `s_be_i[NUM_REQUESTERS*BE_WIDTH-1:0]`, `s_wr_en_i[NUM_REQUESTERS-1:0]` (flattened per-requester request payload)
  - `s_ack_o[NUM_REQUESTERS-1:0]` one-hot (or none), latched on grant and held while active
  - `s_data_o[DATA_WIDTH-1:0]` (read data pass-through from `m_data_i`)
- Resource side (`m_`):
  - `m_req_o`, `m_ack_i` (1-bit resource busy/acknowledge)
  - `m_addr_o[ADDR_WIDTH-1:0]`, `m_data_o[DATA_WIDTH-1:0]`, `m_be_o[BE_WIDTH-1:0]`, `m_wr_en_o` (selected from the granted requester via a dataflow one-hot OR-chain mux driven by latched `s_ack_o`)
  - `m_data_i[DATA_WIDTH-1:0]`

FSM:
- `IDLE`: `s_ack_o=0`, `m_req_o=0`. If `s_req_i != 0`, latch `granted` into `s_ack_o`, set `m_req_o=1` -> `WAIT_ACK`
- `WAIT_ACK`: hold `s_ack_o` and `m_req_o=1`. If `s_req_i == 0`, clear outputs -> `IDLE`; else if `m_ack_i == 1` -> `BUSY`
- `BUSY`: hold `s_ack_o` and `m_req_o=1`. If `m_ack_i == 0`, clear `s_ack_o`/`m_req_o` and pulse `rr_update` (when `policy == 1`) -> `DONE`
- `DONE`: `s_ack_o=0`, `m_req_o=0`. Wait one turnaround cycle for requester to drop `s_req_i` -> `IDLE`

### System Top-Level (`src/arb_system.v`)
Structural wrapper connecting `arbiter` (`u_arbiter`) and `resource` (`u_resource`, with internal `bram`), exposing the 4-requester flattened interface, `policy[1:0]`, and `TRANSACTION_CYCLES` parameter.


### Shared Resource (`src/resource.v` + `src/bram.v`)
The resource slave (`src/resource.v`) handles the bus handshake and configurable latency counter, and instantiates the standalone synchronous single-port BRAM (`src/bram.v`).

- **`src/bram.v`**: Pure synchronous single-port memory (`(* ram_style = "block" *)`, default `ADDR_WIDTH = 10` for 1024 x 32-bit words, `BE_WIDTH = DATA_WIDTH / 8` byte-write enables, `READ_FIRST` output `data_o`, no reset on `mem`/`data_o` for Block RAM inference).
- **`src/resource.v`**:
  - Parameters: `TRANSACTION_CYCLES = 4` (`>= 1`), `ADDR_WIDTH = 10`, `DATA_WIDTH = 32`, `BE_WIDTH = DATA_WIDTH / 8`.
  - IO: `clk`, `rstn` (active-low async reset for control FSM only), `req_i`, `ack_o`, and pass-through memory ports `addr_i`, `data_i`, `be_i`, `wr_en_i`, `data_o`.
  - FSM:
    - `RES_IDLE`: `ack_o=0`. When `req_i == 1`, asserts `mem_en` to `bram` for one cycle, sets `ack_o=1`, loads `cnt = TRANSACTION_CYCLES - 1`, and transitions to `RES_BUSY` (or `RES_RELEASE` if `TRANSACTION_CYCLES == 1`).
    - `RES_BUSY`: Holds `ack_o=1` while `cnt != 0`; when `cnt == 0`, clears `ack_o=0` -> `RES_RELEASE`.
    - `RES_RELEASE`: Keeps `ack_o=0` until `req_i == 0` -> `RES_IDLE`, preventing duplicate acceptance while `m_req_o` is still high.

### Requester (Contains metadata for metrics)
IO:
- `clk`
- `rstn`
- `req_o`
- `ack_i`
- `data_i`
- `data_o`
- `addr_o`
- `be_o`
- `wr_en_o`

Tracks each request latency and completion latency. Keeps track of its deadline. 

## Policies

### Fixed-Priority (`src/highest_priority.v`)

Requesters have a fixed priority from `requesters[0]` (highest) to `requesters[NUM_REQUESTERS-1]` (lowest). Implemented combinationally using prefix-OR logic (`or_s`) so only the lowest-index asserted request bit is granted.

### Round Robin (`src/round_robin.v`)

Structural/dataflow implementation built around two `highest_priority` instances (`HP_MASKED` and `HP_UNMASKED`):
- `prev_req` stores the last serviced requester index (reset to `NUM_REQUESTERS - 1`), and `accept_req` wraps to `(prev_req + 1) mod NUM_REQUESTERS` (starting at `0` after reset).
- `HP_MASKED` searches `requesters & ({NUM_REQUESTERS{1'b1}} << accept_req)`; if no request bit at or above `accept_req` is asserted, `HP_UNMASKED` provides wraparound from bit `0`.
- A `generate` OR-tree encodes the one-hot `serviced` input (`s_ack_o`) back to `serviced_idx`, updating `prev_req` on `posedge clk` only when `update && (|serviced)` so mid-transaction request changes cannot corrupt the pointer.

## Verification

### Arbiter Unit Testbench (`tb/tb_arbiter.sv`)
Self-checking SystemVerilog unit testbench for `arbiter.v` covering both fixed-priority (`policy = 2'd0`) and round-robin (`policy = 2'd1`) under active-low async `rstn`.

- **Behavioral Models**: Shared-resource BFM (`TRANSACTION_CYCLES = 4`) holds `m_ack_i` high during processing and waits in `RES_RELEASE` until `m_req_o` drops before accepting a new request; requester logic drops `s_req_i[i]` synchronously after `s_ack_o[i]` falls.
- **Invariant Checks**: Continuously checks for X/Z outputs, one-hot0 `s_ack_o`, `m_req_o` high while granted, mid-transaction grant stability, data-path muxing (`m_addr_o`/`m_data_o`/`m_be_o`/`m_wr_en_o` and `s_data_o`), fixed-priority selection, and round-robin selection against a rotating reference pointer (`rr_exp_ptr`).
- **Test Cases**:
  - *Fixed-Priority (Tests 1–7)*: Reset/idle, individual requesters `0..3` with no duplicate service, simultaneous (`4'b1111`), competing subset (`4'b1010`), mid-transaction higher-priority arrival, async reset while `BUSY` + recovery, and `WAIT_ACK` abort cleanup.
  - *Round-Robin (Tests 8–11)*: Simultaneous requests from reset (`0 -> 1 -> 2 -> 3`), circular search and wraparound, mid-transaction request changes advancing from the serviced requester, and sustained `4'b1111` contention without starvation.

Run with Icarus Verilog:
```sh
iverilog -g2012 -Wall -o /tmp/tb_arbiter.vvp src/highest_priority.v src/round_robin.v src/arbiter.v tb/tb_arbiter.sv && vvp /tmp/tb_arbiter.vvp
```

### Resource Unit Testbench (`tb/tb_resource.sv`)
Self-checking SystemVerilog unit testbench for `resource.v` + `bram.v` verifying reset/idle behavior, exact `TRANSACTION_CYCLES = 4` and `TRANSACTION_CYCLES = 1` ack durations, held-`req_i` duplicate-accept prevention, back-to-back transactions, async reset while busy with BRAM content retention, and byte-enabled BRAM read/write isolation.

Run with Icarus Verilog:
```sh
iverilog -g2012 -Wall -o /tmp/tb_resource.vvp src/bram.v src/resource.v tb/tb_resource.sv && vvp /tmp/tb_resource.vvp
```

### Integrated Experimental Testbench (`tb/tb_system.sv`)
End-to-end SystemVerilog testbench instantiating `arb_system` (`arbiter` + `resource` + `bram`, plus a second `TRANSACTION_CYCLES = 2` instance) with 4 simulated requester traffic generators and a cycle-accurate monitor.

- **Metrics & Accounting**: Timestamps request release, grant (`s_ack_o` rising edge), and completion (`s_ack_o` falling edge, Cycle 7) per requester; computes average/max request and completion latencies and deadline-miss rate (`missed / released`, counting overdue pending requests at simulation end as missed).
- **Validation & Edge Cases**: Verifies uncontended latencies (`req_lat = 1`, `comp_lat = 7`), on-deadline vs. 1-cycle-late classification, end-to-end BRAM write/readback through the arbiter mux, pending-overdue termination, `TRANSACTION_CYCLES = 2` duration scaling, and async reset while active.
- **Experiments (run identically for `policy = 0` Fixed-Priority and `policy = 1` Round-Robin)**:
  1. *Simultaneous Requests*: All 4 requesters submit at cycle 0.
  2. *Periodic Requests (240 cycles)*: Deterministic periods/deadlines `(20/12, 30/20, 40/30, 60/45)` illustrating FP protection of tight-deadline high-priority requesters vs. RR protection of low-priority requesters.
  3. *Sustained Contention (160 cycles)*: Immediate re-requests upon completion demonstrating FP starvation of lower-priority requesters (`Req 2`, `Req 3` = 0 completions) vs. RR equal distribution across all 4 requesters.

Run with Icarus Verilog:
```sh
iverilog -g2012 -Wall -o /tmp/tb_system.vvp src/highest_priority.v src/round_robin.v src/arbiter.v src/bram.v src/resource.v src/arb_system.v tb/tb_system.sv && vvp /tmp/tb_system.vvp
```

## Remaining

- Run all testbenches in QuestaSim and capture waveform evidence.
- Complete the experimental analysis and writeup in `main.typ` (Phase 6).
- Optional extensions (if time permits): Earliest-Deadline-First (`policy = 2`), Vivado BRAM/LUT/FF synthesis comparison, and Arty S7 FPGA demo.
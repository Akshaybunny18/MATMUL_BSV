# Mini-project Part 1 — The matrix-multiply unit: report

**Submitted design:** `MatMul.bsv` = Design C (K-serial, double-buffered). The other designs are in `MatMulA.bsv` and `MatMulB.bsv`.
All three pass both workloads with 0 errors. `./measure.sh MatMulX.bsv` rebuilds and measures any one of them.

All three also pass a 500,000-request random stress test (`tests/TbRandom.bsv`, run with `tests/run_random.sh MatMulX.bsv`). It covers what the graded tile pattern never does: back-to-back Muls, ReadC and loads directly after a Mul, partial reloads, full-range Int8 values and response back-pressure, all checked against a one-at-a-time reference. Three deliberately broken variants each fail it with more than 85,000 mismatches:
- B letting a LoadA in during a Mul;
- C without the snapshot;
- C starting a second Mul early.

## 1. Measurements

ℓ = cycles a `Mul` occupies the arithmetic. Every design returns the same answers.

| Design | ℓ | W1 cycles | W2 cycles | stalls W1 / W2 | cells | logic_depth |
|---|---|---|---|---|---|---|
| A: combinational, 64 multipliers | 1 | 40,961 | 299,009 | 1 / 1 | 113,160 | 71 |
| B: K-serial, 16 multipliers | 4 | 53,249 | 397,313 | 12,289 / 98,305 | 32,531 | 55 |
| C: K-serial + double buffer | 4 | **41,729** | **299,777** | 769 / 769 | 32,857 | 55 |

| Design | cycles × depth (W1) | cycles × depth (W2) | cells × depth | MACs / request (W1 / W2) |
|---|---|---|---|---|
| A | 2,908,231 | 21,229,639 | 8,034,360 | 6.40 / 7.01 |
| B | 2,928,695 | 21,852,215 | **1,789,205** | 6.40 / 7.01 |
| C | **2,295,095** | **16,487,735** | 1,807,135 | 6.40 / 7.01 |

Sorting by each column gives a different winner:

| Column | Ranking |
|---|---|
| cycles | A < C < B |
| cells | B < C < A |
| depth | B = C < A |
| cycles × depth | C < A < B |
| cells × depth | B < C < A |

Two results stand out. **B is slower than A in real time**: it saves 23% depth but uses 30% more cycles. **C is never last in any column.**

## 2. Predictions (made before building) and where they were wrong

**Cycles per tile.**

| Design | Prediction | Reason |
|---|---|---|
| A | 9 | one request per cycle |
| B | 8 + ℓ = 12 | the next LoadA waits ℓ − 1 cycles for the Mul to release A |
| C | max(9, ℓ) = 9 | loads overlap the Mul |

C also has ℓ − 1 = 3 stalls per *readout*, because the first ReadC must wait for the last Mul. For E readouts of T tiles each (R requests in total), that gives:

- A: R + 1
- B: R + E·T·(ℓ−1) + 1, which predicts 53,249 and 397,313
- C: R + E·(ℓ−1) + 1, which predicts 41,729 and 299,777

**All six predictions matched exactly.** The usual 1-cycle-per-tile discrepancy was designed out. Step 0 runs in the same cycle the Mul is accepted, signalled by a `PulseWire`. With the more obvious "accept, then step" structure, B measured **13** cycles/tile (57,345 / 430,081 cycles).

**Cells.** Predicted A ≫ C > B. ✔. C costs B only +326 cells (1%) for the second copy of A and B.

**Logic depth. This prediction was wrong.** I expected the depth to fall roughly in step with the serial adds removed (A: 1 multiply + 4 adds; B: 1 multiply + 1 add), so B ≈ half of A, and C one mux level deeper than B. Measured: B = C = 55, only 23% below A's 71. Three things I had missed (see §3.4):

- the multiply is about as long as the whole K-sum;
- serialising the Mul *adds* about 8 levels of step decode and operand select in front of the multiplier;
- C's extra bank mux sits beside B's equivalent `busy ? step : 0` mux, so it adds nothing.

## 3. Answers to §10

**3.1 Where do the cycles go?**
- A: 1 stall per workload, at the end.
- B: 3 stalls after *every* Mul. 4,096 × 3 = 12,288 of W1's 12,289, and 32,768 × 3 of W2's 98,305. The stall is a LoadA held back by an in-flight Mul.
- C: 3 stalls per readout, where the first ReadC waits for the last Mul: 256 × 3 + 1 = 769 in both workloads. No load ever waits.

**3.2 Why is MACs/request the same for all three?** A tile is 9 requests (8 loads, 1 Mul) for 64 MACs, plus 16 ReadCs per readout. That count is fixed by the interface (one 32-bit word, i.e. four Int8 values, per request) and by the tile shape. A design only changes how many *cycles* each request takes, never how many requests there are.

W2 (7.01) is closer to 64/9 = 7.11 than W1 (6.40) because readout is a smaller share of its requests. To move the number you must move more data per request or do more work per byte:
- a wider word: 64-bit registers, or using rs2 as a second operand, would halve the loads to 64/5 = 12.8;
- a bigger tile: about 2S MACs/request for S×S×S;
- the unit fetching its own operands (DMA, Appendix A).

**3.3 What sets the longest path?** From yosys `ltp`:
- **A (71 levels):** operand register → multiplier partial-product tree (≈18) → the multiplier's carry-propagate add (≈9) → **four chained 32-bit accumulate adds (≈42, ≈10 each)** → C write mux (2). In A, the **summation over K dominates**, not the multiply.
- **B/C (55):** step decode + operand select (≈8) → multiply (≈32) → one accumulate add (≈13) → write mux (2). Here the multiply dominates.

The trap is that B has a quarter of the multipliers but only 23% less depth. Two experiments confirm that "fewer/smaller multipliers" and "shorter path" are different properties:
- **16-bit products** (Int8×Int8 always fits) halve the cells: A 113k→56k, B 32.5k→18.3k. Depth barely moves: A 71→68, B 55→49.
- **Writing A's sum as a tree** `(p0+p1)+(p2+p3)` gave an *identical* netlist: bsc normalises the sum, so the source-level tree never reaches yosys.

**3.4 What happens when a LoadA arrives while a Mul is in progress?** §3 requires the Mul to use A exactly as it was when the Mul was issued, and the LoadA to affect only later Muls. Legitimate answers, with their costs:

1. **Stall it** (Design B): ℓ − 1 cycles per tile, +33% cycles.
2. **Let it in during the Mul's last step** (not built): the register write lands after that step's read. This would save 1 cycle/tile, but the load rule then has to see "busy except last step", which conflicts with the step rule unless A is a `ConfigReg`.
3. **Buffer it** (Design C): 0 cycles, +1% cells.

Ping-pong banks are only correct if the loads in each tile overwrite everything the next Mul reads. A program that reloads only A while keeping B would multiply a two-tile-old B. That is legal under the contract, even though this testbench never does it. So C keeps a load buffer that always holds A and B in request order, and **snapshots** it into the Mul buffer when a Mul starts. That is the "bank flip". It has the same 512 bits of state and no stale-bank case.

Other waits in C:
- **ReadC** must wait until the Mul finishes, because C is rewritten on every step.
- **A second Mul** must wait too, because it would overwrite the snapshot. This never happens here: Muls arrive 9 requests apart and ℓ = 4.

**3.5 Why does W2 cost more than W1 per readout, but less per MAC?**

| Design A | W1 | W2 | Change |
|---|---|---|---|
| cycles per readout | 40,961 / 256 = 160 | 299,009 / 256 = 1,168 | 7.3× |
| cycles per MAC | 0.1563 | 0.1426 | −8.8% |

Per readout, W2 accumulates 128 Muls instead of 16, so it does 8× the work. Per MAC, the fixed 16 ReadCs per readout are spread over 8× more MACs.

**C is the most sensitive** to the workload. Its W2/W1 cycles-per-MAC ratio is 0.898, against 0.912 for A and 0.933 for B. All of C's overhead is per readout, so deep accumulation erases it: C is +1.9% over A on W1 and only +0.26% on W2. B is the least sensitive, because its overhead is per Mul. Its gap to A even *grows*, from +30.0% to +32.9%, as cheap ReadCs become a smaller share of the work.

**3.6 How wide must the accumulator be?** The largest product of two W_E-bit signed values is (−2^(W_E−1))² = 2^(2W_E−2). With n Muls between readouts, each element sums n·K products, so it needs

  n · K · 2^(2W_E − 2) ≤ 2^(W_ACC − 1) − 1, which roughly means W_ACC ≥ 2·W_E + ⌈log₂(n·K)⌉.

- **At W_ACC = 16, no Muls are safe.** A single Mul can reach 4 × 16,384 = 65,536 > 32,767.
- **At W_ACC = 32:** n ≤ 32,767 Muls, against the 512 that a 2048-deep K needs.
- **With the testbench's data in [−8, 7]:** the largest product is 64, so 16 bits would allow 127 Muls. W2's 128 would be one too many.

This is why C is 32 bits wide and must be drained via ReadC. It is also why a row of C takes 4 reads while a row of A takes 1 load.

**3.7 When does a DMA-fed unit stop being instruction-bound?** A 4×4×4 tile is 32 bytes for 64 MACs, i.e. 2 MACs/byte. Fed through registers, 9 instructions per tile cap the unit at 64 MACs per 9 issue slots, whatever the hardware. With descriptor DMA the instruction cost per tile is about 0, so the unit is **memory-bound already at the 4×4×4 tile**.

The bandwidth it needs, at 1 GHz:

| Design | One Mul every | Bytes needed per cycle | Bandwidth |
|---|---|---|---|
| A | 1 cycle | 32 | 32 GB/s |
| C | 4 cycles | 8 | 8 GB/s |

MACs/byte = S/2, so a 64-MAC/cycle array needs 128/S bytes per cycle. Getting it down to 8 B/cycle takes S ≥ 16.

One guarantee the OS must add: **page pinning**. The buffers' physical pages must not be moved or swapped out while the transfer is in flight. Coherence and address translation are others. The register interface needs none of these.

**3.8 What did `make schedule` show?**
- bsc cannot see that `pw_start` implies "a Mul is at the head of the queue". So it reports `rl_mul_step` as conflicting with `rl_read_c` (C) and with the loads (B), citing `rg_c`, `rg_a` and `rg_busy`. Combined with `fire_when_enabled`, that is a compile error. The rules are exclusive (both need `!rg_busy` and a non-Mul at the head), so `mutually_exclusive` states it, and bsc adds a runtime check.
- In C, the schedule shows `rl_mul_step` before `rl_load_a`, so they fire in the same cycle. That overlap is what double buffering buys.
- Because bsc schedules and builds *whole rules*, computing step 0 inside the Mul-accept rule (instead of signalling the step rule) **duplicates the multipliers**: 62,149 cells instead of 32,531, with the same cycles.

## 4. Choice

**Priority: time to finish the job (cycles × logic_depth).** Design C wins it by 21% on W1 and 22% on W2 over A, and by 22–25% over B. It costs 29% of A's cells and 1% more than B's. It has the best cycles × depth and is within 1% of the best cells × depth, so no column punishes it.

**Strongest argument against C:** logic_depth only matters if this unit sets the clock. In Part 2 it sits beside a CPU whose own critical path may already be longer. If the CPU clock is set elsewhere, A's 71 levels are free, and A wins on cycles: 1.9% fewer on W1, 0.26% on W2. A's Mul also finishes in one cycle, so it never interacts with the pipeline's hazard logic or holds up in-order retirement. A costs 3.4× the cells for that, which I judge not worth it. If area × delay were the priority, B would win by 1%, at 30% more cycles.

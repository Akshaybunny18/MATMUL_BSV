// MatMul.bsv --- THE SUBMITTED DESIGN: Design C, K-serial with double buffering.
//
// This is MatMulC.bsv with the package renamed to MatMul (the testbench imports
// MatMul).  Why C was chosen: REPORT.md.  The other two designs: MatMulA.bsv,
// MatMulB.bsv.
//
// Same arithmetic as Design B (one outer product per cycle, 16 multipliers,
// l = 4), but with two copies of A and B:
//
//   rg_a,     rg_b       the LOAD buffer.  LoadA/LoadB always write here, and
//                        it always holds A and B exactly as a one-at-a-time
//                        unit would see them.
//   rg_a_mul, rg_b_mul   the MUL buffer.  A snapshot of the load buffer taken
//                        when a Mul starts; steps 1..3 read only this.
//
// So while a Mul works through its steps, the next tile's loads fill the load
// buffer without disturbing it.  The "bank flip" is the snapshot at Mul start.
//
// Why a snapshot rather than two ping-pong banks with a "current" bit: after a
// flip, a ping-pong bank holds the matrices from two tiles ago.  If software
// reloads only A and reuses B (legal under the contract), the next Mul would
// use a stale B -- an observable difference, so a correctness bug, even though
// this testbench (which reloads all eight rows every tile) would never see it.
// The snapshot keeps the load buffer architecturally exact.  Same 512 bits of
// A/B state.
//
// What still has to wait (spec §3):
//   * ReadC, until the Mul is done -- C is being rewritten for 4 cycles.
//   * a second Mul, until the first is done -- it would overwrite the snapshot.
//     (Never happens here: Muls are 9 requests apart and a Mul takes 4.)
// Loads never wait.  Cost: l - 1 = 3 stalls per readout, not per tile, so
// 9 cycles per tile.
//
// Keep the (* synthesize *) attribute: `make depth` needs it to find the
// module boundary.

package MatMul;

import Vector   :: *;
import FIFOF    :: *;
import MM_Types :: *;

typedef Bit #(TLog #(K_DIM)) KIdx;      // which outer product: 0 .. K-1

// ================================================================

function Vector #(M_DIM, Elem) f_col (A_Mat a, KIdx l);
   Vector #(M_DIM, Elem) v = newVector;
   for (Integer i = 0; i < m_dim; i = i + 1)
      v[i] = a[i][l];
   return v;
endfunction

// One outer product added into C.  Along one output: one multiply, one add.
function C_Mat f_outer (Vector #(M_DIM, Elem) acol, Vector #(N_DIM, Elem) brow,
			C_Mat c);
   C_Mat o = c;
   for (Integer i = 0; i < m_dim; i = i + 1)
      for (Integer j = 0; j < n_dim; j = j + 1)
	 o[i][j] = c[i][j] + (signExtend (acol[i]) * signExtend (brow[j]));
   return o;
endfunction

// ================================================================

(* synthesize *)
module mkMatMul (MatMul_IFC);

   // Load buffer: what A and B are, in request order.
   Reg #(A_Mat) rg_a     <- mkReg (replicate (replicate (0)));
   Reg #(B_Mat) rg_b     <- mkReg (replicate (replicate (0)));
   // Mul buffer: what the in-flight Mul is multiplying.
   Reg #(A_Mat) rg_a_mul <- mkReg (replicate (replicate (0)));
   Reg #(B_Mat) rg_b_mul <- mkReg (replicate (replicate (0)));

   Reg #(C_Mat) rg_c     <- mkReg (replicate (replicate (0)));

   Reg #(Bool)  rg_busy  <- mkReg (False);   // a Mul has steps left after this cycle
   Reg #(KIdx)  rg_step  <- mkReg (0);       // the step to do next while busy

   PulseWire pw_start <- mkPulseWire;

   FIFOF #(MM_Req) f_req <- mkFIFOF;
   FIFOF #(MM_Rsp) f_rsp <- mkFIFOF;

   // ---- Loads: never wait.  They write only the load buffer, which no
   // in-flight step reads.  (rl_mul_step reads rg_a/rg_b only on a start
   // cycle, and a start cycle dequeues the Mul, not a load.)

   rule rl_load_a (f_req.first matches tagged LoadA .w);
      f_req.deq;
      let a = rg_a;
      a[w.row] = reverse (unpack (w.word));
      rg_a <= a;
      f_rsp.enq (mm_rsp_none);
   endrule

   rule rl_load_b (f_req.first matches tagged LoadB .w);
      f_req.deq;
      let b = rg_b;
      b[w.row] = reverse (unpack (w.word));
      rg_b <= b;
      f_rsp.enq (mm_rsp_none);
   endrule

   // ---- ReadC: waits for the in-flight Mul to finish.
   rule rl_read_c (f_req.first matches tagged ReadC .x &&& !rg_busy);
      f_req.deq;
      let c = rg_c;
      Acc v = c [x.row][x.chunk];
      c [x.row][x.chunk] = 0;
      rg_c <= c;
      f_rsp.enq (mm_rsp_value (pack (v)));
   endrule

   // ---- Mul: waits only for a previous Mul.
   rule rl_mul_start (f_req.first matches tagged Mul &&& !rg_busy);
      f_req.deq;
      f_rsp.enq (mm_rsp_none);
      pw_start.send;
   endrule

   // ---- The arithmetic.
   //
   // On the start cycle the snapshot has not been written yet (registers
   // update at the clock edge), so step 0 reads column 0 / row 0 straight from
   // the load buffer -- which is exactly what the snapshot will hold -- and
   // takes the snapshot in the same cycle.  Steps 1..3 read the snapshot.
   //
   // bsc cannot see that pw_start implies a Mul at the head of the queue, so
   // it cannot prove this rule and rl_read_c (both write rg_c) never fire
   // together.  They don't: rl_read_c needs !rg_busy and a ReadC at the head.

   (* fire_when_enabled *)
   (* mutually_exclusive = "rl_read_c, rl_mul_step" *)
   rule rl_mul_step (rg_busy || pw_start);
      KIdx l = rg_busy ? rg_step : 0;

      Vector #(M_DIM, Elem) acol = rg_busy ? f_col (rg_a_mul, rg_step)
					   : f_col (rg_a, 0);
      Vector #(N_DIM, Elem) brow = rg_busy ? rg_b_mul [rg_step]
					   : rg_b [0];
      if (! rg_busy) begin
	 rg_a_mul <= rg_a;
	 rg_b_mul <= rg_b;
      end

      rg_c    <= f_outer (acol, brow, rg_c);
      rg_busy <= (l != fromInteger (k_dim - 1));
      rg_step <= l + 1;
   endrule

   method Action req (MM_Req r) = f_req.enq (r);

   method ActionValue #(MM_Rsp) rsp;
      f_rsp.deq;
      return f_rsp.first;
   endmethod
endmodule

endpackage: MatMul

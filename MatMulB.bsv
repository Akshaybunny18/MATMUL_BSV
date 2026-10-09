// MatMulB.bsv --- Design B: K-serial.
//
// `Mul` is split across K = 4 cycles, one outer product per cycle:
//
//     cycle l:   C[i][j] += A[i][l] * B[l][j]     for all 16 (i, j) at once
//
// 16 multipliers and 16 accumulating adders used four times, instead of 64
// multipliers and 16 four-term sums used once.  l = 4.
//
// Sequential order (spec §3): while a Mul is in flight its later steps still
// read A, B and C, so every other request must wait until it finishes --
// a LoadA would change A underneath it, a ReadC would see a half-updated C.
// Requests are in order, so "wait" means the queue stops.  Cost: l - 1 = 3
// stall cycles after every Mul, i.e. 8 + l = 12 cycles per tile.
//
// To build or measure it, it has to be `MatMul.bsv` with `package MatMul`.
// `./measure.sh MatMulB.bsv` does that in a scratch directory.

package MatMulB;

import Vector   :: *;
import FIFOF    :: *;
import MM_Types :: *;

typedef Bit #(TLog #(K_DIM)) KIdx;      // which outer product: 0 .. K-1

// ================================================================
// Column l of A, selected at run time (a 4:1 mux per element).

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

   Reg #(A_Mat) rg_a <- mkReg (replicate (replicate (0)));
   Reg #(B_Mat) rg_b <- mkReg (replicate (replicate (0)));
   Reg #(C_Mat) rg_c <- mkReg (replicate (replicate (0)));

   // rg_busy: a Mul has steps left to do after this cycle's.
   // rg_step: the step to do next while busy.
   Reg #(Bool) rg_busy <- mkReg (False);
   Reg #(KIdx) rg_step <- mkReg (0);

   // Set by rl_mul_start so that step 0 runs in the same cycle the Mul is
   // accepted.  Doing step 0 inside rl_mul_start instead would instantiate a
   // second set of 16 multipliers: bsc does not share hardware across rules.
   PulseWire pw_start <- mkPulseWire;

   FIFOF #(MM_Req) f_req <- mkFIFOF;
   FIFOF #(MM_Rsp) f_rsp <- mkFIFOF;

   // ---- Requests.  Every one of them waits while a Mul is in flight.

   rule rl_load_a (f_req.first matches tagged LoadA .w &&& !rg_busy);
      f_req.deq;
      let a = rg_a;
      a[w.row] = reverse (unpack (w.word));
      rg_a <= a;
      f_rsp.enq (mm_rsp_none);
   endrule

   rule rl_load_b (f_req.first matches tagged LoadB .w &&& !rg_busy);
      f_req.deq;
      let b = rg_b;
      b[w.row] = reverse (unpack (w.word));
      rg_b <= b;
      f_rsp.enq (mm_rsp_none);
   endrule

   rule rl_read_c (f_req.first matches tagged ReadC .x &&& !rg_busy);
      f_req.deq;
      let c = rg_c;
      Acc v = c [x.row][x.chunk];
      c [x.row][x.chunk] = 0;
      rg_c <= c;
      f_rsp.enq (mm_rsp_value (pack (v)));
   endrule

   // The Mul's response carries no value, so it can go out as soon as the Mul
   // is accepted: nothing behind it can run until the Mul is done anyway.
   rule rl_mul_start (f_req.first matches tagged Mul &&& !rg_busy);
      f_req.deq;
      f_rsp.enq (mm_rsp_none);
      pw_start.send;
   endrule

   // ---- The arithmetic: the only rule that multiplies.
   //
   // bsc cannot see that pw_start implies "the head request is a Mul", so it
   // cannot prove this rule never fires with the others that touch A, B or C.
   // It is true (they all need !rg_busy and a non-Mul at the head; this rule
   // needs rg_busy or a Mul at the head), so say so.

   (* fire_when_enabled *)
   (* mutually_exclusive = "rl_load_a, rl_load_b, rl_read_c, rl_mul_step" *)
   rule rl_mul_step (rg_busy || pw_start);
      KIdx l = rg_busy ? rg_step : 0;
      rg_c    <= f_outer (f_col (rg_a, l), rg_b[l], rg_c);
      rg_busy <= (l != fromInteger (k_dim - 1));
      rg_step <= l + 1;
   endrule

   method Action req (MM_Req r) = f_req.enq (r);

   method ActionValue #(MM_Rsp) rsp;
      f_rsp.deq;
      return f_rsp.first;
   endmethod
endmodule

endpackage: MatMulB

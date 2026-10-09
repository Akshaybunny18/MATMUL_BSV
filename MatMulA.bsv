// MatMulA.bsv --- Design A: combinational.
//
// `Mul` computes the whole 4x4x4 product as one combinational expression in a
// single rule firing: 64 multipliers and 16 four-term sums, l = 1.  This is
// the reference the other two designs are checked against.
//
// To build or measure it, it has to be `MatMul.bsv` with `package MatMul`
// (the testbench imports MatMul).  `./measure.sh MatMulA.bsv` does that in a
// scratch directory without touching the files here.

package MatMulA;

import Vector   :: *;
import FIFOF    :: *;
import MM_Types :: *;

// ================================================================
// The whole product as one expression.
//
// Along one output: one multiply, then K adds in series (`s = s + ...` is a
// chain, not a tree).  That chain is the critical path.

function C_Mat f_all (A_Mat a, B_Mat b, C_Mat c);
   C_Mat o = c;
   for (Integer i = 0; i < m_dim; i = i + 1)
      for (Integer j = 0; j < n_dim; j = j + 1) begin
	 Acc s = c[i][j];
	 for (Integer l = 0; l < k_dim; l = l + 1)
	    s = s + (signExtend (a[i][l]) * signExtend (b[l][j]));
	 o[i][j] = s;
      end
   return o;
endfunction

// ================================================================

(* synthesize *)
module mkMatMul (MatMul_IFC);

   Reg #(A_Mat) rg_a <- mkReg (replicate (replicate (0)));
   Reg #(B_Mat) rg_b <- mkReg (replicate (replicate (0)));
   Reg #(C_Mat) rg_c <- mkReg (replicate (replicate (0)));

   FIFOF #(MM_Req) f_req <- mkFIFOF;
   FIFOF #(MM_Rsp) f_rsp <- mkFIFOF;

   // One rule per request type: bsc schedules whole rules.
   rule rl_load_a (f_req.first matches tagged LoadA .w);
      f_req.deq;
      let a = rg_a;
      // Element 0 in the low-order bits; `pack` on a Vector puts index 0 in
      // the HIGH bits, hence the reverse.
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

   rule rl_mul (f_req.first matches tagged Mul);
      f_req.deq;
      rg_c <= f_all (rg_a, rg_b, rg_c);
      f_rsp.enq (mm_rsp_none);
   endrule

   // Destructive read.  At W_ACC = 32 one word is one element, so `chunk` is
   // the column index.
   rule rl_read_c (f_req.first matches tagged ReadC .x);
      f_req.deq;
      let c = rg_c;
      Acc v = c [x.row][x.chunk];
      c [x.row][x.chunk] = 0;
      rg_c <= c;
      f_rsp.enq (mm_rsp_value (pack (v)));
   endrule

   method Action req (MM_Req r) = f_req.enq (r);

   method ActionValue #(MM_Rsp) rsp;
      f_rsp.deq;
      return f_rsp.first;
   endmethod
endmodule

endpackage: MatMulA

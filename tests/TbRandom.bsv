// TbRandom.bsv --- random stress test for mkMatMul.  Not part of the graded
// harness; TbMatMul.bsv is.
//
// TbMatMul only ever sends the fixed tile pattern (4 LoadA, 4 LoadB, Mul, ...,
// 16 ReadC).  This sends a random mix of all four requests, so it also covers
// what that pattern never does:
//
//   * Mul immediately after Mul          (C: second Mul must wait for the first)
//   * ReadC immediately after Mul        (B, C: must see the finished C)
//   * LoadA/LoadB immediately after Mul  (B: must not change A/B mid-Mul)
//   * reloading only A, or only some rows, and reusing the rest
//   * full-range Int8 operands, with Int32 wrap-around
//   * random back-pressure on the response side
//
// Every response -- including has_value = False for LoadA/LoadB/Mul -- is
// checked against a model that processes each request completely, one at a
// time, in order (spec §3).

package TbRandom;

import Vector   :: *;
import FIFOF    :: *;
import LFSR     :: *;
import MM_Types :: *;
import MatMul   :: *;

function C_Mat ref_mac (A_Mat a, B_Mat b, C_Mat c);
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

Integer n_reqs = 500000;

(* synthesize *)
module mkTbRandom (Empty);

   MatMul_IFC dut <- mkMatMul;

   LFSR #(Bit #(32)) lfsr_req <- mkLFSR_32;      // request stream
   LFSR #(Bit #(16)) lfsr_bp  <- mkLFSR_16;      // response back-pressure

   Reg #(A_Mat) rg_a <- mkReg (replicate (replicate (0)));
   Reg #(B_Mat) rg_b <- mkReg (replicate (replicate (0)));
   Reg #(C_Mat) rg_c <- mkReg (replicate (replicate (0)));

   Reg #(Bit #(32)) rg_sent  <- mkReg (0);
   Reg #(Bit #(32)) rg_cmp   <- mkReg (0);
   Reg #(Bit #(32)) rg_errs  <- mkReg (0);
   Reg #(Bit #(32)) rg_reads <- mkReg (0);
   Reg #(Bit #(32)) rg_cycle <- mkReg (0);

   FIFOF #(MM_Rsp) f_expect <- mkSizedFIFOF (1024);
   FIFOF #(MM_Rsp) f_got    <- mkSizedFIFOF (1024);

   rule rl_cycle;
      rg_cycle <= rg_cycle + 1;
   endrule

   rule rl_drive (rg_sent < fromInteger (n_reqs));
      // Consecutive LFSR values are shifted copies of each other, so their
      // low bits are strongly correlated (with raw bits, a Mul was NEVER
      // followed directly by a LoadA).  Mix them before use.
      Bit #(32) s = lfsr_req.value;
      lfsr_req.next;
      Bit #(32) r = s * 32'h9E3779B1;
      r = r ^ (r >> 15);
      r = r * 32'h85EBCA6B;
      r = r ^ (r >> 13);
      Bit #(8)  row  = zeroExtend (r[4:3]);
      Bit #(8)  chk  = zeroExtend (r[6:5]);
      Bit #(32) word = r ^ (s << 9);

      // 3/8 loads, 2/8 Mul, 3/8 ReadC: Muls often arrive back to back, and
      // reads and loads often come straight after a Mul.
      case (r[2:0])
	 0, 1: begin
		  dut.req (tagged LoadA MM_Wr {row: row, chunk: 0, word: word});
		  let a = rg_a;  a[row] = reverse (unpack (word));  rg_a <= a;
		  f_expect.enq (mm_rsp_none);
	       end
	 2:    begin
		  dut.req (tagged LoadB MM_Wr {row: row, chunk: 0, word: word});
		  let b = rg_b;  b[row] = reverse (unpack (word));  rg_b <= b;
		  f_expect.enq (mm_rsp_none);
	       end
	 3, 4: begin
		  dut.req (tagged Mul);
		  rg_c <= ref_mac (rg_a, rg_b, rg_c);
		  f_expect.enq (mm_rsp_none);
	       end
	 default: begin
		  dut.req (tagged ReadC MM_Rd {row: row, chunk: chk});
		  let c = rg_c;
		  f_expect.enq (mm_rsp_value (pack (c[row][chk])));
		  c[row][chk] = 0;
		  rg_c <= c;
	       end
      endcase
      rg_sent <= rg_sent + 1;
   endrule

   // Drain responses only about 3 cycles in 4, so the unit sees back-pressure.
   rule rl_drain (lfsr_bp.value[1:0] != 0);
      let r <- dut.rsp;
      f_got.enq (r);
   endrule

   rule rl_bp;
      lfsr_bp.next;
   endrule

   rule rl_compare;
      let got  = f_got.first;    f_got.deq;
      let want = f_expect.first; f_expect.deq;
      if (got.has_value != want.has_value
	  || (want.has_value && got.value != want.value)) begin
	 if (rg_errs < 5)
	    $display ("  mismatch at response %0d: got %0d/%0d, expected %0d/%0d",
		      rg_cmp, got.has_value, got.value, want.has_value, want.value);
	 rg_errs <= rg_errs + 1;
      end
      if (want.has_value) rg_reads <= rg_reads + 1;
      rg_cmp <= rg_cmp + 1;
   endrule

   rule rl_done (rg_cmp == fromInteger (n_reqs));
      $display ("random stress: %0d requests (%0d ReadC checked), %0d cycles, %0d errors",
		rg_cmp, rg_reads, rg_cycle, rg_errs);
      $display (rg_errs == 0 ? "RANDOM OK" : "RANDOM FAILED");
      $finish (0);
   endrule
endmodule

endpackage: TbRandom

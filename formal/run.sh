#!/bin/sh
# SPDX-License-Identifier: MIT
# usage: formal/run.sh [control|data|reach]...   proofs on the RTL with yosys and its bundled abc
#   control  unbounded proof (property-directed reachability) of the coherence rules
#   data     bounded check that every read returns the latest write, 22 cycles from reset
#   reach    shows that the harness really reaches dirty transfers both ways plus a write-back
RTL=${RTL:-rtl}
mkdir -p build
one() {
  t=$1; f=build/fv_$t
  D=$(echo $t | tr a-z A-Z)
  yosys -q -p "read_verilog -sv -formal -D$D $RTL/ram_sdp.sv $RTL/l1d.sv $RTL/coh_bus.sv formal/fv_mesi.sv; prep -top fv_mesi; flatten;
    memory_map; async2sync; opt -full; setundef -anyseq; opt -full; dffunmap; delete -output; techmap; opt -fast; dffunmap;
    abc -g AND -fast; opt_clean; dffunmap; abc -g AND -fast; opt_clean; write_aiger -I -B -zinit -no-startoffset -map $f.aim $f.aig" > $f.log 2>&1 || { tail -5 $f.log; exit 1; }
  P="read_aiger $f.aig; fold; strash; dc2; scorr; dc2"
  case $t in
    control) yosys-abc -c "$P; pdr -T 300" >> $f.log; grep -q "Property proved" $f.log && echo "PASS control: proved for all time" ;;
    data)    yosys-abc -c "$P; bmc3 -F 23 -T 300" >> $f.log; grep -q "No output asserted in 23 frames" $f.log && echo "PASS data: no stale read within 22 cycles of reset" ;;
    reach)   yosys-abc -c "$P; bmc3 -F 60 -T 300" >> $f.log; grep -q "was asserted in frame" $f.log && echo "PASS reach: $(sed -n 's/.*asserted in \(frame [0-9]*\).*/\1/p' $f.log)" ;;
  esac || { echo "FAIL $t"; tail -3 $f.log; exit 1; }
}
pids=
for t in ${*:-control data reach}; do one $t & pids="$pids $!"; done
rc=0; for p in $pids; do wait $p || rc=1; done; exit $rc

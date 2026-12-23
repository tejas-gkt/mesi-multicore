RTL := $(sort $(wildcard rtl/*.sv))
VL  := verilator --cc --exe --build -j 1 -O3 --x-assign unique --x-initial unique --top-module rv32_smp -Wno-fatal
# name = harts, extra parameters
CFG_n2      := 2
CFG_n4      := 4
CFG_n4_sb0  := 4 -GSB=0
CFG_n2_tiny := 2 -GDC_SETS=2 -GIC_SETS=4
CFG_n2_msi  := 2 -GMESI=0 -GC2C=0 -GDC_SETS=4
CFGS := n2 n4 n4_sb0 n2_tiny n2_msi
.PHONY: all test lint random litmus formal mutate bench plots synth clean
all: test bench
test: lint random litmus formal

lint:
	verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM --top-module rv32_smp $(RTL)
build/%/sim: $(RTL) $(wildcard tb/*)
	@mkdir -p build
	$(VL) -CFLAGS "-O2 -DNH=$(firstword $(CFG_$*))" -GN=$(CFG_$*) -Mdir build/$* $(RTL) $(CURDIR)/tb/sim.cpp -o sim > build/$*.log 2>&1 || (tail -20 build/$*.log; false)
random: $(CFGS:%=build/%/sim)
	python3 scripts/run_random.py build/n2/sim 200 1 2
	python3 scripts/run_random.py build/n4/sim 100 1 4
	python3 scripts/run_random.py build/n4_sb0/sim 60 500 4
	python3 scripts/run_random.py build/n2_tiny/sim 150 700 2
	python3 scripts/run_random.py build/n2_msi/sim 150 900 2
litmus: build/n4/sim build/n4_sb0/sim
	python3 scripts/run_litmus.py
formal:
	./formal/run.sh
mutate: litmus
	python3 scripts/mutate.py
bench:
	python3 scripts/bench.py
plots:
	python3 scripts/plot.py
synth:
	python3 synth/run.py
clean:
	rm -rf build
.SECONDARY:

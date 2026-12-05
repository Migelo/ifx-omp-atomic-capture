FC     ?= ifx
FFLAGS ?= -O2 -fiopenmp -fopenmp-targets=spir64

# Ahead-of-time for PVC instead of JIT:
#   make FFLAGS='-O2 -fiopenmp -fopenmp-targets=spir64_gen -Xopenmp-target-backend "-device pvc"'

repro: repro.f90
	$(FC) $(FFLAGS) -o $@ $<

run: repro
	./repro

codegen:
	./check_codegen.sh

clean:
	rm -rf repro *.mod codegen/

.PHONY: run codegen clean

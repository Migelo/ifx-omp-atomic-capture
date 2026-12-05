// icpx -O2 -fiopenmp -fopenmp-targets=spir64 atomic_capture.cpp
// C++ control for repro.f90: run ./compare.sh to see the SPIR-V atomic per kernel.
// Five atomic-capture spellings of the same fetch-and-increment, plus a plain
// atomic update; the kernels are otherwise identical.

#define MAPS map(to: bin[0:n]) map(tofrom: counter[0:nbins], pos[0:n])

extern "C" void scatter_c_postfix(int n, int nbins, const int *bin, int *counter, int *pos) {
#pragma omp target teams distribute parallel for MAPS
    for (int i = 0; i < n; ++i) {
        int p;
#pragma omp atomic capture
        p = counter[bin[i]]++;                                   // old value
        pos[i] = p + 1;
    }
}

extern "C" void scatter_c_prefix(int n, int nbins, const int *bin, int *counter, int *pos) {
#pragma omp target teams distribute parallel for MAPS
    for (int i = 0; i < n; ++i) {
        int p;
#pragma omp atomic capture
        p = ++counter[bin[i]];                                   // new value
        pos[i] = p;
    }
}

extern "C" void scatter_c_block_old(int n, int nbins, const int *bin, int *counter, int *pos) {
#pragma omp target teams distribute parallel for MAPS
    for (int i = 0; i < n; ++i) {
        int p;
#pragma omp atomic capture
        { p = counter[bin[i]]; counter[bin[i]] = counter[bin[i]] + 1; }   // Fortran form 1 shape
        pos[i] = p + 1;
    }
}

extern "C" void scatter_c_block_new(int n, int nbins, const int *bin, int *counter, int *pos) {
#pragma omp target teams distribute parallel for MAPS
    for (int i = 0; i < n; ++i) {
        int p;
#pragma omp atomic capture
        { counter[bin[i]] = counter[bin[i]] + 1; p = counter[bin[i]]; }   // Fortran form 2 shape
        pos[i] = p;
    }
}

extern "C" void scatter_c_block_new_pluseq(int n, int nbins, const int *bin, int *counter, int *pos) {
#pragma omp target teams distribute parallel for MAPS
    for (int i = 0; i < n; ++i) {
        int p;
#pragma omp atomic capture
        { counter[bin[i]] += 1; p = counter[bin[i]]; }
        pos[i] = p;
    }
}

extern "C" void scatter_c_update(int n, int nbins, const int *bin, int *counter, int *pos) {
#pragma omp target teams distribute parallel for MAPS
    for (int i = 0; i < n; ++i) {
#pragma omp atomic update
        counter[bin[i]]++;                                       // no capture
        pos[i] = 0;
    }
}

int main() { return 0; }

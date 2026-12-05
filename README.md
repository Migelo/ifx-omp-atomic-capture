# ifx: `atomic capture` written update-then-capture becomes a CAS retry loop on Intel GPUs

When ifx compiles OpenMP offload code for Intel GPUs (`-fopenmp-targets=spir64`),
the two legal ways of writing an atomic fetch-and-increment produce different
device code:

```fortran
! FORM 1: capture old, then update          ! FORM 2: update, then capture new
!$omp atomic capture                        !$omp atomic capture
p = counter(b)                              counter(b) = counter(b) + 1
counter(b) = counter(b) + 1                 p = counter(b)
!$omp end atomic                            !$omp end atomic
slot = p + 1                                slot = p
```

| | SPIR-V emitted by ifx |
|---|---|
| **Form 1** | one `OpAtomicIAdd`, i.e. a hardware atomic fetch-add |
| **Form 2** | a call to `__kmpc_atomic_load`, then `OpIAdd` and `OpAtomicCompareExchange`, then a branch back to retry if the compare failed |

Both forms mean the same thing. Form 2 is simply a fetch-add plus one, but ifx
turns it into a compare-and-swap loop. When many work-items hit the same
counter, only one CAS succeeds per round and the rest retry, so the threads end
up taking turns.

**Impact (dHybridR on Aurora, PVC).** In the counting-sort scatter of
`ParticleSort_GPU`, with 16M particles in 250k cells, switching from Form 2 to
Form 1 cut the index step from **528 ms to 7.76 ms**. The whole sort went from
540 ms to 18 ms, about 30x
([AstroplasmasUChicago/dHybridR@520354c](https://github.com/AstroplasmasUChicago/dHybridR/commit/520354cc2e619913f0b345ecf388a207040c9008)).

**Impact (this reproducer on Aurora, PVC).** Same sizes, one tile: Form 1
takes **8.2 ms**, Form 2 **556 ms** (68x). Even when neighbouring work-items
hit different counters, Form 2 is still 2.9x slower. See
[results on PVC](#results-on-pvc-aurora).

**Workaround:** write Form 1 and add the increment yourself.

## Affected versions

Checked with [`check_codegen.sh`](check_codegen.sh). No GPU is needed, because
the check only reads the SPIR-V that ifx embeds in the binary.

| ifx | Form 1 | Form 2 |
|---|---|---|
| 2025.0.4 | `AtomicIAdd` | CAS retry loop |
| 2025.1.1 | `AtomicIAdd` | CAS retry loop |
| 2025.2.1 | `AtomicIAdd` | CAS retry loop |
| 2025.3.2 | `AtomicIAdd` | CAS retry loop |
| 2026.0.0 | `AtomicIAdd` | CAS retry loop |
| 2026.1.1 | `AtomicIAdd` | CAS retry loop |
| **2026.2.1** (newest, 2026-11-18) | `AtomicIAdd` | CAS retry loop |

The [CI workflow](.github/workflows/codegen.yml) re-runs this matrix every week,
together with the icpx comparison below. A green job means the slow lowering
is still there.

## Only ifx does this: icpx gets it right

[`compare.sh`](compare.sh) builds the same kernel in C++ with icpx
([`atomic_capture.cpp`](atomic_capture.cpp)) and in more Fortran spellings
with ifx ([`variants.f90`](variants.f90)), then shows which atomic each
kernel gets. Results with 2026.2.1:

| compiler | atomic in the source | SPIR-V |
|---|---|---|
| icpx | `capture: p = x++;` | `AtomicIAdd` |
| icpx | `capture: p = ++x;` | `AtomicIAdd` |
| icpx | `capture: { p = x; x = x + 1; }` | `AtomicIAdd` |
| icpx | `capture: { x = x + 1; p = x; }` | `AtomicIAdd` |
| icpx | `capture: { x += 1; p = x; }` | `AtomicIAdd` |
| icpx | `update: x++;` | `AtomicIAdd` |
| ifx | `capture: p = x; x = x + 1` (form 1) | `AtomicIAdd` |
| ifx | `capture: x = x + 1; p = x` (form 2) | **CAS retry loop** |
| ifx | `capture: x = 1 + x; p = x` | **CAS retry loop** |
| ifx | `update: x = x + 1` | `AtomicIAdd` |

icpx compiles even the C++ block that matches Fortran form 2 to a native
atomic add. So the problem is in how ifx handles update-then-capture, not in
Intel's shared OpenMP offload code. A plain `atomic update`, with nothing
captured, is fast in both compilers.

## Files

- [`repro.f90`](repro.f90): the reproducer, about 190 lines. It has two
  kernels that differ only in the order of the two statements inside
  `atomic capture`. It times both on two bin layouts (`sorted`: neighbouring
  particles share a bin; `scattered`: they don't) and checks that each form
  gives every particle a unique slot within its bin.
- [`check_codegen.sh`](check_codegen.sh): builds `repro.f90`, extracts the
  SPIR-V module from the binary, and reports the atomics in each kernel.
  Exit codes: 0 = reproduced, 1 = not reproduced, 2 = build or parse error.
- [`compare.sh`](compare.sh), [`atomic_capture.cpp`](atomic_capture.cpp),
  [`variants.f90`](variants.f90): the C++ vs Fortran comparison above. Exit
  code 0 = only ifx produces the loop, 1 = some other pattern, 2 = build or
  parse error.
- [`docker.sh`](docker.sh) + [`Dockerfile`](Dockerfile): run any of the
  above in a container (ifx and icpx). The image installs ifx from Intel's apt repo, since
  Docker Hub's `intel/*` images stop at 2025.3. Works on Apple Silicon with
  OrbStack or Docker Desktop.

## Reproduce

Codegen, on any machine with Docker:

```sh
./docker.sh                       # check_codegen.sh with the newest ifx (2026.2)
ONEAPI=2025.1 ./docker.sh         # any release in Intel's apt repo
./docker.sh ./compare.sh          # C++ (icpx) vs Fortran (ifx)
```

Example output (ifx 2026.2.1):

```
ifx (IFX) 2026.2.1 20261118
kernel          AtomicIAdd  AtomicCompareExchange  retry loop   __kmpc calls
scatter_form1            1                      0          no   -
scatter_form2            0                      1         yes   __kmpc_atomic_load
REPRODUCED: form 1 is a native fetch-add, form 2 is a compare-exchange retry loop
```

Timings, on a node with an Intel GPU (for example PVC on Aurora):

```sh
make          # ifx -O2 -fiopenmp -fopenmp-targets=spir64
./repro       # 16M particles, 250k bins, 10 reps; or: ./repro <npart> <nbins> <reps>
```

The program prints the best and mean kernel time for each form and layout,
plus the Form 2 / Form 1 ratio. Without a GPU it falls back to the host,
prints a warning, and its timings mean nothing.

### Results on PVC (Aurora)

Intel Data Center GPU Max 1550, Level Zero driver 1.6.33578+77, ifx 2026.1.0
(20260617), built with `make`, one tile (`ZE_AFFINITY_MASK=0.0`, which is
what one dHybridR rank sees), defaults (16M particles, 250k bins, 10 reps):

```
npart = 16777216   nbins = 250000   reps = 10
omp_get_num_devices() = 1   target region ran on device: T

layout     form                       best [ms]   mean [ms]   check
sorted     1 capture-old-then-update     8.176       8.198   OK
sorted     2 update-then-capture-new   555.878     556.617   OK
sorted     form 2 / form 1 = 68.0x
scattered  1 capture-old-then-update     0.537       0.538   OK
scattered  2 update-then-capture-new     1.533       1.594   OK
scattered  form 2 / form 1 = 2.9x
```

- The sorted ratio, 68x, matches dHybridR (7.76 ms vs 528 ms).
- The ahead-of-time build (`spir64_gen`, `-device pvc`, see the Makefile)
  gives the same times: sorted 8.173 ms vs 555.803 ms (68.0x), scattered
  0.538 ms vs 1.518 ms (2.8x). Neither the driver's JIT compiler nor the
  ahead-of-time compiler turns the loop back into a fetch-add.
- On Aurora, `check_codegen.sh` reports REPRODUCED with ifx 2026.1.0 and
  2025.3.2, and `compare.sh` reports FORTRAN-SPECIFIC with both.

## The SPIR-V (ifx 2026.2.1)

`codegen/<version>/device.spt` has the full module. Here are the relevant
blocks, with comments:

Form 1, `scatter_form1`:

```
7 AtomicIAdd 3 283 281 10 282 31        ; old  = atomic_fetch_add(&counter[b], 1)
5 IAdd 3 284 283 31                     ; slot = old + 1
```

Form 2, `scatter_form2`:

```
2 Label 315                                        ; retry:
8 FunctionCall 191 364 358 123 363 324 10          ;   __kmpc_atomic_load(&counter[b]) -> expected
8 Load 3 367 320 196610 4 365 366                  ;   (via atomic.captured.value.priv)
5 IAdd 3 356 367 31                                ;   desired = expected + 1
9 AtomicCompareExchange 3 370 369 10 282 282 356 367  ; old = cmpxchg(&counter[b], expected, desired)
5 IEqual 211 371 370 367                           ;   ok = (old == expected)
  ...
4 BranchConditional 376 316 315                    ;   if (!ok) goto retry
```

`__kmpc_atomic_load` is a generic routine from the device runtime. It checks
the pointer's address space and switches on the operand size, and Form 2 calls
it on every retry. With the `sorted` layout, a whole 16-wide sub-group
increments the same counter. The hardware fetch-add serves all 16 lanes in one
pass, while the CAS loop lets one lane succeed per round and sends the rest
around again.

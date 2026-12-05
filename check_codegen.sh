#!/usr/bin/env bash
# Show which SPIR-V atomic instruction ifx emits for each `atomic capture`
# form in repro.f90. Needs ifx only, no GPU.
#
#   exit 0  reproduced: form 1 -> AtomicIAdd, form 2 -> AtomicCompareExchange loop
#   exit 1  not reproduced (form 2 no longer gets a compare-exchange loop)
#   exit 2  could not find the kernels' atomics (script needs updating)
#
# Env: FC (default ifx), OUT (output dir, default ./codegen)
set -euo pipefail
trap 'echo "ERROR: build/extract step failed: $BASH_COMMAND"; exit 2' ERR

FC=${FC:-ifx}
src=$(cd "$(dirname "$0")" && pwd)/repro.f90
out=${OUT:-codegen}
tools=$(dirname "$(command -v "$FC")")/compiler   # llvm-spirv & co. ship here

rm -rf "$out" && mkdir -p "$out" && cd "$out"
"$FC" --version | head -n1
"$FC" -O2 -fiopenmp -fopenmp-targets=spir64 -o repro "$src"

# The device code is a SPIR-V module inside an ELF image inside the fat binary.
"$tools/clang-offload-extract" --output=image repro >/dev/null
sec=$(readelf -SW image.0 | grep -o '__openmp_offload_spirv_[0-9]*' | head -n1)
"$tools/llvm-objcopy" --dump-section="$sec=device.spv" image.0 image.rest
"$tools/llvm-spirv" -to-text device.spv -o device.spt

# Per scatter kernel: count atomics, note __kmpc calls, and check whether a
# compare-exchange is followed by a branch back to an earlier label (a retry loop).
trap - ERR
awk '
# Function names come from OpName (debug names) or, for kernels, OpEntryPoint;
# ifx 2026.x no longer emits OpName for kernels.
$2 == "Name"       { n = $0; sub(/^[^"]*"/, "", n); sub(/".*$/, "", n); name[$3] = n }
$2 == "EntryPoint" { n = $0; sub(/^[^"]*"/, "", n); sub(/".*$/, "", n); name[$4] = n }
$2 == "Function"    { fn = name[$4]; split("", seen); after_cas = 0 }
$2 == "FunctionEnd" { fn = "" }
fn ~ /scatter_form[12]/ {
    k = (fn ~ /scatter_form1/) ? 1 : 2
    if ($2 == "Label")                 seen[$3] = 1
    if ($2 == "AtomicIAdd")            iadd[k]++
    if ($2 == "AtomicCompareExchange") { cas[k]++; after_cas = 1 }
    if ($2 == "BranchConditional" && after_cas) {
        if (($4 in seen) || ($5 in seen)) loop[k] = 1
        after_cas = 0
    }
    if ($2 == "FunctionCall" && name[$5] ~ /^__kmpc_/) call[k] = call[k] " " name[$5]
}
END {
    printf "%-14s %11s %22s %11s   %s\n", "kernel", "AtomicIAdd", "AtomicCompareExchange", "retry loop", "__kmpc calls"
    for (k = 1; k <= 2; k++)
        printf "%-14s %11d %22d %11s   %s\n", "scatter_form" k, iadd[k], cas[k],
               (loop[k] ? "yes" : "no"), (call[k] == "" ? "-" : substr(call[k], 2))
    if (iadd[1] + cas[1] == 0 || iadd[2] + cas[2] == 0) {
        print "ERROR: no atomics found in a scatter kernel; the SPIR-V layout changed, fix this script"
        exit 2
    }
    if (iadd[1] >= 1 && cas[1] == 0 && cas[2] >= 1 && loop[2]) {
        print "REPRODUCED: form 1 is a native fetch-add, form 2 is a compare-exchange retry loop"
        exit 0
    }
    print "NOT REPRODUCED: form 2 no longer lowers to a compare-exchange retry loop"
    exit 1
}' device.spt

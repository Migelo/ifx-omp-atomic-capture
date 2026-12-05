#!/usr/bin/env bash
# Is it Fortran-specific? Build the same fetch-and-increment in C++ (icpx,
# atomic_capture.cpp) and Fortran (ifx, variants.f90), all spellings, and show
# which SPIR-V atomic each kernel gets. Needs ifx and icpx only, no GPU.
#
#   exit 0  Fortran-specific: every C++ kernel gets AtomicIAdd, ifx gives
#           the Fortran update-then-capture form a compare-exchange loop
#   exit 1  some other pattern (read the tables)
#   exit 2  build/extract failed or no atomics found (script needs updating)
#
# Env: OUT (output dir, default ./codegen)
set -euo pipefail
shopt -s inherit_errexit   # let failures inside $(atoms ...) stop the script
trap 'echo "ERROR: build/extract step failed: $BASH_COMMAND"; exit 2' ERR
here=$(cd "$(dirname "$0")" && pwd)
out=${OUT:-codegen}

# atoms <compiler> <source> <dir>: build for spir64, extract the SPIR-V, and
# print one line per *scatter* kernel: name AtomicIAdd CmpXchg loop calls
atoms() {
    local cc=$1 src=$2 dir=$3 tools
    tools=$(dirname "$(command -v "$cc")")/compiler
    rm -rf "$dir" && mkdir -p "$dir"
    (
        cd "$dir"
        "$cc" -O2 -fiopenmp -fopenmp-targets=spir64 -o bin "$src" >&2
        "$tools/clang-offload-extract" --output=image bin >/dev/null
        sec=$(readelf -SW image.0 | grep -o '__openmp_offload_spirv_[0-9]*' | head -n1)
        "$tools/llvm-objcopy" --dump-section="$sec=device.spv" image.0 image.rest
        "$tools/llvm-spirv" -to-text device.spv -o device.spt
    )
    awk '
    $2 == "Name"       { n = $0; sub(/^[^"]*"/, "", n); sub(/".*$/, "", n); name[$3] = n }
    $2 == "EntryPoint" { n = $0; sub(/^[^"]*"/, "", n); sub(/".*$/, "", n); name[$4] = n }
    # ifx 2025.x emits two functions per kernel with the same name: list each name once
    $2 == "Function"    { fn = ($4 in name) ? name[$4] : ""; split("", seen); after = 0
                          if (fn ~ /scatter_/ && !(fn in listed)) { listed[fn] = 1; order[++nf] = fn } }
    $2 == "FunctionEnd" { fn = "" }
    fn ~ /scatter_/ {
        if ($2 == "Label") seen[$3] = 1
        if ($2 == "AtomicIAdd") iadd[fn]++
        if ($2 == "AtomicCompareExchange") { cas[fn]++; after = 1 }
        if ($2 == "BranchConditional" && after) { if (($4 in seen) || ($5 in seen)) loop[fn] = 1; after = 0 }
        if ($2 == "FunctionCall" && name[$5] ~ /^__kmpc_atomic/) calls[fn] = calls[fn] "," name[$5]
    }
    END {
        for (i = 1; i <= nf; i++) {
            f = order[i]; k = f; sub(/^.*scatter_/, "", k); sub(/_*l[0-9]+$/, "", k); sub(/_+$/, "", k)
            print k, iadd[f] + 0, cas[f] + 0, (loop[f] ? "yes" : "no"), (calls[f] == "" ? "-" : substr(calls[f], 2))
        }
    }' "$dir/device.spt"
}

icpx --version | head -n1
cxx=$(atoms icpx "$here/atomic_capture.cpp" "$out/cxx")
printf "%-22s %10s %8s %5s  %s\n" kernel AtomicIAdd CmpXchg loop "__kmpc_atomic calls"
printf "%-22s %10s %8s %5s  %s\n" $cxx
echo
ifx --version | head -n1
f90=$(atoms ifx "$here/variants.f90" "$out/f90")
printf "%-22s %10s %8s %5s  %s\n" kernel AtomicIAdd CmpXchg loop "__kmpc_atomic calls"
printf "%-22s %10s %8s %5s  %s\n" $f90
echo
trap - ERR

[ -n "$cxx" ] && [ -n "$f90" ] || { echo "ERROR: no scatter kernels found; the SPIR-V layout changed, fix this script"; exit 2; }
cxx_all_iadd=$(echo "$cxx" | awk '$2 < 1 || $3 > 0 { bad = 1 } END { print bad ? "no" : "yes" }')
f_new_cas=$(echo "$f90" | awk '$1 == "f_new" && $3 > 0 && $4 == "yes" { print "yes"; exit }')
f_old_iadd=$(echo "$f90" | awk '$1 == "f_old" && $2 > 0 && $3 == 0 { print "yes"; exit }')
if [ "$cxx_all_iadd" = yes ] && [ "$f_new_cas" = yes ] && [ "$f_old_iadd" = yes ]; then
    echo "FORTRAN-SPECIFIC: icpx emits AtomicIAdd for every C++ spelling; ifx emits a compare-exchange loop for Fortran update-then-capture"
    exit 0
fi
echo "OTHER: icpx all AtomicIAdd=$cxx_all_iadd, ifx f_new CAS loop=${f_new_cas:-no}, ifx f_old AtomicIAdd=${f_old_iadd:-no}"
exit 1

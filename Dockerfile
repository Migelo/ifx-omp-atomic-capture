# ifx from Intel's apt repo. Docker Hub's intel/* images lag behind
# releases (newest there is 2025.3), apt has every version. The DPC++ runtime
# package is there for libur_loader.so, which libomptarget links against and
# which the Fortran packages of 2026.0 and 2026.1 do not pull in. icpx is
# installed for compare.sh (C++ control).
#   docker build --platform linux/amd64 --build-arg ONEAPI=2026.2 -t ifx:2026.2 .
FROM ubuntu:24.04
ARG ONEAPI=2026.2
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl gnupg gcc libc6-dev binutils make \
 && curl -fsSL https://apt.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB \
      | gpg --dearmor -o /usr/share/keyrings/oneapi.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/oneapi.gpg] https://apt.repos.intel.com/oneapi all main" \
      > /etc/apt/sources.list.d/oneapi.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends intel-oneapi-compiler-fortran-$ONEAPI \
      intel-oneapi-compiler-dpcpp-cpp-runtime-$ONEAPI intel-oneapi-dpcpp-cpp-$ONEAPI \
 && rm -rf /var/lib/apt/lists/*
ENTRYPOINT ["bash", "-c", "source /opt/intel/oneapi/setvars.sh >/dev/null && exec \"$@\"", "--"]
CMD ["ifx", "--version"]

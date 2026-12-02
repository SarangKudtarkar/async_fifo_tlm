#!/bin/bash
# Only needed if SystemC is not installed. Easier on Ubuntu/Debian: sudo apt install libsystemc-dev  (then SYSTEMC_HOME=/usr)
set -e
PREFIX=${1:-$HOME/systemc}
mkdir -p /tmp/sc_build && cd /tmp/sc_build
wget -q https://github.com/accellera-official/systemc/archive/refs/tags/2.3.4.tar.gz -O sc.tgz
tar xf sc.tgz && cd systemc-2.3.4 && mkdir -p build && cd build
cmake .. -DCMAKE_CXX_STANDARD=17 -DCMAKE_INSTALL_PREFIX="$PREFIX" -DBUILD_SHARED_LIBS=ON
make -j"$(nproc)" && make install
echo "Done. Run:  export SYSTEMC_HOME=$PREFIX"

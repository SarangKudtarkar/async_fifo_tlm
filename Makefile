.RECIPEPREFIX = >
SYSTEMC_HOME ?= /usr
CXX ?= g++
CXXFLAGS ?= -std=c++17 -O2 -Wall
INC = -I$(SYSTEMC_HOME)/include
LIBDIRS = -L$(SYSTEMC_HOME)/lib -L$(SYSTEMC_HOME)/lib64 -L$(SYSTEMC_HOME)/lib-linux64
RPATH = -Wl,-rpath,$(SYSTEMC_HOME)/lib -Wl,-rpath,$(SYSTEMC_HOME)/lib64 -Wl,-rpath,$(SYSTEMC_HOME)/lib-linux64
BIN = build/fifo_tlm

all: $(BIN)

$(BIN): src/main.cpp src/fifo_tlm.h
> mkdir -p build results
> $(CXX) $(CXXFLAGS) $(INC) src/main.cpp -o $@ $(LIBDIRS) $(RPATH) -lsystemc

run: $(BIN)
> ./$(BIN) --wr_period_ns 10 --rd_period_ns 25 --pattern burst --burst 8 --gap 24 --depth 8 --words 2000 --trace results/trace.csv

plot: run
> python3 scripts/plot_occ.py results/trace.csv

sweep: $(BIN)
> python3 scripts/sweep.py

clean:
> rm -rf build results/*.csv results/*.png

build/libdpi_tlm.so: dpi/dpi_tlm.cpp src/fifo_core.h
> mkdir -p build
> $(CXX) -std=c++14 -O2 -fPIC -shared -Isrc dpi/dpi_tlm.cpp -o $@

cosim: build/libdpi_tlm.so
> mkdir -p results
> xrun -sv -64bit -top tb_top -sv_lib $(CURDIR)/build/libdpi_tlm rtl/async_fifo.sv tb/tb_top.sv +words=2000 +wr_ns=10 +rd_ns=25 +burst=8 +gap=24

correlate: $(BIN)
> ./$(BIN) --wr_period_ns 10 --rd_period_ns 25 --pattern burst --burst 8 --gap 24 --depth 8 --words 2000 | grep METRICS > results/model_metrics.txt
> python3 scripts/correlate.py results/rtl_metrics.txt results/model_metrics.txt

check: cosim correlate

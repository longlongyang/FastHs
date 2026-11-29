.PHONY: all bootstrap-check test bench update-seed clean

POOL       ?= 4294967296
CLANG      ?= clang
CLANGFLAGS  = -O1 -Wno-override-module -fno-stack-protector -fno-builtin -ffunction-sections -fdata-sections -Wl,--gc-sections -mcmodel=medium -no-pie -DFAST_POOL_SIZE=$(POOL)ULL

SRCS := src/Main.hs $(wildcard src/Fhs/*.hs)
LIBS := $(wildcard lib/*.hs)

all: bin/fhs

bin/fhs0: bootstrap/fhs.ll.gz rt/fastrt.c rt/float.inc
	@mkdir -p bin build
	gzip -dc bootstrap/fhs.ll.gz > build/fhs0.ll
	$(CLANG) $(CLANGFLAGS) build/fhs0.ll rt/fastrt.c -o bin/fhs0

bin/fhs: bin/fhs0 $(SRCS) $(LIBS) rt/fastrt.c rt/float.inc
	@mkdir -p bin build
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs0 -O1 --pool=$(POOL) -isrc src/Main.hs -o bin/fhs

bootstrap-check: bin/fhs
	@mkdir -p build
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs -O1 -S --pool=$(POOL) -isrc src/Main.hs -o build/fhs-stage3.ll
	cmp bin/fhs.ll build/fhs-stage3.ll
	gzip -dc bootstrap/fhs.ll.gz | cmp - bin/fhs.ll
	sha256sum bin/fhs.ll build/fhs-stage3.ll
	@echo "bootstrap fixpoint OK"

test: bin/fhs
	ulimit -s unlimited 2>/dev/null || true; cd tests && FHS=../bin/fhs FASTHS_DIR=.. RT_C=../rt/fastrt.c sh run.sh

bench: bin/fhs
	ulimit -s unlimited 2>/dev/null || true; sh bench/run.sh

update-seed: bin/fhs
	@mkdir -p build bootstrap
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs -O1 -S --pool=$(POOL) -isrc src/Main.hs -o build/fhs-stage3.ll
	cmp bin/fhs.ll build/fhs-stage3.ll
	gzip -9 -n -c bin/fhs.ll > bootstrap/fhs.ll.gz
	sha256sum bin/fhs.ll build/fhs-stage3.ll bootstrap/fhs.ll.gz
	@echo "seed updated and fixpoint verified"

clean:
	rm -rf bin build bench/build

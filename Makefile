.PHONY: all bootstrap-check test bench fmt fmt-check update-seed clean

POOL       ?= 4294967296
CLANG      ?= clang
export CLANG
CLANGFLAGS  = -O1 -Wno-override-module -fno-stack-protector -fno-builtin -ffunction-sections -fdata-sections -DFAST_POOL_SIZE=$(POOL)ULL
ifeq ($(shell uname -s),Darwin)
CLANGFLAGS += -Wl,-dead_strip -Wl,-stack_size,0x10000000
SHA256 = shasum -a 256
else
CLANGFLAGS += -Wl,--gc-sections
ifeq ($(shell uname -m),x86_64)
CLANGFLAGS += -mcmodel=medium -no-pie
endif
SHA256 = sha256sum
endif

SRCS := src/Main.hs $(wildcard src/Fhs/*.hs)
LIBS := $(wildcard lib/*.hs)

all: bin/fhs rt/fastrt.o rt/parallel.o bin/fhsi bin/fhsfmt bin/fhsls

rt/fastrt.o: rt/fastrt.c rt/float.inc rt/list.inc rt/io.inc
	"$(CLANG)" -O2 -fno-stack-protector -fno-builtin -ffunction-sections -fdata-sections -c rt/fastrt.c -o rt/fastrt.o

rt/parallel.o: rt/parallel.c rt/parallel_cpu.inc
	"$(CLANG)" -O2 -pthread -fno-stack-protector -fno-builtin -ffunction-sections -fdata-sections -c $< -o $@

bin/fhsi: bin/fhs rt/fastrt.o src/Fhsi.hs src/Fhs/Util.hs rt/fhsi_term.c
	@mkdir -p bin
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs -O2 -isrc src/Fhsi.hs rt/fhsi_term.c -o bin/fhsi

bin/fhsfmt: bin/fhs rt/fastrt.o src/Fhsfmt.hs src/Fmt/Format.hs src/Fhs/Util.hs rt/fhsfmt_fs.c
	@mkdir -p bin
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs -O2 -isrc src/Fhsfmt.hs rt/fhsfmt_fs.c -o bin/fhsfmt

bin/fhsls: bin/fhs rt/fastrt.o src/Fhsls.hs src/Lsp/Index.hs src/Lsp/Server.hs src/Fmt/Format.hs src/Fhs/Util.hs rt/fhsls_io.c rt/fhsfmt_fs.c
	@mkdir -p bin
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs -O2 -isrc src/Fhsls.hs rt/fhsls_io.c rt/fhsfmt_fs.c -o bin/fhsls

bin/fhs0: bootstrap/fhs.ll.gz rt/fastrt.c rt/fhs_winenv.c rt/float.inc rt/list.inc rt/io.inc
	@mkdir -p bin build
	gzip -dc bootstrap/fhs.ll.gz > build/fhs0.ll
	"$(CLANG)" $(CLANGFLAGS) build/fhs0.ll rt/fastrt.c rt/fhs_winenv.c -o bin/fhs0

bin/fhs: bin/fhs0 $(SRCS) $(LIBS) rt/fastrt.c rt/fhs_winenv.c rt/float.inc rt/list.inc rt/io.inc rt/list.ll
	@mkdir -p bin build
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs0 -O1 --pool=$(POOL) -isrc src/Main.hs rt/fhs_winenv.c -o bin/fhs

bootstrap-check: bin/fhs
	@mkdir -p build
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs -O1 -S --pool=$(POOL) -isrc src/Main.hs -o build/fhs-stage3.ll
	cmp bin/fhs.ll build/fhs-stage3.ll
	gzip -dc bootstrap/fhs.ll.gz | cmp - bin/fhs.ll
	$(SHA256) bin/fhs.ll build/fhs-stage3.ll
	@echo "bootstrap fixpoint OK"

test: bin/fhs rt/fastrt.o rt/parallel.o bin/fhsi bin/fhsfmt bin/fhsls
	ulimit -s unlimited 2>/dev/null || true; cd tests && FHS=../bin/fhs FASTHS_DIR=.. RT_C=../rt/fastrt.c sh run.sh

fmt: bin/fhsfmt
	./bin/fhsfmt

fmt-check: bin/fhsfmt
	./bin/fhsfmt --check

bench: bin/fhs rt/fastrt.o
	python3 bench/run.py

update-seed: bin/fhs
	@mkdir -p build bootstrap
	ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs -O1 -S --pool=$(POOL) -isrc src/Main.hs -o build/fhs-stage3.ll
	cmp bin/fhs.ll build/fhs-stage3.ll
	gzip -9 -n -c bin/fhs.ll > bootstrap/fhs.ll.gz
	$(SHA256) bin/fhs.ll build/fhs-stage3.ll bootstrap/fhs.ll.gz
	@echo "seed updated and fixpoint verified"

clean:
	rm -rf bin build bench/build rt/fastrt.o rt/parallel.o

include rt/kuda/kuda.mk

# Each invocation uses a fresh evidence directory. A partial job cannot certify a release.
QA_OUT ?= build/qa-$(shell date -u +%Y%m%dT%H%M%SZ)
QA_PARTS ?= build/parts
QA_SEED ?= 419
.PHONY: qa-pr qa-nightly qa-native qa-release qa-release-linux qa-soak qa-shard qa-accept
qa-pr qa-nightly qa-native qa-soak:
	python3 qa/gate.py $(patsubst qa-%,%,$@) --seed $(QA_SEED) --out "$(QA_OUT)"

qa-release-linux:
	python3 qa/gate.py release --out "$(QA_PARTS)/release"

qa-release: qa-release-linux
	python3 qa/accept.py --parts "$(QA_PARTS)" --out "$(QA_OUT)/acceptance.json"

qa-shard:
	python3 qa/gate.py shard --index "$(SHARD)" --out "$(QA_OUT)"

qa-accept:
	python3 qa/accept.py --parts "$(QA_PARTS)" --out "$(QA_OUT)/acceptance.json"

# Optional Linux/WSL library. No GPU or CUDA toolkit needed at build time.
KU := rt/kuda
KU_BUILD := build/kuda
KU_FLAGS := -O3 -ffunction-sections -fdata-sections -I$(KU)/upstream/include -I$(KU)/upstream/src -I$(KU_BUILD)
KU_SRC := $(wildcard $(KU)/upstream/src/*.c) $(wildcard $(KU)/*.c)
KU_OBJ := $(patsubst $(KU)/%.c,$(KU_BUILD)/%.o,$(KU_SRC)) $(KU_BUILD)/ptx.o
KU_KERNELS := $(KU)/kernels.cu $(KU)/train.cu $(wildcard $(KU)/upstream/ops/*.cu)

.PHONY: kuda
kuda: build/libkuda.a

build/libkuda.a: $(KU_OBJ) rt/parallel.o
	$(AR) rcs $@ $^

$(KU_BUILD)/%.o: $(KU)/%.c
	@mkdir -p $(@D)
	"$(CLANG)" $(KU_FLAGS) -MMD -MP -c $< -o $@

$(KU_BUILD)/ptx.o: $(KU)/ptx.S $(KU_BUILD)/kernels.ptx
	"$(CLANG)" -c $< -o $@

$(KU_BUILD)/kernels.ptx: $(KU_KERNELS) $(KU)/device.h
	@mkdir -p $(@D)
	"$(CLANG)" -O3 -nocudainc -nocudalib --cuda-device-only --cuda-gpu-arch=sm_70 -S $< -o $@

$(KU_BUILD)/sim.o: $(KU_BUILD)/descriptors.inc
$(KU_BUILD)/descriptors.inc: $(KU_KERNELS) $(KU)/descriptors.py $(KU)/upstream/src/kuda_sim_shim.h
	@mkdir -p $(@D)
	"$(CLANG)" $(KU_FLAGS) -DKUDA_SIM -DKUDA_DESCRIPTORS -E -P -x c $< -o $@.i
	python3 $(KU)/descriptors.py < $@.i > $@.tmp
	mv $@.tmp $@

-include $(KU_OBJ:.o=.d)

KU_HS := lib/Control/KUDA.hs lib/AI/LLM.hs lib/AI/Qwen.hs
.PHONY: kuda-examples bench-kuda
kuda-examples: build/tiny build/qwen-lora
bench-kuda: build/kuda-bench
	python3 bench/kuda.py

build/tiny: examples/llm/TinyGPT.hs
build/qwen-lora: examples/llm/QwenLoRA.hs
build/kuda-bench: bench/fasths/kuda.hs
build/kuda-test: tests/kuda.hs
build/tiny build/qwen-lora build/kuda-bench build/kuda-test: bin/fhs rt/fastrt.o build/libkuda.a $(KU_HS)
	FASTHS_DIR=. bin/fhs -O2 $(filter-out $(KU_HS),$(filter %.hs,$^)) -o $@

build/kuda-driver: tests/kuda_driver.c build/libkuda.a
	"$(CLANG)" -O2 -I$(KU)/upstream/include $^ -ldl -lm -o $@

.PHONY: test-kuda test-kuda-gpu
test-kuda test-kuda-gpu: build/kuda-test build/kuda-driver kuda-examples
	python3 tests/kuda.py $(if $(filter test-kuda-gpu,$@),cuda,cpu)
	FASTHS_KUDA=$(if $(filter test-kuda-gpu,$@),cuda,cpu) build/tiny

# Uses already downloaded weights. Never fetch a multi-GB model from ordinary CI.
QWEN_DIR ?= build/qwen
QWEN_PYTHON ?= python3
QWEN_WEIGHTS = $(QWEN_DIR)/model.safetensors-00001-of-00001.safetensors
.PHONY: test-qwen
test-qwen: build/qwen-lora
	"$(QWEN_PYTHON)" examples/llm/prepare_qwen.py "$(QWEN_DIR)" build/qwen.bin
	FASTHS_KUDA=cuda build/qwen-lora "$(QWEN_WEIGHTS)" build/qwen.bin build/qwen.fhk
	FASTHS_KUDA=cuda build/qwen-lora --eval "$(QWEN_WEIGHTS)" build/qwen.bin build/qwen.fhk

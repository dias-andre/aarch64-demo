ASM_SOURCES=$(shell find src -name "*.s")
ZIG_SOURCES=$(shell find src -name "*.zig")
EXE=zig-out/bin/boot.elf

all: $(BUILD_DIR) $(EXE)

$(EXE): $(ZIG_SOURCES) $(ASM_SOURCES)
	@echo "Compiling with Zig Build System..."
	zig build
	ls -l $(EXE)

run: $(EXE)
	@echo "UART output: "
	qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel $(EXE) -nographic

debug: $(EXE)
	qemu-system-aarch64 -M virt -cpu cortex-a57 -nographic \
		-kernel $(EXE) -s -S

clean:
	rm -rf zig-out .zig-cache

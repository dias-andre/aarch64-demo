ASM_SOURCES=$(shell find src -name "*.S")
ZIG_SOURCES=$(shell find src -name "*.zig")
ELF=zig-out/bin/boot.elf
BIN=zig-out/bin/boot.bin

all: $(BUILD_DIR) $(BIN)

$(ELF): $(BIN)

$(BIN): $(ZIG_SOURCES) $(ASM_SOURCES) linker.ld build.zig
	@echo "Compiling with Zig Build System..."
	zig build
	ls -l $(BIN)

run: $(BIN)
	@echo "UART output: "
	qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel $(BIN) -nographic

int: $(BIN)
	qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel $(BIN) -nographic -d int

qemu.dts:
	@echo "Use 'cat qemu.dts' to read the Device Tree String"
	qemu-system-aarch64 -M virt -cpu cortex-a57 -nographic -machine dumpdtb=qemu.dtb
	dtc -I dtb -O dts -o qemu.dts qemu.dtb
	rm qemu.dtb

debug: $(ELF)
	@echo "Use 'gdb $(ELF)'"
	qemu-system-aarch64 -M virt -cpu cortex-a57 -nographic \
		-kernel $(BIN) -s -S

clean:
	rm -rf zig-out .zig-cache

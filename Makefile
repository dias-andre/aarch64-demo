ASM_SOURCES=$(shell find src -name "*.S")
ZIG_SOURCES=$(shell find src -name "*.zig")
ELF=zig-out/bin/boot.elf
BIN=zig-out/bin/boot.bin
DISK=disk.img
CLEAN_TARGET=zig-out .zig-cache $(DISK) qemu.dts

QEMU_CMD = qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel $(BIN) -nographic \
		-drive file=$(DISK),format=raw,if=none,id=disk \
		-device virtio-blk-device,drive=disk

all: $(BUILD_DIR) $(BIN)

$(ELF): $(BIN)

$(BIN): $(ZIG_SOURCES) $(ASM_SOURCES) linker.ld build.zig
	@echo "Compiling with Zig Build System..."
	zig build
	ls -l $(BIN)

$(DISK):
	dd if=/dev/zero of=$(DISK) bs=1048576 count=100

qemu.dts:
	@echo "Use 'cat qemu.dts' to read the Device Tree String"
	qemu-system-aarch64 -M virt -cpu cortex-a57 -nographic -machine dumpdtb=qemu.dtb
	dtc -I dtb -O dts -o qemu.dts qemu.dtb
	rm qemu.dtb

run: $(BIN) $(DISK)
	@echo "UART output: "
	$(QEMU_CMD)

int: $(BIN) $(DISK)
	$(QEMU_CMD) -d int

debug: $(DISK)
	@echo "Use 'gdb $(ELF)'"
	rm -rf zig-out
	zig build -Doptimize=Debug
	$(QEMU_CMD) -s -S

clean:
	rm -rf $(CLEAN_TARGET)

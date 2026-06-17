ASM_SOURCES=$(shell find src -name "*.S")
ZIG_SOURCES=$(shell find src -name "*.zig")
ELF=zig-out/bin/boot.elf
BIN=zig-out/bin/boot.bin
DISK=disk.img
CLEAN_TARGET=zig-out .zig-cache $(DISK) qemu.dts

QEMU_CMD = qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel $(BIN) -nographic \
		-drive file=$(DISK),format=raw,if=none,id=disk \
		-device virtio-blk-device,drive=disk -global virtio-mmio.force-legacy=false

all: $(DISK) $(BIN)

$(ELF): $(BIN)

$(BIN): $(ZIG_SOURCES) $(ASM_SOURCES) linker.ld build.zig
	@echo "Compiling with Zig Build System..."
	zig build
	ls -lh $(BIN)

$(DISK): $(BIN)
	@echo "Creating disk file with 100Mb..."
	dd if=/dev/zero of=$(DISK) bs=1M count=100
	@echo "Formatting to ext2..."
	mke2fs -E revision=0 -d ./disk-model -F $(DISK)
	@echo "Inserting bootloader binary..."
	debugfs -w -R "write ./$(BIN) /boot/starter" $(DISK)

qemu.dts: $(DISK)
	@echo "Use 'cat qemu.dts' to read the Device Tree String"
	$(QEMU_CMD) -machine dumpdtb=qemu.dtb
	dtc -I dtb -O dts -o qemu.dts qemu.dtb
	rm qemu.dtb

run: $(DISK) $(BIN)
	@echo "UART output: "
	$(QEMU_CMD)

release:
	@echo "Compiling bootloader to release version..."
	zig build -Doptimize=ReleaseSmall
	ls -lh $(BIN)

int: $(BIN) $(DISK)
	$(QEMU_CMD) -d int

debug: $(DISK)
	@echo "Use 'gdb $(ELF)'"
	rm -rf zig-out
	zig build -Doptimize=Debug
	$(QEMU_CMD) -s -S

clean:
	rm -rf $(CLEAN_TARGET)

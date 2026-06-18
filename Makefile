BUILD_DIR = build
BOOTLOADER = $(BUILD_DIR)/bootloader
KERNEL_ELF = $(BUILD_DIR)/kernel.elf
KERNEL_SRCS = $(shell find kernel/src -type f \( -name "*.zig" -o -name "*.S" \))
BOOTLOADER_SRCS = $(shell find bootloader/src -type f \( -name "*.zig" -o -name "*.S" \))
DISK = filesystem.img
QEMU_CMD = qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel $(BOOTLOADER) -nographic \
		-drive file=$(DISK),format=raw,if=none,id=disk \
		-device virtio-blk-device,drive=disk -global virtio-mmio.force-legacy=false

CLEAN_TARGET = $(BUILD_DIR) $(DISK)

all: $(DISK) $(KERNEL_ELF) $(BOOTLOADER)

reset_fs_model:
	rm -rf filesystem-model/boot/*

$(BUILD_DIR):
	mkdir -p build

$(BOOTLOADER): $(BUILD_DIR) $(BOOTLOADER_SRCS)
	@echo "Building bootloader"
	cd bootloader && zig build -Doptimize=ReleaseSafe
	cp bootloader/zig-out/bin/boot.bin $(BOOTLOADER)
	ls -lh $(BOOTLOADER)

$(KERNEL_ELF): $(BUILD_DIR) $(KERNEL_SRCS)
	@echo "Building kernel"
	cd kernel && zig build
	cp kernel/zig-out/bin/kernel.elf $(KERNEL_ELF)
	ls -lh $(KERNEL_ELF)

$(DISK): $(KERNEL_ELF)
	@echo "Creating disk with 100MB"
	if [ -f "$(DISK)" ]; then rm $(DISK); fi
	dd if=/dev/zero of=$(DISK) bs=1M count=100
	@echo "Formatting to ext2..."
	mke2fs -E revision=0 -d filesystem-model -F $(DISK)
	@echo "Inserting kernel binary"
	debugfs -w -R "write ./$(KERNEL_ELF) /boot/kernel" $(DISK)

run: $(DISK) $(BOOTLOADER) $(KERNEL_ELF)
	$(QEMU_CMD)

int:
	$(QEMU_CMD) -d int,mmu

clean: reset_fs_model
	rm -rf $(CLEAN_TARGET)
	rm -rf bootloader/zig-out
	rm -rf kernel/zig-out

BUILD_DIR = build
BOOTLOADER = $(BUILD_DIR)/bootloader
KERNEL_ELF = $(BUILD_DIR)/kernel.elf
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

$(BOOTLOADER): $(BUILD_DIR)
	@echo "Building bootloader"
	cd bootloader && zig build -Doptimize=ReleaseSafe
	cp bootloader/zig-out/bin/boot.bin $(BOOTLOADER)

$(KERNEL_ELF): $(BUILD_DIR)
	@echo "Building kernel"
	cd kernel && zig build
	cp kernel/zig-out/bin/kernel.elf $(KERNEL_ELF)

$(DISK): reset_fs_model $(BOOTLOADER) $(KERNEL_ELF)
	@echo "Creating disk with 100MB"
	dd if=/dev/zero of=$(DISK) bs=1M count=100
	cp $(KERNEL_ELF) filesystem-model/boot/kernel
	cp $(BOOTLOADER) filesystem-model/boot/starter
	@echo "Formatting to ext2..."
	mke2fs -E revision=0 -d filesystem-model -F $(DISK)

run: $(DISK) $(BOOTLOADER) $(KERNEL_ELF)
	$(QEMU_CMD)

clean: reset_fs_model
	rm -rf CLEAN_TARGET

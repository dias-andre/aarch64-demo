CC=clang --target=freestanding-aarch64-elf
LD=ld.lld
LINKER_OPTIONS=-m aarch64elf -nostdlib
OBJCOPY=llvm-objcopy
BUILD_DIR=build
ASM_SOURCES=$(shell find src -name ".s")

OBJFILE=$(BUILD_DIR)/start.o
ELF=$(BUILD_DIR)/start.elf
BINARYFILE=$(BUILD_DIR)/boot.bin

.PHONY: all

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

$(OBJFILE): $(BUILD_DIR) $(ASM_SOURCES)
	@mkdir -p $(BUILD_DIR)
	$(CC) -c src/start.S -o $(OBJFILE)

$(ELF): $(OBJFILE)
	$(LD) $(LINKER_OPTIONS) -T linker.ld $(OBJFILE) -o $(ELF)

$(BINARYFILE): $(ELF)
	$(OBJCOPY) -O binary $(ELF) $(BINARYFILE)

all: $(BUILD_DIR) $(BINARYFILE)

run: $(ELF)
	qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel $(ELF) -nographic

run-bin: $(BINARYFILE)
	qemu-system-aarch64 -M virt -cpu cortex-a57 -nographic \
		-device loader,file=$(BINARYFILE),addr=0x40000000,cpu-num=0

debug: $(BINARYFILE)
	qemu-system-aarch64 -M virt -cpu cortex-a57 -nographic \
		-kernel $(BINARYFILE) -s -S

clean:
	rm -r $(BUILD_DIR)

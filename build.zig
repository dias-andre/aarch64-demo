const std = @import("std");

pub fn build(b: *std.Build) void {
    const opt_selected = b.option(std.builtin.OptimizeMode, "optimize", "Select Debug or ReleaseSafe") orelse .ReleaseSafe;
    var maintarget_query = std.Target.Query{
        .cpu_arch = .aarch64,
        .os_tag = .freestanding,
    };
    const arch_features = std.Target.aarch64.Feature;

    maintarget_query.cpu_features_add.addFeature(@intFromEnum(arch_features.strict_align));
    maintarget_query.cpu_features_sub.addFeature(@intFromEnum(arch_features.fp_armv8));
    maintarget_query.cpu_features_sub.addFeature(@intFromEnum(arch_features.crypto));
    maintarget_query.cpu_features_sub.addFeature(@intFromEnum(arch_features.neon));

    const mainmodule = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = b.resolveTargetQuery(maintarget_query),
        .optimize = opt_selected,
    });
    mainmodule.addAssemblyFile(b.path("src/start.S"));
    mainmodule.addAssemblyFile(b.path("src/exceptions.S"));
    mainmodule.pic = false;
    mainmodule.stack_check = false;
    mainmodule.stack_protector = false;

    const main_elf = b.addExecutable(.{ .name = "boot.elf", .root_module = mainmodule });
    main_elf.setLinkerScript(b.path("linker.ld"));
    main_elf.pie = false;

    const bin = main_elf.addObjCopy(.{ .format = .bin });
    const instalL_bin = b.addInstallFile(bin.getOutput(), "bin/boot.bin");
    b.getInstallStep().dependOn(&instalL_bin.step);
    b.installArtifact(main_elf);
}

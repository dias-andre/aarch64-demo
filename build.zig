const std = @import("std");

pub fn build(b: *std.Build) void {
    const maintarget_query = std.Target.Query{
        .cpu_arch = .aarch64,
        .os_tag = .freestanding,
    };

    const mainmodule = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = b.resolveTargetQuery(maintarget_query),
        .optimize = std.builtin.OptimizeMode.ReleaseSafe,
    });
    mainmodule.pic = false;
    mainmodule.stack_check = false;
    mainmodule.stack_protector = false;
    mainmodule.addAssemblyFile(b.path("src/start.S"));

    const main_elf = b.addExecutable(.{ .name = "boot.elf", .root_module = mainmodule });
    main_elf.setLinkerScript(b.path("linker.ld"));
    main_elf.pie = false;
    b.installArtifact(main_elf);
}

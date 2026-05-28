const std = @import("std");
const c = @import("c");

fn shm_create(key: c_int, size: usize) !c_int {
    const result = c.shmget(key, size, c.SHM_R | c.SHM_W | c.IPC_CREAT);
    return switch (std.c.errno(result)) {
        .SUCCESS => result,
        else => error.CreateShm,
    };
}

fn shm_attach(id: c_int) !*anyopaque {
    return c.shmat(id, null, 0).?;
}

fn shm_detach(addr: *anyopaque) !void {
    return switch (std.c.errno(c.shmdt(addr))) {
        .SUCCESS => {},
        else => error.DetachShm,
    };
}

fn shm_destroy(id: c_int) !void {
    return switch (std.c.errno(c.shmctl(id, c.IPC_RMID, null))) {
        .SUCCESS => {},
        else => error.DestroyShm,
    };
}

fn shm_info(id: c_int) !c.shmid_ds {
    var result: c.shmid_ds = undefined;
    return switch (std.c.errno(c.shmctl(id, c.IPC_STAT, &result))) {
        .SUCCESS => result,
        else => error.InfoShm,
    };
}

fn ftruncate(fd: i32, length: i64) !void {
    return switch (std.c.errno(std.os.linux.ftruncate(fd, length))) {
        .SUCCESS => {},
        else => error.FtruncateError,
    };
}

const ShmSysV = struct {
    id: c_int,
    ptr: *anyopaque,
    data: []u8,
    own: bool,

    pub fn create(size: usize) !@This() {
        const mem_id = try shm_create(c.IPC_PRIVATE, size);
        const ptr = try shm_attach(mem_id);
        var mem: [*]u8 = @ptrCast(ptr);
        return .{
            .id = mem_id,
            .ptr = ptr,
            .data = mem[0..size],
            .own = true,
        };
    }

    pub fn attach(mem_id: c_int) !@This() {
        const ptr = try shm_attach(mem_id);
        const info = try shm_info(mem_id);
        var mem: [*]u8 = @ptrCast(ptr);
        return .{
            .id = mem_id,
            .ptr = ptr,
            .data = mem[0..info.shm_segsz],
            .own = false,
        };
    }

    pub fn deinit(self: *@This()) !void {
        try shm_detach(self.ptr);
        if (self.own) {
            try shm_destroy(self.id);
        }
    }
};

const ShmFd = struct {
    fd: std.posix.fd_t,
    data: []u8,

    pub fn create(name: []const u8, length: usize) !@This() {
        const fd = try std.posix.memfd_create(name, 0);
        try ftruncate(fd, @intCast(length));
        return try attach(fd, length);
    }

    pub fn attach(fd: std.posix.fd_t, length: usize) !@This() {
        const ptr = try std.posix.mmap(
            null,
            length,
            .{ .READ = true, .WRITE = true },
            .{ .TYPE = .SHARED },
            fd,
            0,
        );
        return .{ .fd = fd, .data = ptr };
    }

    pub fn deinit(self: *@This()) void {
        std.posix.munmap(@alignCast(self.data));
        _ = std.os.linux.close(self.fd);
    }
};

pub fn main(init: std.process.Init) !void {
    const size = 640 * 480 * 4;
    const mem_id = c.shmget(c.IPC_PRIVATE, size, c.IPC_CREAT | c.SHM_R | c.SHM_W);
    defer _ = c.shmctl(mem_id, c.IPC_RMID, null);
    const opt_opaque_ptr = c.shmat(mem_id, null, 0);

    if (opt_opaque_ptr) |opaque_ptr| {
        var mem: [*]u8 = @ptrCast(opaque_ptr);
        var data = mem[0..size];
        data[0] = 'b';
    }

    const fd = try std.posix.memfd_create("bla", 0);
    _ = std.os.linux.ftruncate(fd, size);
    const ptr = try std.posix.mmap(
        null,
        size,
        .{ .READ = true, .WRITE = true },
        .{ .TYPE = .SHARED },
        fd,
        0,
    );
    ptr[0] = 'T';
    std.debug.print("shm size={}\n", .{ptr.len});

    var shm_sysv = try ShmSysV.create(size);
    defer shm_sysv.deinit() catch {};
    std.debug.print("shm size={}\n", .{shm_sysv.data.len});
    shm_sysv.data[0] = 'H';

    var shm_attach_sysv = try ShmSysV.attach(shm_sysv.id);
    defer shm_attach_sysv.deinit() catch {};
    std.debug.assert(shm_attach_sysv.data[0] == 'H');

    var shm_fd = try ShmFd.create("bla", size);
    defer shm_fd.deinit();
    shm_fd.data[0] = 'w';
    var shm_fd2 = try ShmFd.attach(shm_fd.fd, size);
    defer shm_fd2.deinit();
    std.debug.assert(shm_fd2.data[0] == 'w');

    try init.io.sleep(.fromSeconds(1), .real);
}

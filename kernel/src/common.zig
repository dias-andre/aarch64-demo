pub const Atomic = struct {
    pub const Spinlock = struct {
        locked: u32 align(4) = 0,

        pub fn acquire(self: *Spinlock) void {
            while (@cmpxchgWeak(u32, &self.locked, 0, 1, .acquire, .monotonic) != null) {
                asm volatile ("wfi");
            }
        }

        pub fn release(self: *Spinlock) void {
            @atomicStore(u32, &self.locked, 0, .release);
        }
    };
};

pub fn LinkedList(comptime T: type) type {
    return struct {
        pub const LinkedNode = struct {
            data: T,
            next: ?*LinkedNode = null,
            prev: ?*LinkedNode = null,
        };

        head: ?*LinkedNode = null,
        tail: ?*LinkedNode = null,

        const Self = @This();

        pub fn init() Self {
            return Self{};
        }

        fn append(self: *Self, node: *LinkedNode) void {
            node.next = null;
            node.prev = self.tail;
            if (self.tail) |tail| {
                tail.next = node;
            } else {
                self.head = node;
            }
            self.tail = node;
        }

        fn remove(self: *Self, node: *LinkedNode) void {
            if (node.prev) |prev| {
                prev.next = node.next;
            } else {
                self.head = node.next;
            }

            if (node.next) |next| {
                next.prev = node.prev;
            } else {
                self.tail = node.prev;
            }

            node.next = null;
            node.prev = null;
        }

        const Iterator = struct {
            current_node: ?*LinkedNode,

            pub fn next(it: *Iterator) ?*LinkedNode {
                if (it.current_node) |node| {
                    it.current_node = node.next;
                    return node;
                }
                return null;
            }
        };

        pub fn iterator(self: *Self) Iterator {
            return .{
                .current_node = self.head,
            };
        }

        pub fn pop_first(self: *Self) ?*LinkedNode {
            const head_node = self.head orelse return null;
            self.head = head_node.next;
            return head_node;
        }
    };
}

pub const IntrusiveNode = struct {
    next: ?*IntrusiveNode = null,
    prev: ?*IntrusiveNode = null,
};

pub fn IntrusiveList(comptime T: type, comptime field_name: []const u8) type {
    return struct {
        head: ?*IntrusiveNode = null,
        tail: ?*IntrusiveNode = null,

        const Self = @This();

        inline fn getParent(node: *IntrusiveNode) *T {
            return @fieldParentPtr(field_name, node);
        }

        pub fn append(self: *Self, item: *T) void {
            const node = &@field(item, field_name);
            node.next = null;
            node.prev = self.tail;

            if (self.tail) |t| {
                t.next = node;
            } else {
                self.head = node;
            }

            self.tail = node;
        }

        pub fn remove(self: *Self, item: *T) void {
            const node = &@field(item, field_name);
            if (node.prev) |prev| {
                prev.next = node.next;
            } else {
                self.head = node.next;
            }

            if (node.next) |next| {
                next.prev = node.prev;
            } else {
                self.tail = node.prev;
            }

            node.next = null;
            node.prev = null;
        }

        pub fn pop_first(self: *Self) ?*T {
            const head_node = self.head orelse return null;
            const item = getParent(head_node);
            self.remove(item);
            return item;
        }

        pub const Iterator = struct {
            current: ?*IntrusiveNode,

            pub fn next(it: *Iterator) ?*T {
                if (it.current) |node| {
                    it.current = node.next;
                    return getParent(node);
                }
                return null;
            }
        };

        pub fn iterator(self: *Self) Iterator {
            return Iterator{ .current = self.head };
        }
    };
}

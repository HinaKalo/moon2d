//! Background jobs: work that must not stall a frame (HTTP requests, decoding) runs on worker
//! threads, and the results come back to the main thread, which hands them to Lua at the start of
//! the next tick, in request order. Lua never sees a result in the middle of a tick.
//!
//! On the web there are no threads: a job either runs inline when submitted, or is started by
//! JavaScript and finished through `complete` (fetch). In deterministic runs (--record, --replay,
//! --frames, headless) jobs also run inline, so every result is delivered at the tick after its
//! request, the same on every run; a replay feeds recorded results instead of doing the work
//! (see the http module).
//!
//! Server room VMs run on their own threads and submit jobs too: every job remembers the VM that
//! made it (`vm_id`, 0 = the main VM) and is delivered only to that VM's `deliver`.
const std = @import("std");
const engine = @import("engine.zig");
const c = @import("../lua/c.zig");

pub const Job = struct {
    /// Runs on a worker thread. Must not touch Lua or other main-thread state. Null for jobs that
    /// are completed from elsewhere (`complete`).
    work: ?*const fn (*Job) void,
    /// Runs on the main thread: hand the result to Lua (`l`), then free the job. `l` is null when
    /// the VM that submitted the job is gone (hot reload, shutdown): just free it.
    deliver: *const fn (*Job, ?*c.State) anyerror!void,
    /// Per-VM sequence number assigned by `submit` (deterministic: requests are made by game code).
    seq: u64 = 0,
    gen: u32 = 0,
    /// the VM that submitted it (0 = main VM, else a room id)
    owner: u32 = 0,
    /// runs even when it is still queued at shutdown (save writes)
    must_finish: bool = false,
    next: ?*Job = null,
};

/// The VM running on this thread: 0 for the main VM, the room id on room threads (set by app.zig).
pub threadlocal var vm_id: u32 = 0;

const max_workers = 4;

/// Run work inline instead of on workers (deterministic runs; set by app.run).
pub var synchronous = false;

var mutex: std.Io.Mutex = .init;
var cond: std.Io.Condition = .init;
var queue_head: ?*Job = null;
var queue_tail: ?*Job = null;
var done_head: ?*Job = null;
var done_tail: ?*Job = null;
var workers: [max_workers]?std.Thread = @splat(null);
var worker_count: usize = 0;
var stopping = false;
/// jobs submitted and not delivered, per VM
var in_flight: std.AutoHashMapUnmanaged(u32, usize) = .empty;
/// room VMs that ended: their results are freed instead of delivered
var dead_vms: std.AutoHashMapUnmanaged(u32, void) = .empty;

/// Incremented when the main Lua VM is replaced; results for an older VM are dropped.
var generation: u32 = 0;
threadlocal var next_seq: u64 = 0;

fn addInFlight(owner: u32, d: isize) void {
    const gop = in_flight.getOrPut(engine.gpa, owner) catch return;
    if (!gop.found_existing) gop.value_ptr.* = 0;
    gop.value_ptr.* = @intCast(@max(0, @as(isize, @intCast(gop.value_ptr.*)) + d));
}

fn push(head: *?*Job, tail: *?*Job, job: *Job) void {
    job.next = null;
    if (tail.*) |t| t.next = job else head.* = job;
    tail.* = job;
}

/// The next sequence number (the id a request gets before it is submitted).
pub fn peekSeq() u64 {
    return next_seq;
}

/// Queue a job. Returns its sequence number.
pub fn submit(job: *Job) u64 {
    job.seq = next_seq;
    job.owner = vm_id;
    next_seq += 1;
    const io = engine.io;
    mutex.lockUncancelable(io);
    job.gen = generation;
    addInFlight(job.owner, 1);
    mutex.unlock(io);
    const work = job.work orelse return job.seq; // completed by `complete`
    if (synchronous or engine.is_web) {
        work(job);
        complete(job);
        return job.seq;
    }
    startWorkers();
    mutex.lockUncancelable(io);
    push(&queue_head, &queue_tail, job);
    mutex.unlock(io);
    cond.signal(io);
    return job.seq;
}

/// Mark a job finished (from a worker, a JS callback, or inline).
pub fn complete(job: *Job) void {
    const io = engine.io;
    mutex.lockUncancelable(io);
    if (job.owner != 0 and dead_vms.contains(job.owner)) {
        addInFlight(job.owner, -1);
        mutex.unlock(io);
        job.deliver(job, null) catch {};
        return;
    }
    push(&done_head, &done_tail, job);
    mutex.unlock(io);
}

/// Jobs this VM submitted and has not received yet.
pub fn pending() usize {
    const io = engine.io;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return in_flight.get(vm_id) orelse 0;
}

/// Take this VM's finished jobs out of the done list (keeping the others in order).
fn takeMine(owner: u32) ?*Job {
    var mine_head: ?*Job = null;
    var mine_tail: ?*Job = null;
    var rest_head: ?*Job = null;
    var rest_tail: ?*Job = null;
    var list = done_head;
    while (list) |j| {
        list = j.next;
        if (j.owner == owner) push(&mine_head, &mine_tail, j) else push(&rest_head, &rest_tail, j);
    }
    done_head = rest_head;
    done_tail = rest_tail;
    return mine_head;
}

/// A room VM ended: free its finished jobs now and the rest when they finish.
pub fn forgetVm(owner: u32) void {
    if (owner == 0) return;
    const io = engine.io;
    mutex.lockUncancelable(io);
    var list = takeMine(owner);
    // results still being worked on are freed when they finish
    var left: usize = 0;
    if (in_flight.fetchRemove(owner)) |kv| left = kv.value;
    var walk = list;
    while (walk) |x| : (walk = x.next) left -|= 1;
    if (left > 0) dead_vms.put(engine.gpa, owner, {}) catch {};
    mutex.unlock(io);
    while (list) |j| {
        list = j.next;
        j.deliver(j, null) catch {};
    }
}

fn lessSeq(_: void, a: *Job, b: *Job) bool {
    return a.seq < b.seq;
}

/// Main thread, start of a tick: hand finished jobs to Lua in request order. Stops at the first
/// Lua error (the remaining results are delivered next tick).
pub fn deliver(l: ?*c.State) anyerror!void {
    const io = engine.io;
    const me = vm_id;
    mutex.lockUncancelable(io);
    var list = takeMine(me);
    mutex.unlock(io);
    if (list == null) return;

    var jobs_buf: [256]*Job = undefined;
    while (list != null) {
        var n: usize = 0;
        while (list) |j| {
            if (n == jobs_buf.len) break;
            list = j.next;
            jobs_buf[n] = j;
            n += 1;
        }
        const batch = jobs_buf[0..n];
        std.mem.sort(*Job, batch, {}, lessSeq);
        for (batch, 0..) |j, i| {
            mutex.lockUncancelable(io);
            addInFlight(me, -1);
            const current = me != 0 or j.gen == generation;
            mutex.unlock(io);
            j.deliver(j, if (current) l else null) catch |e| {
                // put the rest back (in order) for the next tick
                mutex.lockUncancelable(io);
                for (batch[i + 1 ..]) |rest| push(&done_head, &done_tail, rest);
                while (list) |rest| {
                    list = rest.next;
                    push(&done_head, &done_tail, rest);
                }
                mutex.unlock(io);
                return e;
            };
        }
    }
}

/// The main Lua VM is being replaced: drop results meant for it and restart sequence numbers.
pub fn onLuaReload() void {
    const io = engine.io;
    mutex.lockUncancelable(io);
    generation +%= 1;
    mutex.unlock(io);
    next_seq = 0;
    deliver(null) catch {};
}

fn startWorkers() void {
    if (worker_count > 0) return;
    const cpus = std.Thread.getCpuCount() catch 2;
    const n = std.math.clamp(cpus -| 1, 1, max_workers);
    for (0..n) |i| {
        workers[i] = std.Thread.spawn(.{}, workerMain, .{}) catch break;
        worker_count += 1;
    }
}

fn workerMain() void {
    const io = engine.io;
    while (true) {
        mutex.lockUncancelable(io);
        while (queue_head == null and !stopping) cond.waitUncancelable(io, &mutex);
        if (stopping) {
            mutex.unlock(io);
            return;
        }
        const job = queue_head.?;
        queue_head = job.next;
        if (queue_head == null) queue_tail = null;
        mutex.unlock(io);
        job.work.?(job);
        complete(job);
    }
}

/// Stop the workers (waiting for running jobs) and free everything not delivered.
pub fn shutdown() void {
    const io = engine.io;
    mutex.lockUncancelable(io);
    stopping = true;
    mutex.unlock(io);
    cond.broadcast(io);
    for (workers[0..worker_count]) |w| if (w) |t| t.join();
    worker_count = 0;
    // queued but never started: saves are written now, the rest is dropped
    while (queue_head) |j| {
        queue_head = j.next;
        if (j.must_finish) if (j.work) |w| w(j);
        complete(j);
    }
    queue_tail = null;
    generation +%= 1;
    // everything left, whichever VM it was for
    var list = done_head;
    done_head = null;
    done_tail = null;
    while (list) |j| {
        list = j.next;
        j.deliver(j, null) catch {};
    }
    in_flight.clearAndFree(engine.gpa);
    dead_vms.clearAndFree(engine.gpa);
    stopping = false;
}

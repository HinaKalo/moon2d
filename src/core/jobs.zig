//! Background jobs: work that must not stall a frame (HTTP requests, decoding) runs on worker
//! threads, and the results come back to the main thread, which hands them to Lua at the start of
//! the next tick, in request order. Lua never sees a result in the middle of a tick.
//!
//! On the web there are no threads: a job either runs inline when submitted, or is started by
//! JavaScript and finished through `complete` (fetch). In deterministic runs (--record, --replay,
//! --frames, headless) jobs also run inline, so every result is delivered at the tick after its
//! request, the same on every run; a replay feeds recorded results instead of doing the work
//! (see the http module).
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
    next: ?*Job = null,
};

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
var in_flight: usize = 0;

/// Incremented when the Lua VM is replaced; results for an older VM are dropped.
var generation: u32 = 0;
var next_seq: u64 = 0;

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
    job.gen = generation;
    next_seq += 1;
    const io = engine.io;
    mutex.lockUncancelable(io);
    in_flight += 1;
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
    push(&done_head, &done_tail, job);
    mutex.unlock(io);
}

/// Jobs submitted and not delivered yet.
pub fn pending() usize {
    const io = engine.io;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return in_flight;
}

fn lessSeq(_: void, a: *Job, b: *Job) bool {
    return a.seq < b.seq;
}

/// Main thread, start of a tick: hand finished jobs to Lua in request order. Stops at the first
/// Lua error (the remaining results are delivered next tick).
pub fn deliver(l: ?*c.State) anyerror!void {
    const io = engine.io;
    mutex.lockUncancelable(io);
    var list = done_head;
    done_head = null;
    done_tail = null;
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
            in_flight -= 1;
            mutex.unlock(io);
            j.deliver(j, if (j.gen == generation) l else null) catch |e| {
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

/// The Lua VM is being replaced: drop results meant for it and restart sequence numbers.
pub fn onLuaReload() void {
    generation +%= 1;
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
    // queued but never started
    while (queue_head) |j| {
        queue_head = j.next;
        complete(j);
    }
    queue_tail = null;
    generation +%= 1;
    deliver(null) catch {};
    stopping = false;
}

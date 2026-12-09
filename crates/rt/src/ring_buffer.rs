//! Lock-free single-producer, single-consumer (SPSC) ring buffer.
//!
//! Designed for zero-allocation, wait-free communication of audio samples or
//! control commands between a non-real-time thread and an audio callback thread.
//!
//! - Capacity is always rounded up to a power of two (`min_capacity.max(1).next_power_of_two()`).
//! - Uses wrapping `usize` counters so the full power-of-two capacity is usable without
//!   a wasted sentinel slot.
//! - Producer and consumer indices are cache-line padded (`#[repr(align(64))]`) to avoid
//!   false sharing.
//! - [`Producer`] and [`Consumer`] are `Send` (when `T: Send`) and `!Sync`, enforcing
//!   single-producer / single-consumer ownership at compile time.

use std::cell::{Cell, UnsafeCell};
use std::marker::PhantomData;
use std::mem::MaybeUninit;
use std::ptr;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

#[repr(align(64))]
struct CachePadded<T>(T);

struct RingBufferInner<T> {
    buffer: Box<[UnsafeCell<MaybeUninit<T>>]>,
    mask: usize,
    write_pos: CachePadded<AtomicUsize>,
    read_pos: CachePadded<AtomicUsize>,
}

// SAFETY: `RingBufferInner<T>` is only shared between one `Producer<T>` and one
// `Consumer<T>`. The producer exclusively mutates `write_pos` and slots in
// `[write_pos, read_pos + capacity)`, while the consumer exclusively mutates
// `read_pos` and reads/drops slots in `[read_pos, write_pos)`. Acquire/Release
// orderings on `write_pos` and `read_pos` establish happens-before relationships
// for all slot accesses.
unsafe impl<T: Send> Sync for RingBufferInner<T> {}

impl<T> Drop for RingBufferInner<T> {
    fn drop(&mut self) {
        let read = *self.read_pos.0.get_mut();
        let write = *self.write_pos.0.get_mut();
        let mut pos = read;
        while pos != write {
            let idx = pos & self.mask;
            // SAFETY: Every slot in `[read, write)` is initialized and we have
            // exclusive access in `Drop` because the last `Arc` has been dropped.
            unsafe {
                (*self.buffer[idx].get()).assume_init_drop();
            }
            pos = pos.wrapping_add(1);
        }
    }
}

/// Producer endpoint of a lock-free SPSC ring buffer.
///
/// Implements `Send` when `T: Send` and is intentionally `!Sync` to enforce
/// single-producer access at compile time.
pub struct Producer<T> {
    inner: Arc<RingBufferInner<T>>,
    _not_sync: PhantomData<Cell<()>>,
}

/// Consumer endpoint of a lock-free SPSC ring buffer.
///
/// Implements `Send` when `T: Send` and is intentionally `!Sync` to enforce
/// single-consumer access at compile time.
pub struct Consumer<T> {
    inner: Arc<RingBufferInner<T>>,
    _not_sync: PhantomData<Cell<()>>,
}

/// Creates a lock-free SPSC ring buffer with at least `min_capacity` slots.
///
/// The actual capacity is `min_capacity.max(1).next_power_of_two()`.
///
/// # Panics
///
/// Panics if rounding `min_capacity` up to the next power of two overflows `usize`.
#[must_use]
pub fn spsc_ring_buffer<T>(min_capacity: usize) -> (Producer<T>, Consumer<T>) {
    let capacity = min_capacity.max(1).next_power_of_two();
    let buffer: Box<[UnsafeCell<MaybeUninit<T>>]> = (0..capacity)
        .map(|_| UnsafeCell::new(MaybeUninit::uninit()))
        .collect::<Vec<_>>()
        .into_boxed_slice();

    let inner = Arc::new(RingBufferInner {
        buffer,
        mask: capacity - 1,
        write_pos: CachePadded(AtomicUsize::new(0)),
        read_pos: CachePadded(AtomicUsize::new(0)),
    });

    (
        Producer {
            inner: Arc::clone(&inner),
            _not_sync: PhantomData,
        },
        Consumer {
            inner,
            _not_sync: PhantomData,
        },
    )
}

impl<T> Producer<T> {
    /// Attempts to push a single item into the ring buffer without blocking.
    ///
    /// Returns `Err(value)` if the buffer is currently full.
    pub fn try_push(&mut self, value: T) -> Result<(), T> {
        let write = self.inner.write_pos.0.load(Ordering::Relaxed);
        let read = self.inner.read_pos.0.load(Ordering::Acquire);
        if write.wrapping_sub(read) == self.capacity() {
            return Err(value);
        }

        let idx = write & self.inner.mask;
        // SAFETY: The slot at `idx` is outside `[read, write)`, so the consumer
        // will not read it until `write_pos` is published with Release ordering.
        unsafe {
            (*self.inner.buffer[idx].get()).write(value);
        }

        self.inner
            .write_pos
            .0
            .store(write.wrapping_add(1), Ordering::Release);
        Ok(())
    }

    /// Pushes as many items as fit from `src` into the ring buffer.
    ///
    /// Returns the number of items written (`0..=src.len()`).
    pub fn push_slice(&mut self, src: &[T]) -> usize
    where
        T: Copy,
    {
        if src.is_empty() {
            return 0;
        }

        let write = self.inner.write_pos.0.load(Ordering::Relaxed);
        let read = self.inner.read_pos.0.load(Ordering::Acquire);
        let cap = self.capacity();
        let free = cap - write.wrapping_sub(read);
        let count = src.len().min(free);
        if count == 0 {
            return 0;
        }

        let start = write & self.inner.mask;
        let first = count.min(cap - start);
        let second = count - first;

        // SAFETY: Slots in `[write, write + count)` are free and disjoint from
        // `[read, write)`. `UnsafeCell<MaybeUninit<T>>` has the same layout as `T`,
        // and `T: Copy` requires no drop glue.
        unsafe {
            let base = self.inner.buffer.as_ptr() as *mut T;
            ptr::copy_nonoverlapping(src.as_ptr(), base.add(start), first);
            if second > 0 {
                ptr::copy_nonoverlapping(src.as_ptr().add(first), base, second);
            }
        }

        self.inner
            .write_pos
            .0
            .store(write.wrapping_add(count), Ordering::Release);
        count
    }

    /// Returns the fixed power-of-two capacity of the ring buffer.
    #[must_use]
    pub fn capacity(&self) -> usize {
        self.inner.buffer.len()
    }

    /// Returns the approximate number of items currently stored in the ring buffer.
    #[must_use]
    pub fn len(&self) -> usize {
        let write = self.inner.write_pos.0.load(Ordering::Relaxed);
        let read = self.inner.read_pos.0.load(Ordering::Acquire);
        write.wrapping_sub(read)
    }

    /// Returns the number of free slots currently available for writing.
    #[must_use]
    pub fn free_space(&self) -> usize {
        self.capacity() - self.len()
    }

    /// Returns `true` if the ring buffer currently holds no items.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Returns `true` if the ring buffer currently has no free slots.
    #[must_use]
    pub fn is_full(&self) -> bool {
        self.len() == self.capacity()
    }

    /// Returns `true` if the paired [`Consumer`] has been dropped.
    #[must_use]
    pub fn is_abandoned(&self) -> bool {
        Arc::strong_count(&self.inner) < 2
    }
}

impl<T> Consumer<T> {
    /// Attempts to pop a single item from the ring buffer without blocking.
    ///
    /// Returns `None` if the buffer is currently empty.
    pub fn try_pop(&mut self) -> Option<T> {
        let read = self.inner.read_pos.0.load(Ordering::Relaxed);
        let write = self.inner.write_pos.0.load(Ordering::Acquire);
        if read == write {
            return None;
        }

        let idx = read & self.inner.mask;
        // SAFETY: The slot at `idx` was initialized by the producer before the
        // Release store to `write_pos` observed above.
        let value = unsafe { (*self.inner.buffer[idx].get()).assume_init_read() };

        self.inner
            .read_pos
            .0
            .store(read.wrapping_add(1), Ordering::Release);
        Some(value)
    }

    /// Pops as many available items as fit into `dst`.
    ///
    /// Returns the number of items read (`0..=dst.len()`).
    pub fn pop_slice(&mut self, dst: &mut [T]) -> usize
    where
        T: Copy,
    {
        if dst.is_empty() {
            return 0;
        }

        let read = self.inner.read_pos.0.load(Ordering::Relaxed);
        let write = self.inner.write_pos.0.load(Ordering::Acquire);
        let avail = write.wrapping_sub(read);
        let count = dst.len().min(avail);
        if count == 0 {
            return 0;
        }

        let cap = self.capacity();
        let start = read & self.inner.mask;
        let first = count.min(cap - start);
        let second = count - first;

        // SAFETY: Slots in `[read, read + count)` were initialized by the producer
        // prior to the observed Release store to `write_pos`. `T: Copy` requires
        // no drop semantics when moving out.
        unsafe {
            let base = self.inner.buffer.as_ptr() as *const T;
            ptr::copy_nonoverlapping(base.add(start), dst.as_mut_ptr(), first);
            if second > 0 {
                ptr::copy_nonoverlapping(base, dst.as_mut_ptr().add(first), second);
            }
        }

        self.inner
            .read_pos
            .0
            .store(read.wrapping_add(count), Ordering::Release);
        count
    }

    /// Returns a shared reference to the next item without removing it.
    ///
    /// Returns `None` if the buffer is currently empty.
    #[must_use]
    pub fn peek(&self) -> Option<&T> {
        let read = self.inner.read_pos.0.load(Ordering::Relaxed);
        let write = self.inner.write_pos.0.load(Ordering::Acquire);
        if read == write {
            return None;
        }

        let idx = read & self.inner.mask;
        // SAFETY: The slot at `idx` is initialized and cannot be overwritten by
        // the producer until `read_pos` advances, which requires `&mut self`.
        Some(unsafe { (*self.inner.buffer[idx].get()).assume_init_ref() })
    }

    /// Drops all items currently queued in the ring buffer.
    pub fn clear(&mut self) {
        while self.try_pop().is_some() {}
    }

    /// Returns the fixed power-of-two capacity of the ring buffer.
    #[must_use]
    pub fn capacity(&self) -> usize {
        self.inner.buffer.len()
    }

    /// Returns the approximate number of items currently available to read.
    #[must_use]
    pub fn len(&self) -> usize {
        let read = self.inner.read_pos.0.load(Ordering::Relaxed);
        let write = self.inner.write_pos.0.load(Ordering::Acquire);
        write.wrapping_sub(read)
    }

    /// Returns the number of free slots currently available for writing.
    #[must_use]
    pub fn free_space(&self) -> usize {
        self.capacity() - self.len()
    }

    /// Returns `true` if the ring buffer currently holds no items.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Returns `true` if the ring buffer currently has no free slots.
    #[must_use]
    pub fn is_full(&self) -> bool {
        self.len() == self.capacity()
    }

    /// Returns `true` if the paired [`Producer`] has been dropped.
    #[must_use]
    pub fn is_abandoned(&self) -> bool {
        Arc::strong_count(&self.inner) < 2
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;

    fn assert_send<T: Send>() {}

    #[test]
    fn producer_and_consumer_are_send() {
        assert_send::<Producer<u32>>();
        assert_send::<Consumer<u32>>();
        assert_send::<Producer<String>>();
        assert_send::<Consumer<String>>();
    }

    #[test]
    fn capacity_rounds_up_to_power_of_two() {
        let (tx0, rx0) = spsc_ring_buffer::<u8>(0);
        assert_eq!(tx0.capacity(), 1);
        assert_eq!(rx0.capacity(), 1);

        let (tx3, _) = spsc_ring_buffer::<u8>(3);
        assert_eq!(tx3.capacity(), 4);

        let (tx8, _) = spsc_ring_buffer::<u8>(8);
        assert_eq!(tx8.capacity(), 8);
    }

    #[test]
    fn basic_push_pop_peek_and_full_empty() {
        let (mut tx, mut rx) = spsc_ring_buffer::<i32>(4);
        assert!(tx.is_empty());
        assert!(rx.is_empty());
        assert_eq!(tx.free_space(), 4);
        assert_eq!(rx.peek(), None);

        for i in 0..4 {
            assert_eq!(tx.try_push(i), Ok(()));
        }
        assert!(tx.is_full());
        assert!(rx.is_full());
        assert_eq!(tx.free_space(), 0);
        assert_eq!(tx.try_push(99), Err(99));
        assert_eq!(rx.peek(), Some(&0));

        for i in 0..4 {
            assert_eq!(rx.peek(), Some(&i));
            assert_eq!(rx.try_pop(), Some(i));
        }
        assert_eq!(rx.try_pop(), None);
        assert!(rx.is_empty());
        assert_eq!(rx.free_space(), 4);
    }

    #[test]
    fn wrap_around_and_bulk_slice_transfers() {
        let (mut tx, mut rx) = spsc_ring_buffer::<u32>(8);

        // Advance read/write pointers past the middle so the next bulk write wraps.
        assert_eq!(tx.push_slice(&[1, 2, 3, 4, 5]), 5);
        let mut out = [0u32; 5];
        assert_eq!(rx.pop_slice(&mut out), 5);
        assert_eq!(out, [1, 2, 3, 4, 5]);

        // Now write 8 items across the wrap boundary (indices 5..8 and 0..5).
        let input = [10, 11, 12, 13, 14, 15, 16, 17, 18];
        assert_eq!(tx.push_slice(&input), 8);
        assert!(tx.is_full());

        let mut dst = [0u32; 8];
        assert_eq!(rx.pop_slice(&mut dst), 8);
        assert_eq!(dst, [10, 11, 12, 13, 14, 15, 16, 17]);
        assert!(rx.is_empty());

        // Empty slice edge cases.
        assert_eq!(tx.push_slice(&[]), 0);
        assert_eq!(rx.pop_slice(&mut []), 0);
    }

    #[test]
    fn drop_counts_for_non_copy_items() {
        struct DropCounter {
            drops: Arc<AtomicUsize>,
        }
        impl Drop for DropCounter {
            fn drop(&mut self) {
                self.drops.fetch_add(1, Ordering::Relaxed);
            }
        }

        let drops = Arc::new(AtomicUsize::new(0));
        {
            let (mut tx, mut rx) = spsc_ring_buffer::<DropCounter>(4);
            for _ in 0..4 {
                assert!(tx
                    .try_push(DropCounter {
                        drops: Arc::clone(&drops),
                    })
                    .is_ok());
            }
            // Pop one item and let it drop immediately.
            let popped = rx.try_pop();
            assert!(popped.is_some());
            drop(popped);
            assert_eq!(drops.load(Ordering::Relaxed), 1);

            // Push one more to wrap around, then drop both handles with 4 items queued.
            assert!(tx
                .try_push(DropCounter {
                    drops: Arc::clone(&drops),
                })
                .is_ok());
            assert_eq!(tx.len(), 4);
        }
        // 1 popped + 4 dropped by RingBufferInner::drop = 5 total.
        assert_eq!(drops.load(Ordering::Relaxed), 5);

        // Verify clear() drops queued items immediately.
        let drops2 = Arc::new(AtomicUsize::new(0));
        let (mut tx, mut rx) = spsc_ring_buffer::<DropCounter>(4);
        for _ in 0..3 {
            assert!(tx
                .try_push(DropCounter {
                    drops: Arc::clone(&drops2),
                })
                .is_ok());
        }
        rx.clear();
        assert_eq!(drops2.load(Ordering::Relaxed), 3);
        assert!(rx.is_empty());
    }

    #[test]
    fn abandoned_detection() {
        let (tx, rx) = spsc_ring_buffer::<u32>(4);
        assert!(!tx.is_abandoned());
        assert!(!rx.is_abandoned());
        drop(rx);
        assert!(tx.is_abandoned());

        let (tx2, rx2) = spsc_ring_buffer::<u32>(4);
        drop(tx2);
        assert!(rx2.is_abandoned());
    }

    #[cfg(not(target_arch = "wasm32"))]
    #[test]
    fn multithreaded_spsc_stress() {
        const TOTAL: u64 = 100_000;
        let (mut tx, mut rx) = spsc_ring_buffer::<u64>(64);

        let producer = std::thread::spawn(move || {
            let mut next = 0u64;
            while next < TOTAL {
                if tx.try_push(next).is_ok() {
                    next += 1;
                } else {
                    std::thread::yield_now();
                }
            }
        });

        let mut expected = 0u64;
        while expected < TOTAL {
            if let Some(val) = rx.try_pop() {
                assert_eq!(val, expected);
                expected += 1;
            } else {
                std::thread::yield_now();
            }
        }

        producer.join().expect("producer thread panicked");
        assert!(rx.is_empty());
    }
}

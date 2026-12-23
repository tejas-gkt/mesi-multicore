# Design notes

## One place, one moment

A coherence protocol is simple on paper and hard in hardware, because requests, snoops
and evictions overlap. This design removes most overlaps with two rules.

1. The bus handles **one line transaction at a time**. Every transaction has one global
   position, and all caches see the same order.
2. A cache computes its bus command from the line state **in the cycle of the grant**. It
   never commits to a request early.

Example for rule 2: core 0 holds a line as Shared and wants to write, so it asks for an
upgrade. Core 1 does the same and wins. Its transaction invalidates the copy in core 0.
Core 0 is still waiting. Its command is recomputed, there is no hit any more, and the
request that is finally granted is a full read for ownership. No extra state is needed.

## Transactions

| Command | Meaning | What the others do | Data comes from |
|---|---|---|---|
| RD | read | Modified or Exclusive becomes Shared | the owner, else memory |
| RDX | read for ownership | every copy becomes Invalid | the owner, else memory |
| UPG | Shared to Modified | every copy becomes Invalid | nobody |
| WB | write back a dirty victim | not snooped | the cache |
| IORD, IOWR | one device word | not snooped | device |

After RD the line is Exclusive if no other data cache had it, otherwise Shared. When a
Modified line is read by another core, it is sent to that core and written to memory in
the same transaction, because Shared means that memory is up to date.

A Modified line that moves with RDX is **not** written to memory. The new owner is now
responsible for it. That is why a contended atomic counter needs 19 memory line transfers
instead of 9,518.

The bus has a buffer for one outgoing line. The transaction ends as soon as the line is in
the buffer. A later read of the same line waits until the buffer has drained; otherwise it
could overtake the write and fetch old data.

## The data cache

### Snoops

The tags exist twice, so a snoop can look up a line while the core uses the cache. A miss
is answered at once. A hit takes the arrays for a few cycles, to change the state and to
send the line if this cache owns it.

A snoop may arrive while the cache waits for a grant or prepares an eviction. Both states
accept it and return to where they were. If the snoop cleaned or removed the victim, the
write-back is no longer needed and is dropped.

### Progress

After a refill the first access completes before a snoop may take the line away. Without
this rule two cores could steal a line from each other forever, and neither would ever
finish its store.

### LR and SC

LR records the address. The record is erased when another core's write invalidates the
line, or when the line is evicted. SC succeeds only if the record is still there and the
line can be made Modified. The record is checked again while SC waits for the bus.

## The store buffer and the memory model

Stores go into a 4-entry first-in, first-out buffer and the pipeline continues. The buffer
writes to the cache in the background.

* A load that finds its bytes in the buffer takes them from the newest matching entry.
* A load that matches only partly waits until the entry is in the cache.
* Any other load may go ahead of older stores. This is the one reordering that TSO allows.
* `fence`, atomics and device accesses wait for an empty buffer.

With `SB=0` each store waits for the cache and the machine is sequentially consistent.
The litmus test SB shows the difference: two cores each write one variable and read the
other. With the buffer both can read zero. Without it, never.

RISC-V itself allows weaker orders than TSO, so TSO is always correct for its software.

## Instruction fetch

Instruction caches use the same RD transaction, so they get dirty lines from the data
caches. They are not snooped. A core that changes code runs `fence.i`: it drains its store
buffer and drops its own instruction lines. For another core's code changes, that other
core must run `fence.i` too, as the specification says.

## Why false sharing is so expensive

Two cores that write different words of one line fight over the whole line. Through memory
each hand-over is a line write followed by a line read. With direct transfer it is one
short transaction. The store buffer helps again: while the line is away, several stores
collect and then hit together. The result is 8.79x over the baseline, but padding the
variables to separate lines is still faster: 34,395 cycles against 39,216.

## Verification

### Checker

`tb/order.h` watches the instant at which each access takes effect in a cache.

1. A read must return the last value written by any core, byte for byte.
2. No other core may use a line in the cycle in which it is written.
3. The stores of one core must take effect in program order and exactly once.
4. A forwarded value must come from that core's newest matching store and cover the load.
5. An AMO must write the right function of the value it returned. No foreign write may lie
   between LR and a successful SC.

Each core is also compared with an instruction-set model, as in the single-core project.
For loads from shared memory the model takes the value that the checker has approved.

Planted bugs exposed three gaps in the tests. The checker did not require a forward to cover
every byte. The memory model returned data that was too fresh; it now samples data when the
address is accepted. And the random programs left too little time between LR and SC for
another core to interfere.

### Proof

`formal/fv_mesi.sv` connects two real caches and the real bus, shrunk to 2 sets, 2 ways
and 2-word lines. Requests, addresses and all memory timing are free inputs.

* **control:** proved for all time with property-directed reachability. The file also
  contains statements about the hand-shake between bus and caches. They are proved together
  with the rules and help the solver.
* **data:** no read returns old data within 22 cycles of reset. A proof for all time did not
  finish in reasonable time, so this one is bounded.
* **reach:** a dirty line can move in both directions, with a write-back, by frame 37. This
  guards against a proof that passes because nothing can happen. Note that this full
  scenario takes longer than the 22 cycles of the data check.

import OpenTodoWatchBridge

// The Watch's change queue and its state machine ("Saved on Watch" → "Sent to iPhone" →
// "Synced") live in OpenTodoWatchBridge since WP-32, where they are unit-tested on Linux
// and kept on disk by `WatchCommandOutbox`. These names keep the model and views as they
// were in the WP-14 prototype.

/// The Watch's queue of its own changes, oldest first. See ``WatchCommandQueue``.
typealias WatchChangeQueue = WatchCommandQueue

/// One change made on the Watch and how far it got.
typealias WatchChange = WatchCommandQueue.Change

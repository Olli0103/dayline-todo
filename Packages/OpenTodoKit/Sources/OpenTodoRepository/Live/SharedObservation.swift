import Foundation

/// Shares one source per key among concurrent list subscribers. A late subscriber
/// gets the latest value. The last departure cancels the source and drops its value.
actor SharedObservation<Key: Hashable & Sendable, Value: Equatable & Sendable> {
    private struct Entry {
        let generation: UUID
        let observation: Task<Void, Never>
        var subscribers: [UUID: AsyncStream<Value>.Continuation]
        var latest: Value?
    }

    private var entries: [Key: Entry] = [:]

    nonisolated func stream(
        _ key: Key, observe: @escaping @Sendable () -> AsyncStream<Value>
    ) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        let registration = Task { await register(key, id: id, continuation: continuation, observe: observe) }
        continuation.onTermination = { _ in
            Task {
                await registration.value
                await self.unregister(key, id: id)
            }
        }
        return stream
    }

    private func register(
        _ key: Key, id: UUID, continuation: AsyncStream<Value>.Continuation,
        observe: @escaping @Sendable () -> AsyncStream<Value>
    ) {
        if let latest = entries[key]?.latest { continuation.yield(latest) }
        if entries[key] != nil {
            entries[key]?.subscribers[id] = continuation
            return
        }

        let generation = UUID()
        let observation = Task { [weak self] in
            for await value in observe() {
                guard !Task.isCancelled else { break }
                await self?.publish(value, key: key, generation: generation)
            }
            await self?.finish(key, generation: generation)
        }
        entries[key] = Entry(generation: generation, observation: observation, subscribers: [id: continuation])
    }

    private func publish(_ value: Value, key: Key, generation: UUID) {
        guard let entry = entries[key], entry.generation == generation, entry.latest != value else { return }
        entries[key]?.latest = value
        for subscriber in entry.subscribers.values { subscriber.yield(value) }
    }

    private func finish(_ key: Key, generation: UUID) {
        guard entries[key]?.generation == generation, let entry = entries.removeValue(forKey: key) else { return }
        for subscriber in entry.subscribers.values { subscriber.finish() }
    }

    private func unregister(_ key: Key, id: UUID) {
        entries[key]?.subscribers[id] = nil
        guard entries[key]?.subscribers.isEmpty == true else { return }
        entries.removeValue(forKey: key)?.observation.cancel()
    }
}

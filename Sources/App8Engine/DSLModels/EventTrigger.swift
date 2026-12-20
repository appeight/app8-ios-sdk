extension DSL.Model {

    /// Event trigger definition for the `onEvent` array
    struct EventTrigger: Decodable, Sendable {

        /// Supported event types
        enum EventType: String, Decodable, Sendable {
            case timer
            case appear
            case disappear
        }

        /// The event type that triggers this action
        let event: EventType

        /// Initial delay in seconds before first fire (for timer events, default 0)
        let delay: Double?

        /// Interval in seconds between repeats (for repeating timer events)
        /// If not specified, uses `delay` value for backwards compatibility
        let interval: Double?

        /// Whether the timer should repeat (for timer events)
        let repeats: Bool?

        /// The actions to run when the event fires, in order: `action` is one
        /// action or a list, as on every trigger. A list used to fail to decode
        /// and the whole `onEvent` was dropped without a word.
        let actions: [Action]

        /// The first action (callers that walk a single action).
        var action: Action { actions[0] }

        enum CodingKeys: String, CodingKey { case event, delay, interval, repeats, action }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            event = try c.decode(EventType.self, forKey: .event)
            delay = try c.decodeIfPresent(Double.self, forKey: .delay)
            interval = try c.decodeIfPresent(Double.self, forKey: .interval)
            repeats = try c.decodeIfPresent(Bool.self, forKey: .repeats)
            if let list = try? c.decode([Action].self, forKey: .action), !list.isEmpty {
                actions = list
            } else {
                actions = [try c.decode(Action.self, forKey: .action)]
            }
        }
    }
}

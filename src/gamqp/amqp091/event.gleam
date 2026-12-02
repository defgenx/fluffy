//// Messages gamqp sends to your processes: deliveries, returns, publisher
//// confirms and connection blocking.

import gamqp/amqp091/message.{type Properties}

/// Names and string properties are bytes on the wire. Bytes that are not
/// valid UTF-8 show up as private-use characters (U+F780 to U+F7FF) and are
/// sent back as the original bytes, so replying to `reply_to` or
/// republishing to `routing_key` reaches the right place.
pub type Delivery {
  Delivery(
    /// Empty for messages fetched with `basic.get`.
    consumer_tag: String,
    /// Pass it to `basic.ack`, `basic.nack` or `basic.reject`.
    delivery_tag: Int,
    redelivered: Bool,
    exchange: String,
    routing_key: String,
    properties: Properties,
    payload: BitArray,
  )
}

/// What a consumer subject receives.
pub type ConsumerMessage {
  Delivered(Delivery)
  /// The consumer is gone: cancelled by you or the broker (the queue was
  /// deleted, say), or its channel or connection closed.
  Cancelled(consumer_tag: String)
}

/// A `mandatory` message the broker could not route.
pub type Returned {
  Returned(
    reply_code: Int,
    reply_text: String,
    exchange: String,
    routing_key: String,
    properties: Properties,
    payload: BitArray,
  )
}

/// A publisher confirm. With `multiple`, it covers every sequence number up
/// to and including `sequence`.
pub type Confirm {
  Acked(sequence: Int, multiple: Bool)
  Nacked(sequence: Int, multiple: Bool)
}

/// The broker stops reading from publishers when it runs low on memory or disk.
pub type Blocked {
  Blocked(reason: String)
  Unblocked
}

import gamqp/amqp091/tls.{type TlsConfig}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Pid, type Subject}
import gleam/option.{type Option}

pub type Socket

/// Mirrors what `gamqp_ffi:classify/1` returns for active-mode messages.
pub type SocketEvent {
  SocketData(BitArray)
  SocketClosed
  SocketFailed(String)
  NotSocket
}

@external(erlang, "gamqp_ffi", "connect")
pub fn connect(
  host: String,
  port: Int,
  tls: Option(TlsConfig),
  timeout: Int,
) -> Result(Socket, String)

@external(erlang, "gamqp_ffi", "send")
pub fn send(socket: Socket, data: BitArray) -> Result(Nil, String)

@external(erlang, "gamqp_ffi", "recv")
pub fn receive(socket: Socket, timeout: Int) -> Result(BitArray, String)

@external(erlang, "gamqp_ffi", "close")
pub fn close(socket: Socket) -> Nil

/// Asks for the next chunk of data as a message to the owning process.
@external(erlang, "gamqp_ffi", "activate")
pub fn activate(socket: Socket) -> Result(Nil, String)

@external(erlang, "gamqp_ffi", "set_owner")
pub fn set_owner(socket: Socket, pid: Pid) -> Result(Nil, String)

@external(erlang, "gamqp_ffi", "classify")
pub fn classify(message: Dynamic) -> SocketEvent

@external(erlang, "gamqp_ffi", "monotonic_ms")
pub fn now() -> Int

/// The process a subject is tied to. Fails for a named subject, which
/// belongs to whoever holds the name at the time.
@external(erlang, "gamqp_ffi", "subject_pid")
pub fn subject_pid(subject: Subject(a)) -> Result(Pid, Nil)

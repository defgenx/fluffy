-module(fluffy_ffi).
-export([connect/4, send/2, recv/2, close/1, activate/1, set_owner/2,
         classify/1, monotonic_ms/0]).

%% Sockets are tagged so one API covers plain TCP and TLS.

connect(Host, Port, Tls, Timeout) ->
    HostStr = binary_to_list(Host),
    Base = [binary, {packet, raw}, {active, false}, {nodelay, true}, {keepalive, true}],
    case Tls of
        none ->
            wrap(fluffy_tcp, gen_tcp:connect(HostStr, Port, Base, Timeout));
        {some, Config} ->
            case application:ensure_all_started(ssl) of
                {ok, _} ->
                    Opts = Base ++ tls_options(HostStr, Config),
                    wrap(fluffy_ssl, ssl:connect(HostStr, Port, Opts, Timeout));
                {error, Reason} ->
                    {error, format(Reason)}
            end
    end.

tls_options(Host, {tls_config, Verify, CaFile, CertFile, KeyFile, ServerName}) ->
    Sni = case ServerName of
        {some, Name} -> binary_to_list(Name);
        none -> Host
    end,
    SniOpts = case inet:parse_address(Sni) of
        {ok, _} -> [{server_name_indication, disable}];
        {error, _} -> [{server_name_indication, Sni}]
    end,
    VerifyOpts = case Verify of
        true ->
            Cas = case CaFile of
                {some, File} -> [{cacertfile, binary_to_list(File)}];
                none -> [{cacerts, public_key:cacerts_get()}]
            end,
            [{verify, verify_peer},
             {customize_hostname_check,
              [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}
             | Cas];
        false ->
            [{verify, verify_none}]
    end,
    Cert = case CertFile of
        {some, C} -> [{certfile, binary_to_list(C)}];
        none -> []
    end,
    Key = case KeyFile of
        {some, K} -> [{keyfile, binary_to_list(K)}];
        none -> []
    end,
    SniOpts ++ VerifyOpts ++ Cert ++ Key.

wrap(Tag, {ok, Socket}) -> {ok, {Tag, Socket}};
wrap(_Tag, {error, Reason}) -> {error, format(Reason)}.

send({fluffy_tcp, S}, Data) -> result(gen_tcp:send(S, Data));
send({fluffy_ssl, S}, Data) -> result(ssl:send(S, Data)).

recv({fluffy_tcp, S}, Timeout) -> data(gen_tcp:recv(S, 0, Timeout));
recv({fluffy_ssl, S}, Timeout) -> data(ssl:recv(S, 0, Timeout)).

close({fluffy_tcp, S}) -> gen_tcp:close(S), nil;
close({fluffy_ssl, S}) -> ssl:close(S), nil.

activate({fluffy_tcp, S}) -> result(inet:setopts(S, [{active, once}]));
activate({fluffy_ssl, S}) -> result(ssl:setopts(S, [{active, once}])).

set_owner({fluffy_tcp, S}, Pid) -> result(gen_tcp:controlling_process(S, Pid));
set_owner({fluffy_ssl, S}, Pid) -> result(ssl:controlling_process(S, Pid)).

%% Maps an active-mode socket message onto fluffy's SocketEvent type.
classify({tcp, _, Data}) -> {socket_data, Data};
classify({ssl, _, Data}) -> {socket_data, Data};
classify({tcp_closed, _}) -> socket_closed;
classify({ssl_closed, _}) -> socket_closed;
classify({tcp_error, _, Reason}) -> {socket_failed, format(Reason)};
classify({ssl_error, _, Reason}) -> {socket_failed, format(Reason)};
classify(_) -> not_socket.

monotonic_ms() -> erlang:monotonic_time(millisecond).

result(ok) -> {ok, nil};
result({error, Reason}) -> {error, format(Reason)}.

data({ok, Data}) -> {ok, Data};
data({error, Reason}) -> {error, format(Reason)}.

format(closed) -> <<"closed">>;
format(timeout) -> <<"timeout">>;
format(Reason) when is_atom(Reason) ->
    case inet:format_error(Reason) of
        "unknown POSIX error" ++ _ -> atom_to_binary(Reason);
        Text -> unicode:characters_to_binary(Text)
    end;
format(Reason) ->
    unicode:characters_to_binary(io_lib:format("~0p", [Reason])).

-module(gamqp_ffi).
-export([connect/4, send/2, recv/2, close/1, activate/1, set_owner/2,
         classify/1, monotonic_ms/0, escape_bytes/1, unescape_bytes/1, subject_pid/1,
         notify/2]).

%% Sockets are tagged so one API covers plain TCP and TLS.

connect(Host, Port, Tls, Timeout) ->
    %% Anything raised while building options (a missing CA store, say) must
    %% come back as an error, not crash the caller.
    try do_connect(Host, Port, Tls, Timeout)
    catch _:Reason -> {error, format(Reason)}
    end.

do_connect(Host, Port, Tls, Timeout) ->
    HostStr = binary_to_list(Host),
    Family = case inet:parse_ipv6strict_address(HostStr) of
        {ok, _} -> [inet6];
        {error, _} -> []
    end,
    Base = Family ++ [binary, {packet, raw}, {active, false}, {nodelay, true}, {keepalive, true}],
    case Tls of
        none ->
            wrap(gamqp_tcp, gen_tcp:connect(HostStr, Port, Base, Timeout));
        {some, Config} ->
            case application:ensure_all_started(ssl) of
                {ok, _} ->
                    Opts = Base ++ tls_options(HostStr, Config),
                    case ssl:connect(HostStr, Port, Opts, Timeout) of
                        {ok, Socket} ->
                            case check_ip_name(Socket, Config) of
                                ok ->
                                    {ok, {gamqp_ssl, Socket}};
                                {error, Why} ->
                                    ssl:close(Socket),
                                    {error, Why}
                            end;
                        {error, Reason} ->
                            {error, format(Reason)}
                    end;
                {error, Reason} ->
                    {error, format(Reason)}
            end
    end.

tls_options(Host, {tls_config, Verify, CaFile, CertFile, KeyFile, ServerName}) ->
    Sni = case ServerName of
        {some, Name} -> binary_to_list(Name);
        none -> Host
    end,
    %% No SNI for an IP host: ssl then checks the certificate against the IP
    %% it connects to. An IP given as server name is not something ssl can
    %% check, so its own check is disabled and check_ip_name/2 does it.
    SniOpts = case {inet:parse_address(Sni), ServerName} of
        {{ok, _}, none} -> [];
        {{ok, _}, {some, _}} -> [{server_name_indication, disable}];
        {{error, _}, _} -> [{server_name_indication, Sni}]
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

%% Checks the peer certificate against an IP address given as server name.
check_ip_name(Socket, {tls_config, true, _, _, _, {some, Name}}) ->
    case inet:parse_address(binary_to_list(Name)) of
        {ok, Ip} ->
            case ssl:peercert(Socket) of
                {ok, Cert} ->
                    case public_key:pkix_verify_hostname(Cert, [{ip, Ip}]) of
                        true -> ok;
                        false ->
                            {error, <<"the broker certificate is not valid for ", Name/binary>>}
                    end;
                {error, Reason} ->
                    {error, format(Reason)}
            end;
        {error, _} ->
            ok
    end;
check_ip_name(_Socket, _Config) ->
    ok.

wrap(Tag, {ok, Socket}) -> {ok, {Tag, Socket}};
wrap(_Tag, {error, Reason}) -> {error, format(Reason)}.

send({gamqp_tcp, S}, Data) -> result(gen_tcp:send(S, Data));
send({gamqp_ssl, S}, Data) -> result(ssl:send(S, Data)).

recv({gamqp_tcp, S}, Timeout) -> data(gen_tcp:recv(S, 0, Timeout));
recv({gamqp_ssl, S}, Timeout) -> data(ssl:recv(S, 0, Timeout)).

close({gamqp_tcp, S}) -> gen_tcp:close(S), nil;
close({gamqp_ssl, S}) -> ssl:close(S), nil.

activate({gamqp_tcp, S}) -> result(inet:setopts(S, [{active, once}]));
activate({gamqp_ssl, S}) -> result(ssl:setopts(S, [{active, once}])).

set_owner({gamqp_tcp, S}, Pid) -> result(gen_tcp:controlling_process(S, Pid));
set_owner({gamqp_ssl, S}, Pid) -> result(ssl:controlling_process(S, Pid)).

%% Maps an active-mode socket message onto gamqp's SocketEvent type.
classify({tcp, _, Data}) -> {socket_data, Data};
classify({ssl, _, Data}) -> {socket_data, Data};
classify({tcp_closed, _}) -> socket_closed;
classify({ssl_closed, _}) -> socket_closed;
classify({tcp_error, _, Reason}) -> {socket_failed, format(Reason)};
classify({ssl_error, _, Reason}) -> {socket_failed, format(Reason)};
classify(_) -> not_socket.

%% Short strings are octets on the wire but Strings in Gleam. A byte that is
%% not part of valid UTF-8 becomes the private-use character U+F700 + byte
%% (U+F780..U+F7FF), and unescape_bytes/1 turns it back, so any byte string
%% survives a round trip. Those characters are escaped byte by byte when
%% they occur for real, which keeps the mapping one-to-one.
escape_bytes(Bytes) ->
    case needs_escape(Bytes) of
        false -> Bytes;
        true -> escape(Bytes, <<>>)
    end.

needs_escape(Bytes) ->
    unicode:characters_to_binary(Bytes) =/= Bytes orelse has_escapes(Bytes).

%% U+F780..U+F7FF encode as EF 9E xx or EF 9F xx.
has_escapes(Bytes) ->
    binary:match(Bytes, [<<16#EF, 16#9E>>, <<16#EF, 16#9F>>]) =/= nomatch.

escape(<<>>, Acc) ->
    Acc;
escape(<<C/utf8, Rest/binary>>, Acc) when C < 16#F780; C > 16#F7FF ->
    escape(Rest, <<Acc/binary, C/utf8>>);
escape(<<Byte, Rest/binary>>, Acc) ->
    escape(Rest, <<Acc/binary, (16#F700 + Byte)/utf8>>).

unescape_bytes(String) ->
    case has_escapes(String) of
        false -> String;
        true -> unescape(String, <<>>)
    end.

unescape(<<>>, Acc) ->
    Acc;
unescape(<<C/utf8, Rest/binary>>, Acc) when C >= 16#F780, C =< 16#F7FF ->
    unescape(Rest, <<Acc/binary, (C - 16#F700)>>);
unescape(<<C/utf8, Rest/binary>>, Acc) ->
    unescape(Rest, <<Acc/binary, C/utf8>>).

subject_pid({subject, Pid, _}) when is_pid(Pid) -> {ok, Pid};
subject_pid(_) -> {error, nil}.

%% Subjects are {subject, Pid, Tag} or {named_subject, Name}; messages are
%% sent as {Tag, Message}, the name doubling as the tag.
notify({subject, Pid, Tag}, Message) ->
    Pid ! {Tag, Message},
    nil;
notify({named_subject, Name}, Message) ->
    case whereis(Name) of
        undefined -> nil;
        Pid -> Pid ! {Name, Message}, nil
    end.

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

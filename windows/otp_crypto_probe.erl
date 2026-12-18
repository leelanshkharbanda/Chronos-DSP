-module(otp_crypto_probe).
-export([standalone/0, packaged/0]).

standalone() ->
    Root = root(),
    {ok, Patch} = file:read_file(filename:join(Root, "releases/28/OTP_VERSION")),
    "28.3.1" = string:trim(binary_to_list(Patch)),
    check_crypto(Root).

packaged() ->
    %% The native caller checks the bundled BEAM and crypto DLL hashes
    %% against the verified OTP 28.3.1 staging receipt before boot.
    check_crypto(root()).

root() ->
    {win32, _} = os:type(),
    8 = erlang:system_info(wordsize),
    "28" = erlang:system_info(otp_release),
    "16.2" = erlang:system_info(version),
    nonode@nohost = node(),
    Root = filename:absname(os:getenv("CHRONOS_CRYPTO_PROBE_ROOT")),
    true = same_path(Root, code:root_dir()),
    Root.

check_crypto(Root) ->
    {ok, _} = application:ensure_all_started(crypto),
    true = same_path(filename:join(Root, "lib/crypto-5.8/priv"), code:priv_dir(crypto)),
    [{<<"OpenSSL">>, _, <<"OpenSSL 3.5.10 ", _/binary>>}] = crypto:info_lib(),
    verify_public_vectors(),
    io:format("PASS: started pinned Windows OpenSSL 3.5.10 and checked public crypto vectors~n").

same_path(A, B) ->
    string:casefold(filename:absname(A)) =:= string:casefold(filename:absname(B)).

verify_public_vectors() ->
    %% FIPS SHA-256 example and RFC 4231 test case 1.
    <<"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad">> =
        hex(crypto:hash(sha256, <<"abc">>)),
    <<"b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7">> =
        hex(crypto:mac(hmac, sha256, binary:copy(<<16#0b>>, 20), <<"Hi There">>)),
    <<_:256>> = First = crypto:strong_rand_bytes(32),
    <<_:256>> = Second = crypto:strong_rand_bytes(32),
    true = First =/= Second,
    %% RFC 8032 test 1: public verification vector only; no signing/key-store access.
    Public = binary:decode_hex(<<"d75a980182b10ab7d54bfed3c964073a"
                                  "0ee172f3daa62325af021a68f707511a">>),
    Signature = binary:decode_hex(<<"e5564300c360ac729086e2cc806e828a"
                                     "84877f1eb8e5d974d873e06522490155"
                                     "5fb8821590a33bacc61e39701cf9b46b"
                                     "d25bf5f0595bbe24655141438e7a100b">>),
    true = crypto:verify(eddsa, none, <<>>, Signature, [Public, ed25519]),
    false = crypto:verify(eddsa, none, <<1>>, Signature, [Public, ed25519]),
    ok.

hex(Data) ->
    binary:encode_hex(Data, lowercase).

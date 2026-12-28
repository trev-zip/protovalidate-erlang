%% @doc The declarations the type checker knows without being told: the
%% standard functions' overloads, as cel-go declares them, the
%% extensions', and the identifiers of the built-in types.
-module(cel_expr_decls).

-export([standard/0, extension/1, type_ident/1, wkt_type/1]).

-export_type([overload/0]).

%% A function's overload: its name, call style, argument types (a
%% receiver's first) and result type.
-type overload() :: {
    binary(), cel_expr_stdlib:style(), [cel_expr_types:type()], cel_expr_types:type()
}.

-define(A, {param, <<"A">>}).
-define(B, {param, <<"B">>}).

%% @doc The overloads of an extension's functions.
-spec extension(cel_expr_eval:extension()) -> [overload()].
extension(strings) -> strings();
extension(optional) -> optional();
extension(comprehensions) -> comprehensions();
extension(encoders) -> encoders();
extension(lists) -> lists();
extension(math) -> math();
extension(network) -> network();
extension(regex) -> regex();
extension(sets) -> sets();
extension(Extension) when Extension =:= bindings; Extension =:= block; Extension =:= protos -> [].

%% @doc The standard functions' overloads.
-spec standard() -> [overload()].
standard() ->
    [
        {<<"_?_:_">>, global, [bool, ?A, ?A], ?A},
        {<<"_&&_">>, global, [bool, bool], bool},
        {<<"_||_">>, global, [bool, bool], bool},
        {<<"!_">>, global, [bool], bool},
        {<<"@not_strictly_false">>, global, [bool], bool},
        {<<"_==_">>, global, [?A, ?A], bool},
        {<<"_!=_">>, global, [?A, ?A], bool},
        {<<"_+_">>, global, [bytes, bytes], bytes},
        {<<"_+_">>, global, [double, double], double},
        {<<"_+_">>, global, [duration, duration], duration},
        {<<"_+_">>, global, [duration, timestamp], timestamp},
        {<<"_+_">>, global, [timestamp, duration], timestamp},
        {<<"_+_">>, global, [int, int], int},
        {<<"_+_">>, global, [{list, ?A}, {list, ?A}], {list, ?A}},
        {<<"_+_">>, global, [string, string], string},
        {<<"_+_">>, global, [uint, uint], uint},
        {<<"_/_">>, global, [double, double], double},
        {<<"_/_">>, global, [int, int], int},
        {<<"_/_">>, global, [uint, uint], uint},
        {<<"_%_">>, global, [int, int], int},
        {<<"_%_">>, global, [uint, uint], uint},
        {<<"_*_">>, global, [double, double], double},
        {<<"_*_">>, global, [int, int], int},
        {<<"_*_">>, global, [uint, uint], uint},
        {<<"-_">>, global, [double], double},
        {<<"-_">>, global, [int], int},
        {<<"_-_">>, global, [double, double], double},
        {<<"_-_">>, global, [duration, duration], duration},
        {<<"_-_">>, global, [int, int], int},
        {<<"_-_">>, global, [timestamp, duration], timestamp},
        {<<"_-_">>, global, [timestamp, timestamp], duration},
        {<<"_-_">>, global, [uint, uint], uint},
        {<<"_<_">>, global, [bool, bool], bool},
        {<<"_<_">>, global, [int, int], bool},
        {<<"_<_">>, global, [int, double], bool},
        {<<"_<_">>, global, [int, uint], bool},
        {<<"_<_">>, global, [uint, uint], bool},
        {<<"_<_">>, global, [uint, double], bool},
        {<<"_<_">>, global, [uint, int], bool},
        {<<"_<_">>, global, [double, double], bool},
        {<<"_<_">>, global, [double, int], bool},
        {<<"_<_">>, global, [double, uint], bool},
        {<<"_<_">>, global, [string, string], bool},
        {<<"_<_">>, global, [bytes, bytes], bool},
        {<<"_<_">>, global, [timestamp, timestamp], bool},
        {<<"_<_">>, global, [duration, duration], bool},
        {<<"_<=_">>, global, [bool, bool], bool},
        {<<"_<=_">>, global, [int, int], bool},
        {<<"_<=_">>, global, [int, double], bool},
        {<<"_<=_">>, global, [int, uint], bool},
        {<<"_<=_">>, global, [uint, uint], bool},
        {<<"_<=_">>, global, [uint, double], bool},
        {<<"_<=_">>, global, [uint, int], bool},
        {<<"_<=_">>, global, [double, double], bool},
        {<<"_<=_">>, global, [double, int], bool},
        {<<"_<=_">>, global, [double, uint], bool},
        {<<"_<=_">>, global, [string, string], bool},
        {<<"_<=_">>, global, [bytes, bytes], bool},
        {<<"_<=_">>, global, [timestamp, timestamp], bool},
        {<<"_<=_">>, global, [duration, duration], bool},
        {<<"_>_">>, global, [bool, bool], bool},
        {<<"_>_">>, global, [int, int], bool},
        {<<"_>_">>, global, [int, double], bool},
        {<<"_>_">>, global, [int, uint], bool},
        {<<"_>_">>, global, [uint, uint], bool},
        {<<"_>_">>, global, [uint, double], bool},
        {<<"_>_">>, global, [uint, int], bool},
        {<<"_>_">>, global, [double, double], bool},
        {<<"_>_">>, global, [double, int], bool},
        {<<"_>_">>, global, [double, uint], bool},
        {<<"_>_">>, global, [string, string], bool},
        {<<"_>_">>, global, [bytes, bytes], bool},
        {<<"_>_">>, global, [timestamp, timestamp], bool},
        {<<"_>_">>, global, [duration, duration], bool},
        {<<"_>=_">>, global, [bool, bool], bool},
        {<<"_>=_">>, global, [int, int], bool},
        {<<"_>=_">>, global, [int, double], bool},
        {<<"_>=_">>, global, [int, uint], bool},
        {<<"_>=_">>, global, [uint, uint], bool},
        {<<"_>=_">>, global, [uint, double], bool},
        {<<"_>=_">>, global, [uint, int], bool},
        {<<"_>=_">>, global, [double, double], bool},
        {<<"_>=_">>, global, [double, int], bool},
        {<<"_>=_">>, global, [double, uint], bool},
        {<<"_>=_">>, global, [string, string], bool},
        {<<"_>=_">>, global, [bytes, bytes], bool},
        {<<"_>=_">>, global, [timestamp, timestamp], bool},
        {<<"_>=_">>, global, [duration, duration], bool},
        {<<"_[_]">>, global, [{list, ?A}, int], ?A},
        {<<"_[_]">>, global, [{map, ?A, ?B}, ?A], ?B},
        {<<"@in">>, global, [?A, {list, ?A}], bool},
        {<<"@in">>, global, [?A, {map, ?A, ?B}], bool},
        {<<"size">>, global, [bytes], int},
        {<<"size">>, receiver, [bytes], int},
        {<<"size">>, global, [{list, ?A}], int},
        {<<"size">>, receiver, [{list, ?A}], int},
        {<<"size">>, global, [{map, ?A, ?B}], int},
        {<<"size">>, receiver, [{map, ?A, ?B}], int},
        {<<"size">>, global, [string], int},
        {<<"size">>, receiver, [string], int},
        {<<"type">>, global, [?A], {type, ?A}},
        {<<"bool">>, global, [bool], bool},
        {<<"bool">>, global, [string], bool},
        {<<"bytes">>, global, [bytes], bytes},
        {<<"bytes">>, global, [string], bytes},
        {<<"double">>, global, [double], double},
        {<<"double">>, global, [int], double},
        {<<"double">>, global, [string], double},
        {<<"double">>, global, [uint], double},
        {<<"duration">>, global, [duration], duration},
        {<<"duration">>, global, [string], duration},
        {<<"dyn">>, global, [?A], dyn},
        {<<"int">>, global, [int], int},
        {<<"int">>, global, [double], int},
        {<<"int">>, global, [duration], int},
        {<<"int">>, global, [string], int},
        {<<"int">>, global, [timestamp], int},
        {<<"int">>, global, [uint], int},
        {<<"string">>, global, [string], string},
        {<<"string">>, global, [bool], string},
        {<<"string">>, global, [bytes], string},
        {<<"string">>, global, [double], string},
        {<<"string">>, global, [duration], string},
        {<<"string">>, global, [int], string},
        {<<"string">>, global, [timestamp], string},
        {<<"string">>, global, [uint], string},
        {<<"timestamp">>, global, [timestamp], timestamp},
        {<<"timestamp">>, global, [int], timestamp},
        {<<"timestamp">>, global, [string], timestamp},
        {<<"uint">>, global, [uint], uint},
        {<<"uint">>, global, [double], uint},
        {<<"uint">>, global, [int], uint},
        {<<"uint">>, global, [string], uint},
        {<<"contains">>, receiver, [string, string], bool},
        {<<"endsWith">>, receiver, [string, string], bool},
        {<<"startsWith">>, receiver, [string, string], bool},
        {<<"matches">>, global, [string, string], bool},
        {<<"matches">>, receiver, [string, string], bool},
        {<<"getFullYear">>, receiver, [timestamp], int},
        {<<"getFullYear">>, receiver, [timestamp, string], int},
        {<<"getMonth">>, receiver, [timestamp], int},
        {<<"getMonth">>, receiver, [timestamp, string], int},
        {<<"getDayOfYear">>, receiver, [timestamp], int},
        {<<"getDayOfYear">>, receiver, [timestamp, string], int},
        {<<"getDayOfMonth">>, receiver, [timestamp], int},
        {<<"getDayOfMonth">>, receiver, [timestamp, string], int},
        {<<"getDate">>, receiver, [timestamp], int},
        {<<"getDate">>, receiver, [timestamp, string], int},
        {<<"getDayOfWeek">>, receiver, [timestamp], int},
        {<<"getDayOfWeek">>, receiver, [timestamp, string], int},
        {<<"getHours">>, receiver, [timestamp], int},
        {<<"getHours">>, receiver, [timestamp, string], int},
        {<<"getHours">>, receiver, [duration], int},
        {<<"getMinutes">>, receiver, [timestamp], int},
        {<<"getMinutes">>, receiver, [timestamp, string], int},
        {<<"getMinutes">>, receiver, [duration], int},
        {<<"getSeconds">>, receiver, [timestamp], int},
        {<<"getSeconds">>, receiver, [timestamp, string], int},
        {<<"getSeconds">>, receiver, [duration], int},
        {<<"getMilliseconds">>, receiver, [timestamp], int},
        {<<"getMilliseconds">>, receiver, [timestamp, string], int},
        {<<"getMilliseconds">>, receiver, [duration], int}
    ].

strings() ->
    [
        {<<"charAt">>, receiver, [string, int], string},
        {<<"indexOf">>, receiver, [string, string], int},
        {<<"indexOf">>, receiver, [string, string, int], int},
        {<<"lastIndexOf">>, receiver, [string, string], int},
        {<<"lastIndexOf">>, receiver, [string, string, int], int},
        {<<"lowerAscii">>, receiver, [string], string},
        {<<"upperAscii">>, receiver, [string], string},
        {<<"replace">>, receiver, [string, string, string], string},
        {<<"replace">>, receiver, [string, string, string, int], string},
        {<<"split">>, receiver, [string, string], {list, string}},
        {<<"split">>, receiver, [string, string, int], {list, string}},
        {<<"substring">>, receiver, [string, int], string},
        {<<"substring">>, receiver, [string, int, int], string},
        {<<"trim">>, receiver, [string], string},
        {<<"join">>, receiver, [{list, string}], string},
        {<<"join">>, receiver, [{list, string}, string], string},
        {<<"reverse">>, receiver, [string], string},
        {<<"format">>, receiver, [string, {list, dyn}], string},
        {<<"strings.quote">>, global, [string], string}
    ].

-define(K, {param, <<"K">>}).
-define(V, {param, <<"V">>}).
-define(OPT(T), {opaque, <<"optional_type">>, [T]}).

optional() ->
    [
        {<<"optional.of">>, global, [?V], ?OPT(?V)},
        {<<"optional.ofNonZeroValue">>, global, [?V], ?OPT(?V)},
        {<<"optional.none">>, global, [], ?OPT(?V)},
        {<<"value">>, receiver, [?OPT(?V)], ?V},
        {<<"hasValue">>, receiver, [?OPT(?V)], bool},
        {<<"hasValue">>, receiver, [?OPT(?V), ?V], bool},
        {<<"or">>, receiver, [?OPT(?V), ?OPT(?V)], ?OPT(?V)},
        {<<"orValue">>, receiver, [?OPT(?V), ?V], ?V},
        {<<"_[?_]">>, global, [{list, ?V}, int], ?OPT(?V)},
        {<<"_[?_]">>, global, [?OPT({list, ?V}), int], ?OPT(?V)},
        {<<"_[?_]">>, global, [{map, ?K, ?V}, ?K], ?OPT(?V)},
        {<<"_[?_]">>, global, [?OPT({map, ?K, ?V}), ?K], ?OPT(?V)},
        {<<"_[_]">>, global, [?OPT({list, ?V}), int], ?OPT(?V)},
        {<<"_[_]">>, global, [?OPT({map, ?K, ?V}), ?K], ?OPT(?V)},
        {<<"last">>, receiver, [{list, ?V}], ?OPT(?V)},
        {<<"first">>, receiver, [{list, ?V}], ?OPT(?V)},
        {<<"optional.unwrap">>, global, [{list, ?OPT(?V)}], {list, ?V}},
        {<<"unwrapOpt">>, receiver, [{list, ?OPT(?V)}], {list, ?V}}
    ].

-define(T, {param, <<"T">>}).
-define(IP, {opaque, <<"net.IP">>, []}).
-define(CIDR, {opaque, <<"net.CIDR">>, []}).

comprehensions() ->
    [
        {<<"cel.@mapInsert">>, global, [{map, ?K, ?V}, ?K, ?V], {map, ?K, ?V}},
        {<<"cel.@mapInsert">>, global, [{map, ?K, ?V}, {map, ?K, ?V}], {map, ?K, ?V}}
    ].

encoders() ->
    [
        {<<"base64.decode">>, global, [string], bytes},
        {<<"base64.encode">>, global, [bytes], string}
    ].

%% The types `sort' and `sortBy' order by.
comparable() ->
    [int, uint, double, bool, duration, timestamp, string, bytes].

lists() ->
    [
        {<<"slice">>, receiver, [{list, ?T}, int, int], {list, ?T}},
        {<<"flatten">>, receiver, [{list, {list, ?T}}], {list, ?T}},
        {<<"flatten">>, receiver, [{list, dyn}, int], {list, dyn}},
        {<<"lists.range">>, global, [int], {list, int}},
        {<<"reverse">>, receiver, [{list, ?T}], {list, ?T}},
        {<<"distinct">>, receiver, [{list, ?T}], {list, ?T}},
        {<<"hasOnly">>, receiver, [{list, ?T}, {list, ?T}], bool},
        {<<"hasAny">>, receiver, [{list, ?T}, {list, ?T}], bool},
        {<<"hasAll">>, receiver, [{list, ?T}, {list, ?T}], bool},
        {<<"hasExactly">>, receiver, [{list, ?T}, {list, ?T}], bool}
    ] ++
        [{<<"sort">>, receiver, [{list, C}], {list, C}} || C <- comparable()] ++
        [
            {<<"@sortByAssociatedKeys">>, receiver, [{list, ?T}, {list, C}], {list, ?T}}
         || C <- comparable()
        ].

math() ->
    Numbers = [double, int, uint],
    Extrema = lists:append([
        [{F, global, [N], N} || N <- Numbers] ++
            [{F, global, [N, N], N} || N <- Numbers] ++
            [{F, global, [N, M], dyn} || N <- [int, double, uint], M <- Numbers, N =/= M] ++
            [{F, global, [{list, N}], N} || N <- Numbers]
     || F <- [<<"math.@min">>, <<"math.@max">>]
    ]),
    Extrema ++
        [
            {<<"math.", F/binary>>, global, [double], double}
         || F <- [<<"ceil">>, <<"floor">>, <<"round">>, <<"trunc">>]
        ] ++
        [
            {<<"math.", F/binary>>, global, [double], bool}
         || F <- [<<"isInf">>, <<"isNaN">>, <<"isFinite">>]
        ] ++
        [{<<"math.abs">>, global, [N], N} || N <- Numbers] ++
        [{<<"math.sign">>, global, [N], N} || N <- Numbers] ++
        [{<<"math.sqrt">>, global, [N], double} || N <- Numbers] ++
        [
            {<<"math.", F/binary>>, global, [N, N], N}
         || F <- [<<"bitAnd">>, <<"bitOr">>, <<"bitXor">>], N <- [int, uint]
        ] ++
        [{<<"math.bitNot">>, global, [N], N} || N <- [int, uint]] ++
        [
            {<<"math.", F/binary>>, global, [N, int], N}
         || F <- [<<"bitShiftLeft">>, <<"bitShiftRight">>], N <- [int, uint]
        ].

network() ->
    [
        {<<"cidr">>, global, [string], ?CIDR},
        {<<"string">>, global, [?CIDR], string},
        {<<"containsCIDR">>, receiver, [?CIDR, ?CIDR], bool},
        {<<"containsCIDR">>, receiver, [?CIDR, string], bool},
        {<<"containsIP">>, receiver, [?CIDR, ?IP], bool},
        {<<"containsIP">>, receiver, [?CIDR, string], bool},
        {<<"family">>, receiver, [?IP], int},
        {<<"ip">>, global, [string], ?IP},
        {<<"ip">>, receiver, [?CIDR], ?IP},
        {<<"string">>, global, [?IP], string},
        {<<"ip.isCanonical">>, global, [string], bool},
        {<<"isCIDR">>, global, [string], bool},
        {<<"isGlobalUnicast">>, receiver, [?IP], bool},
        {<<"isIP">>, global, [string], bool},
        {<<"isLinkLocalMulticast">>, receiver, [?IP], bool},
        {<<"isLinkLocalUnicast">>, receiver, [?IP], bool},
        {<<"isLoopback">>, receiver, [?IP], bool},
        {<<"isMask">>, receiver, [?CIDR], bool},
        {<<"isUnspecified">>, receiver, [?IP], bool},
        {<<"masked">>, receiver, [?CIDR], ?CIDR},
        {<<"prefixLength">>, receiver, [?CIDR], int}
    ].

regex() ->
    [
        {<<"regex.extract">>, global, [string, string], ?OPT(string)},
        {<<"regex.extractAll">>, global, [string, string], {list, string}},
        {<<"regex.replace">>, global, [string, string, string], string},
        {<<"regex.replace">>, global, [string, string, string, int], string}
    ].

sets() ->
    [
        {<<"sets.contains">>, global, [{list, ?T}, {list, ?T}], bool},
        {<<"sets.equivalent">>, global, [{list, ?T}, {list, ?T}], bool},
        {<<"sets.intersects">>, global, [{list, ?T}, {list, ?T}], bool}
    ].

%% @doc The type a built-in type's identifier names, such as `int' or
%% `google.protobuf.Timestamp'.
-spec type_ident(binary()) -> {ok, cel_expr_types:type()} | error.
type_ident(<<"bool">>) -> {ok, bool};
type_ident(<<"bytes">>) -> {ok, bytes};
type_ident(<<"double">>) -> {ok, double};
type_ident(<<"int">>) -> {ok, int};
type_ident(<<"uint">>) -> {ok, uint};
type_ident(<<"string">>) -> {ok, string};
type_ident(<<"null_type">>) -> {ok, null_type};
type_ident(<<"type">>) -> {ok, type};
type_ident(<<"list">>) -> {ok, {list, ?A}};
type_ident(<<"map">>) -> {ok, {map, ?A, ?B}};
type_ident(<<"dyn">>) -> {ok, dyn};
type_ident(<<"optional_type">>) -> {ok, ?OPT(dyn)};
type_ident(Name) -> wkt_type(Name).

%% @doc The CEL type of a well-known protobuf message type.
-spec wkt_type(binary()) -> {ok, cel_expr_types:type()} | error.
wkt_type(<<"google.protobuf.Timestamp">>) -> {ok, timestamp};
wkt_type(<<"google.protobuf.Duration">>) -> {ok, duration};
wkt_type(<<"google.protobuf.Any">>) -> {ok, any};
wkt_type(<<"google.protobuf.Value">>) -> {ok, dyn};
wkt_type(<<"google.protobuf.Struct">>) -> {ok, {map, string, dyn}};
wkt_type(<<"google.protobuf.ListValue">>) -> {ok, {list, dyn}};
wkt_type(<<"google.protobuf.NullValue">>) -> {ok, null_type};
wkt_type(<<"google.protobuf.BoolValue">>) -> {ok, {wrapper, bool}};
wkt_type(<<"google.protobuf.BytesValue">>) -> {ok, {wrapper, bytes}};
wkt_type(<<"google.protobuf.DoubleValue">>) -> {ok, {wrapper, double}};
wkt_type(<<"google.protobuf.FloatValue">>) -> {ok, {wrapper, double}};
wkt_type(<<"google.protobuf.Int32Value">>) -> {ok, {wrapper, int}};
wkt_type(<<"google.protobuf.Int64Value">>) -> {ok, {wrapper, int}};
wkt_type(<<"google.protobuf.StringValue">>) -> {ok, {wrapper, string}};
wkt_type(<<"google.protobuf.UInt32Value">>) -> {ok, {wrapper, uint}};
wkt_type(<<"google.protobuf.UInt64Value">>) -> {ok, {wrapper, uint}};
wkt_type(_) -> error.

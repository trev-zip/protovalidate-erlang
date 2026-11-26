%% @doc The declarations the type checker knows without being told: the
%% standard functions' overloads, as cel-go declares them, the strings
%% extension's, and the identifiers of the built-in types.
-module(cel_expr_decls).

-export([standard/0, strings/0, optional/0, type_ident/1, wkt_type/1]).

-export_type([overload/0]).

%% A function's overload: its name, call style, argument types (a
%% receiver's first) and result type.
-type overload() :: {
    binary(), cel_expr_stdlib:style(), [cel_expr_types:type()], cel_expr_types:type()
}.

-define(A, {param, <<"A">>}).
-define(B, {param, <<"B">>}).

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

%% @doc The strings extension's overloads.
-spec strings() -> [overload()].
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

%% @doc The optional extension's overloads.
-spec optional() -> [overload()].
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

module FoobarPlaylists

export FPLTrack, FPLPlaylist, FieldDict, read_fpl, write_fpl, wsl_to_windows_path, windows_to_wsl_path

"""
    wsl_to_windows_path(path) -> String

Convert a WSL drive path (`/mnt/c/Users/...`, or just `/mnt/c`) to a Windows path
(`C:\\Users\\...`). Any other path, including WSL-internal paths such as
`/home/...` that are only reachable from Windows via `\\\\wsl\$\\...` UNC
paths, is returned unchanged.
"""
function wsl_to_windows_path(path::AbstractString)
    m = match(r"^/mnt/([a-zA-Z])(?:/(.*))?$"s, path)
    isnothing(m) && return String(path)
    drive = uppercase(m[1]::AbstractString)
    rest = something(m[2], "")
    return string(drive, ":\\", replace(rest, '/' => '\\'))
end

"""
    windows_to_wsl_path(path) -> String

Convert a Windows drive path (`C:\\Users\\...`, `C:/Users/...` or just `C:`) to its
WSL mount path (`/mnt/c/Users/...`). Any other path, including UNC paths, is
returned unchanged.
"""
function windows_to_wsl_path(path::AbstractString)
    m = match(r"^([a-zA-Z]):(?:[\\/](.*))?$"s, path)
    isnothing(m) && return String(path)
    drive = lowercase(m[1]::AbstractString)
    rest = something(m[2], "")
    return isempty(rest) ? "/mnt/$drive" : string("/mnt/", drive, '/', replace(rest, '\\' => '/'))
end

# Convert Unix epoch seconds to Windows FILETIME (100-ns ticks since Jan 1, 1601)
function unix_to_filetime(unix_sec::Real)
    unix_sec <= 0 && return UInt64(0)
    return round(UInt64, (unix_sec + 11644473600.0) * 10_000_000)
end

const FPL_MAGIC = UInt8[
    0xe1, 0xa0, 0x9c, 0x91, 0xf8, 0x3c, 0x77, 0x42,
    0x85, 0x2c, 0x3b, 0xcc, 0x14, 0x01, 0xd3, 0xf2
]

# Sentinels foobar2000 uses for "no ReplayGain value"
const RG_GAIN_UNSET = -1000.0f0
const RG_PEAK_UNSET = -1.0f0

unset_if_nan(x::Real, sentinel::Float32) = (y = Float32(x); ifelse(isnan(y), sentinel, y))

# Case-insensitive comparison of field names (foobar2000 compares them ignoring
# case), without allocating lower-cased copies.
fold(c::AbstractChar) = isvalid(c) ? lowercase(c) : c
function ci_cmp(a::AbstractString, b::AbstractString)
    ia, ib = iterate(a), iterate(b)
    while !isnothing(ia) && !isnothing(ib)
        ca, cb = fold(ia[1]), fold(ib[1])
        ca == cb || return ifelse(ca < cb, -1, 1)
        ia, ib = iterate(a, ia[2]), iterate(b, ib[2])
    end
    return isnothing(ia) ? (isnothing(ib) ? 0 : -1) : 1
end
ci_isequal(a::AbstractString, b::AbstractString) = ci_cmp(a, b) == 0
ci_isless(a::AbstractString, b::AbstractString) = ci_cmp(a, b) < 0

"""
    FieldDict{V} <: AbstractDict{String, V}

Insertion-ordered dictionary with case-insensitive `String` keys that keeps the
spelling a key was first stored with, matching how foobar2000 treats field names:
`d["TITLE"]` finds a key stored as `"title"`, and writing the playlist keeps
`"title"`. Lookups are a linear scan, which is fast for the few dozen fields a
track has.

`==` between two `FieldDict`s ignores key case; comparing with another
`AbstractDict` uses that dictionary's (case-sensitive) lookups.
"""
struct FieldDict{V} <: AbstractDict{String, V}
    keys::Vector{String}
    vals::Vector{V}
end
FieldDict{V}() where {V} = FieldDict{V}(String[], V[])
function FieldDict{V}(kvs) where {V}
    d = FieldDict{V}()
    for (k, v) in kvs
        d[k] = v
    end
    return d
end
FieldDict(kvs::Pair{<:AbstractString, V}...) where {V} = FieldDict{V}(kvs)

function keyindex(d::FieldDict, k::AbstractString)
    ks = d.keys
    for i in eachindex(ks)
        ci_isequal(ks[i], k) && return i
    end
    return 0
end
keyindex(::FieldDict, _) = 0

Base.length(d::FieldDict) = length(d.keys)
Base.iterate(d::FieldDict, i::Int = 1) = i > length(d) ? nothing : (d.keys[i] => d.vals[i], i + 1)
Base.haskey(d::FieldDict, k) = keyindex(d, k) != 0
Base.get(d::FieldDict, k, default) = (i = keyindex(d, k); iszero(i) ? default : d.vals[i])
function Base.get(f::Base.Callable, d::FieldDict, k)
    i = keyindex(d, k)
    return iszero(i) ? f() : d.vals[i]
end
function Base.getindex(d::FieldDict, k)
    i = keyindex(d, k)
    iszero(i) && throw(KeyError(k))
    return d.vals[i]
end
function Base.setindex!(d::FieldDict{V}, v, k::AbstractString) where {V}
    i = keyindex(d, k)
    if iszero(i)
        push!(d.keys, String(k))
        push!(d.vals, v)
    else
        d.vals[i] = v
    end
    return d
end
function Base.get!(f::Base.Callable, d::FieldDict, k::AbstractString)
    i = keyindex(d, k)
    iszero(i) || return d.vals[i]
    v = f()
    push!(d.keys, String(k))
    push!(d.vals, v)
    return v
end
Base.get!(d::FieldDict, k::AbstractString, default) = get!(() -> default, d, k)
function Base.delete!(d::FieldDict, k)
    i = keyindex(d, k)
    iszero(i) || (deleteat!(d.keys, i); deleteat!(d.vals, i))
    return d
end
function Base.pop!(d::FieldDict, k)
    i = keyindex(d, k)
    iszero(i) && throw(KeyError(k))
    deleteat!(d.keys, i)
    return popat!(d.vals, i)
end
Base.empty!(d::FieldDict) = (empty!(d.keys); empty!(d.vals); d)
Base.copy(d::FieldDict) = FieldDict(copy(d.keys), copy(d.vals))
Base.empty(::FieldDict, ::Type{String}, ::Type{V}) where {V} = FieldDict{V}()
# Consistent with case-insensitive `==`: hash the lower-cased keys, order-independently.
function Base.hash(d::FieldDict, h::UInt)
    hv = 0x6d35bb51952d5539 % UInt
    for (k, v) in d
        hv ⊻= hash(lowercase(k), hash(v))
    end
    return hash(hv, h)
end

const Tags = FieldDict{Vector{String}}
const Info = FieldDict{String}

# Tags: values of keys that differ only in case are merged under the first spelling.
function normalize_tags(tags::AbstractDict)
    tags isa Tags && return tags
    out = Tags()
    for (k, vals) in tags
        append!(get!(Vector{String}, out, k), vals)
    end
    return out
end

# Info: case-insensitive duplicates are ambiguous.
function normalize_info(info::AbstractDict)
    info isa Info && return info
    out = Info()
    for (k, v) in info
        haskey(out, k) && throw(ArgumentError("duplicate info key $(repr(k)) (field names are case-insensitive)"))
        out[k] = v
    end
    return out
end

"""
    FPLTrack(; uri, path, subsong=0, filesize=0, timestamp=0, duration=0.0,
               rg_track_gain, rg_album_gain, rg_track_peak, rg_album_peak,
               tags=Dict(), info=Dict())

One playlist entry. `tags` and `info` are stored as [`FieldDict`](@ref)s: keys keep
their case but are looked up case-insensitively. Tag keys that differ only in case
are merged; such duplicates in `info` throw an `ArgumentError`. Missing ReplayGain values are `$(RG_GAIN_UNSET)` (gain) and
`$(RG_PEAK_UNSET)` (peak); `NaN` is converted to these sentinels.
"""
Base.@kwdef struct FPLTrack
    uri::String
    path::String
    subsong::UInt32 = 0
    filesize::UInt64 = 0
    timestamp::UInt64 = 0
    duration::Float64 = 0.0
    rg_track_gain::Float32 = RG_GAIN_UNSET
    rg_album_gain::Float32 = RG_GAIN_UNSET
    rg_track_peak::Float32 = RG_PEAK_UNSET
    rg_album_peak::Float32 = RG_PEAK_UNSET
    tags::Tags = Tags()
    info::Info = Info()

    function FPLTrack(uri, path, subsong, filesize, timestamp, duration,
                      rg_track_gain, rg_album_gain, rg_track_peak, rg_album_peak, tags, info)
        return new(uri, path, subsong, filesize, timestamp, duration,
                   unset_if_nan(rg_track_gain, RG_GAIN_UNSET),
                   unset_if_nan(rg_album_gain, RG_GAIN_UNSET),
                   unset_if_nan(rg_track_peak, RG_PEAK_UNSET),
                   unset_if_nan(rg_album_peak, RG_PEAK_UNSET),
                   normalize_tags(tags), normalize_info(info))
    end
end

"""
    FPLPlaylist(tracks::AbstractVector{FPLTrack})

A foobar2000 playlist: an `AbstractVector{FPLTrack}` that wraps its `tracks`.
"""
struct FPLPlaylist <: AbstractVector{FPLTrack}
    tracks::Vector{FPLTrack}
end

Base.size(pl::FPLPlaylist) = size(pl.tracks)
Base.IndexStyle(::Type{FPLPlaylist}) = IndexLinear()
Base.@propagate_inbounds Base.getindex(pl::FPLPlaylist, i::Int) = pl.tracks[i]

function first_tag(t::FPLTrack, key::AbstractString)
    vals = get(t.tags, key, nothing)
    return isnothing(vals) || isempty(vals) ? nothing : first(vals)
end

total_minutes(pl::FPLPlaylist) = round(Int, sum(t -> t.duration, pl.tracks; init = 0.0) / 60)

Base.show(io::IO, pl::FPLPlaylist) = print(io, "FPLPlaylist($(length(pl)) tracks, $(total_minutes(pl)) min)")

function Base.show(io::IO, ::MIME"text/plain", pl::FPLPlaylist)
    println(io, "FPLPlaylist ($(length(pl)) tracks, $(total_minutes(pl)) min):")
    for (i, t) in enumerate(first(pl.tracks, 10))
        title = something(first_tag(t, "TITLE"), last(split(t.path, ('/', '\\'))))
        artist = something(first_tag(t, "ARTIST"), "")
        label = isempty(artist) ? title : "$artist — $title"
        println(io, "  ", lpad(i, 3), ". ", label)
    end
    length(pl.tracks) > 10 && println(io, "  ... ($(length(pl.tracks) - 10) more tracks)")
end

# ---------------------------------------------------------------------------
# Binary layout (little-endian) of foobar2000 playlists. Verified against 16 real
# foobar2000-written files (1640 tracks): word counts, key pairs, the value-count
# word and the ReplayGain order (album gain, track gain, album peak, track peak).
# Tracks without FLAG_HAS_INFO did not occur in those files.
#
#   magic[16]  pool_size::UInt32  pool[pool_size]  track_count::UInt32  track*
#
#   track:  flags::UInt32  uri_offset::UInt32  subsong::UInt32
#           -- only if flags & FLAG_HAS_INFO --
#           filesize::UInt64  timestamp::UInt64  duration::Float64
#           rg_album_gain rg_track_gain rg_album_peak rg_track_peak ::Float32
#           n_words::UInt32  words::UInt32[n_words]
#
#   words:  [1] pk  number of primary keys
#           [2] ns  number of secondary (info) pairs
#           [3] sec offset of the secondary section, counted from word 4
#           pk × (value_index, key_offset)   value_index = first value of that key
#           one count word (primary value count)
#           pv primary value offsets          pv = sec - 2pk - 1
#           ns × (key_offset, value_offset)
#
# A key owns all values from its value_index up to the next key's value_index,
# which is how multi-value tags are encoded.
# ---------------------------------------------------------------------------

const FLAG_HAS_INFO = 0x00000001
# Flags written for every track: bit 0 = extended info present. Every track in the
# real files checked has 0x11; the meaning of bit 4 is not documented.
const WRITE_FLAGS = 0x00000011

read_le(io::IO, ::Type{T}) where {T} = ltoh(read(io, T))

corrupt(msg) = throw(ArgumentError("corrupt .fpl playlist: " * msg))

# Reader side of the string pool. Strings are deduplicated in the file, so decoded
# strings are cached by offset and shared between tracks.
struct PoolReader
    bytes::Vector{UInt8}
    strings::Dict{UInt32, String}
end
PoolReader(bytes::Vector{UInt8}) = PoolReader(bytes, Dict{UInt32, String}())

# Explicit lookup instead of `get!(f, ...)`: the closure allocates on every cache hit.
function pool_string(p::PoolReader, offset::UInt32)
    s = get(p.strings, offset, nothing)
    isnothing(s) || return s
    bytes = p.bytes
    start = Int(offset) + 1
    stop = start > length(bytes) ? start - 1 :
        something(findnext(==(0x00), bytes, start), length(bytes) + 1) - 1
    return p.strings[offset] = String(bytes[start:stop])
end

uri_to_path(uri::AbstractString) = String(chopprefix(uri, "file://"))

# Decode a track's metadata word block into `tags` and `info`.
function parse_meta!(tags::Tags, info::Info, pool::PoolReader, w::AbstractVector{UInt32})
    n = length(w)
    n >= 3 || corrupt("metadata block has $n words")
    pk, ns, sec = Int(w[1]), Int(w[2]), Int(w[3])
    first_val = 2pk + 5             # after header, key pairs and the count word
    first_sec = sec + 4
    nvals = first_sec - first_val
    first_sec + 2ns - 1 == n || corrupt("metadata block size mismatch")
    nvals >= 0 || (pk == 0 && sec == 0) || corrupt("primary keys overlap values")
    # key pair i (1-based): value_index at w[2i+2], key offset at w[2i+3]
    for i in 2:pk
        w[2i + 2] > w[2i] || corrupt("primary key indices not increasing")
    end

    vals = String[]          # values of the current key; dummy until the first key
    has_key = false
    next_key = 1
    for j in 0:(nvals - 1)
        while next_key <= pk && w[2next_key + 2] <= j
            key = pool_string(pool, w[2next_key + 3])
            has_key = !isempty(key)
            has_key && (vals = get!(Vector{String}, tags, key))
            next_key += 1
        end
        has_key && push!(vals, pool_string(pool, w[first_val + j]))
    end

    for s in 0:(ns - 1)
        k = pool_string(pool, w[first_sec + 2s])
        isempty(k) || (info[k] = pool_string(pool, w[first_sec + 2s + 1]))
    end
    return nothing
end

function read_track(io::IO, pool::PoolReader, words::Vector{UInt32})
    flags = read_le(io, UInt32)
    uri = pool_string(pool, read_le(io, UInt32))
    path = uri_to_path(uri)
    subsong = read_le(io, UInt32)
    tags = Tags()
    info = Info()
    iszero(flags & FLAG_HAS_INFO) && return FPLTrack(; uri, path, subsong, tags, info)

    filesize = read_le(io, UInt64)
    timestamp = read_le(io, UInt64)
    duration = read_le(io, Float64)
    rg_album_gain = read_le(io, Float32)
    rg_track_gain = read_le(io, Float32)
    rg_album_peak = read_le(io, Float32)
    rg_track_peak = read_le(io, Float32)

    resize!(words, read_le(io, UInt32))
    read!(io, words)
    map!(ltoh, words, words)
    parse_meta!(tags, info, pool, words)

    return FPLTrack(; uri, path, subsong, filesize, timestamp, duration,
                    rg_track_gain, rg_album_gain, rg_track_peak, rg_album_peak, tags, info)
end

"""
    read_fpl(path_or_io) -> FPLPlaylist

Parse a foobar2000 binary `.fpl` playlist file or `IO` stream, starting at the
stream's current position.
"""
function read_fpl(io::IO)
    read(io, 16) == FPL_MAGIC || throw(ArgumentError("not a foobar2000 .fpl playlist (invalid magic header)"))
    pool_size = read_le(io, UInt32)
    pool_bytes = read(io, pool_size)
    length(pool_bytes) == pool_size || corrupt("truncated string pool")
    pool = PoolReader(pool_bytes)

    track_count = read_le(io, UInt32)
    tracks = FPLTrack[]
    sizehint!(tracks, min(track_count, 1 << 16))   # count is untrusted
    words = UInt32[]                               # scratch buffer reused per track
    for _ in 1:track_count
        push!(tracks, read_track(io, pool, words))
    end
    return FPLPlaylist(tracks)
end

# Read whole file into memory once for fast parsing on network/WSL drives
read_fpl(filepath::AbstractString) = read_fpl(IOBuffer(read(filepath)))

# Deduplicating, NUL-terminated string pool for the writer.
struct PoolWriter
    io::IOBuffer
    offsets::Dict{String, UInt32}
end
PoolWriter() = PoolWriter(IOBuffer(), Dict{String, UInt32}())

function intern!(p::PoolWriter, s::String)
    off = get(p.offsets, s, nothing)
    isnothing(off) || return off
    occursin('\0', s) && throw(ArgumentError("strings in .fpl playlists cannot contain NUL: $(repr(s))"))
    pos = position(p.io)
    pos < typemax(UInt32) || throw(ArgumentError(".fpl string pool exceeds 4 GiB"))
    write(p.io, s, 0x00)
    return p.offsets[s] = UInt32(pos)
end

# Scratch buffers reused across tracks by the writer.
struct WriteBuffers
    head::Vector{UInt32}   # fixed-size track header as 32-bit words
    words::Vector{UInt32}  # metadata block
    vals::Vector{UInt32}   # primary value offsets
    perm::Vector{Int}      # case-insensitive sort order of a FieldDict's keys
end
WriteBuffers() = WriteBuffers(Vector{UInt32}(undef, 14), UInt32[], UInt32[], Int[])

# Indices of `d`'s entries in case-insensitive key order (iterating these avoids a
# linear key lookup per entry).
sorted_indices!(perm::Vector{Int}, d::FieldDict) = sortperm!(resize!(perm, length(d)), d.keys; lt = ci_isless)

split64(x::UInt64) = (x % UInt32, (x >>> 32) % UInt32)   # low word first (little-endian)

# Write one track into `out`, interning its strings in the order foobar2000 does:
# uri, tag keys, tag values, then info key/value pairs. Keys are sorted
# case-insensitively, as in foobar2000-written files.
function write_track!(out::IO, pool::PoolWriter, t::FPLTrack, buf::WriteBuffers)
    (; head, words, vals, perm) = buf
    tags, info = t.tags, t.info
    uri = intern!(pool, t.uri)
    empty!(vals)
    resize!(words, 3)
    sorted_indices!(perm, tags)
    nv = 0
    for i in perm
        n = length(tags.vals[i])
        iszero(n) && continue
        push!(words, nv, intern!(pool, tags.keys[i]))
        nv += n
    end
    for i in perm, v in tags.vals[i]
        push!(vals, intern!(pool, v))
    end
    pk = (length(words) - 3) ÷ 2
    push!(words, length(vals))
    append!(words, vals)
    sec = length(words) - 3
    for i in sorted_indices!(perm, info)
        push!(words, intern!(pool, info.keys[i]), intern!(pool, info.vals[i]))
    end
    words[1], words[2], words[3] = pk, length(info), sec

    # Pack the fixed header into one word buffer: writing scalars to an IO one by one
    # boxes each of them.
    head[1] = WRITE_FLAGS
    head[2] = uri
    head[3] = t.subsong
    head[4], head[5] = split64(t.filesize)
    head[6], head[7] = split64(t.timestamp)
    head[8], head[9] = split64(reinterpret(UInt64, t.duration))
    head[10] = reinterpret(UInt32, t.rg_album_gain)
    head[11] = reinterpret(UInt32, t.rg_track_gain)
    head[12] = reinterpret(UInt32, t.rg_album_peak)
    head[13] = reinterpret(UInt32, t.rg_track_peak)
    head[14] = length(words)
    write(out, map!(htol, head, head))
    write(out, map!(htol, words, words))
    return nothing
end

"""
    write_fpl(path_or_io, playlist::FPLPlaylist)

Serialize an `FPLPlaylist` into foobar2000's binary `.fpl` format.
"""
function write_fpl(io::IO, playlist::FPLPlaylist)
    pool = PoolWriter()
    body = IOBuffer()
    buf = WriteBuffers()
    for t in playlist.tracks
        write_track!(body, pool, t, buf)
    end
    pool_bytes = take!(pool.io)
    write(io, FPL_MAGIC, htol(UInt32(length(pool_bytes))), pool_bytes,
          htol(UInt32(length(playlist.tracks))), take!(body))
    return nothing
end

# Write to a temporary file next to the target and move it into place, so a failure
# never leaves a truncated playlist behind.
function write_fpl(filepath::AbstractString, playlist::FPLPlaylist)
    tmp, io = mktemp(dirname(abspath(filepath)); cleanup = false)
    try
        write_fpl(io, playlist)
        close(io)
        chmod(tmp, isfile(filepath) ? filemode(filepath) & 0o777 : 0o644)
        mv(tmp, filepath; force = true)
    catch
        close(io)
        rm(tmp; force = true)
        rethrow()
    end
    return nothing
end

end # module

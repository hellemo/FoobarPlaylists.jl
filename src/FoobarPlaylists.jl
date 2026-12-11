module FoobarPlaylists

export FPLTrack, FPLPlaylist, read_fpl, write_fpl, wsl_to_windows_path, windows_to_wsl_path

# Convert WSL path "/mnt/c/Users/..." -> "C:\\Users\\..."
function wsl_to_windows_path(path::AbstractString)::String
    m = match(r"^/mnt/([a-zA-Z])/(.*)$", path)
    isnothing(m) && return String(path)
    drive = uppercase(m.captures[1])
    rest = replace(m.captures[2], '/' => '\\')
    return "$(drive):\\$(rest)"
end

# Convert Windows path "C:\\Users\\..." -> "/mnt/c/Users/..."
function windows_to_wsl_path(path::AbstractString)::String
    m = match(r"^([a-zA-Z]):\\(.*)$", path)
    isnothing(m) && return String(path)
    drive = lowercase(m.captures[1])
    rest = replace(m.captures[2], '\\' => '/')
    return "/mnt/$(drive)/$(rest)"
end

# Convert Unix epoch seconds to Windows FILETIME (100-ns ticks since Jan 1, 1601)
function unix_to_filetime(unix_sec::Real)::UInt64
    unix_sec <= 0 && return UInt64(0)
    return UInt64(round(Int64, (unix_sec + 11644473600.0) * 10_000_000))
end

const FPL_MAGIC = UInt8[
    0xe1, 0xa0, 0x9c, 0x91, 0xf8, 0x3c, 0x77, 0x42,
    0x85, 0x2c, 0x3b, 0xcc, 0x14, 0x01, 0xd3, 0xf2
]

# Sentinels foobar2000 uses for "no ReplayGain value"
const RG_GAIN_UNSET = -1000.0f0
const RG_PEAK_UNSET = -1.0f0

unset_if_nan(x::Real, sentinel::Float32) = (y = Float32(x); ifelse(isnan(y), sentinel, y))

is_upper_key(k::AbstractString) = !any(islowercase, k)
is_lower_key(k::AbstractString) = !any(isuppercase, k)

# Tag keys are case-insensitive in foobar2000 and stored upper-case; values of keys
# differing only in case are merged.
function normalize_tags(tags::AbstractDict)
    tags isa Dict{String, Vector{String}} && all(is_upper_key, keys(tags)) && return tags
    out = Dict{String, Vector{String}}()
    for (k, vals) in tags
        append!(get!(Vector{String}, out, uppercase(k)), vals)
    end
    return out
end

# Technical info keys are stored lower-case; case-insensitive duplicates are ambiguous.
function normalize_info(info::AbstractDict)
    info isa Dict{String, String} && all(is_lower_key, keys(info)) && return info
    out = Dict{String, String}()
    for (k, v) in info
        lk = lowercase(k)
        haskey(out, lk) && throw(ArgumentError("duplicate info key $(repr(lk)) (info keys are case-insensitive)"))
        out[lk] = v
    end
    return out
end

"""
    FPLTrack(; uri, path, subsong=0, filesize=0, timestamp=0, duration=0.0,
               rg_track_gain, rg_album_gain, rg_track_peak, rg_album_peak,
               tags=Dict(), info=Dict())

One playlist entry. Tag keys are normalised to upper case (values of keys that differ
only in case are merged) and info keys to lower case (case-insensitive duplicates throw
an `ArgumentError`). Missing ReplayGain values are `$(RG_GAIN_UNSET)` (gain) and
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
    tags::Dict{String, Vector{String}} = Dict{String, Vector{String}}()
    info::Dict{String, String} = Dict{String, String}()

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


struct FPLPlaylist
    tracks::Vector{FPLTrack}
end

Base.length(pl::FPLPlaylist) = length(pl.tracks)
Base.getindex(pl::FPLPlaylist, i) = pl.tracks[i]
Base.iterate(pl::FPLPlaylist, state...) = iterate(pl.tracks, state...)

function first_tag(t::FPLTrack, key::AbstractString)
    vals = get(t.tags, key, nothing)
    return isnothing(vals) || isempty(vals) ? nothing : first(vals)
end

function Base.show(io::IO, pl::FPLPlaylist)
    total_sec = sum(t.duration for t in pl.tracks; init = 0.0)
    mins = round(Int, total_sec / 60)
    print(io, "FPLPlaylist($(length(pl.tracks)) tracks, $(mins) min)")
end

function Base.show(io::IO, ::MIME"text/plain", pl::FPLPlaylist)
    total_sec = sum(t.duration for t in pl.tracks; init = 0.0)
    mins = round(Int, total_sec / 60)
    println(io, "FPLPlaylist ($(length(pl.tracks)) tracks, $(mins) min):")
    for (i, t) in enumerate(first(pl.tracks, 10))
        title = something(first_tag(t, "TITLE"), last(split(t.path, ('/', '\\'))))
        artist = something(first_tag(t, "ARTIST"), "")
        label = isempty(artist) ? title : "$artist — $title"
        println(io, "  ", lpad(i, 3), ". ", label)
    end
    length(pl.tracks) > 10 && println(io, "  ... ($(length(pl.tracks) - 10) more tracks)")
end

# ---------------------------------------------------------------------------
# Binary layout (little-endian), following foobar2000's playlist format:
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
# Flags written for every track: bit 0 = extended info present. Bit 4 is kept from
# the original writer; its meaning is not documented.
const WRITE_FLAGS = 0x00000011

read_le(io::IO, ::Type{T}) where {T} = ltoh(read(io, T))

corrupt(msg) = throw(ArgumentError("corrupt .fpl playlist: " * msg))

function pool_string(pool::Vector{UInt8}, offset::UInt32)
    start = Int(offset) + 1
    start > length(pool) && return ""
    stop = something(findnext(==(0x00), pool, start), length(pool) + 1) - 1
    return String(pool[start:stop])
end

uri_to_path(uri::String)::String = startswith(uri, "file://") ? uri[8:end] : uri

# Decode a track's metadata word block into `tags` and `info`.
function parse_meta!(tags, info, pool, w::AbstractVector{UInt32})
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

    key = ""
    next_key = 1
    for j in 0:(nvals - 1)
        while next_key <= pk && w[2next_key + 2] <= j
            key = uppercase(pool_string(pool, w[2next_key + 3]))
            next_key += 1
        end
        isempty(key) && continue
        push!(get!(Vector{String}, tags, key), pool_string(pool, w[first_val + j]))
    end

    for s in 0:(ns - 1)
        k = lowercase(pool_string(pool, w[first_sec + 2s]))
        isempty(k) || (info[k] = pool_string(pool, w[first_sec + 2s + 1]))
    end
    return nothing
end

function read_track(io::IO, pool::Vector{UInt8})
    flags = read_le(io, UInt32)
    uri = pool_string(pool, read_le(io, UInt32))
    path = uri_to_path(uri)
    subsong = read_le(io, UInt32)
    tags = Dict{String, Vector{String}}()
    info = Dict{String, String}()
    iszero(flags & FLAG_HAS_INFO) && return FPLTrack(; uri, path, subsong, tags, info)

    filesize = read_le(io, UInt64)
    timestamp = read_le(io, UInt64)
    duration = read_le(io, Float64)
    rg_album_gain = read_le(io, Float32)
    rg_track_gain = read_le(io, Float32)
    rg_album_peak = read_le(io, Float32)
    rg_track_peak = read_le(io, Float32)

    words = Vector{UInt32}(undef, read_le(io, UInt32))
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
    pool = read(io, pool_size)
    length(pool) == pool_size || corrupt("truncated string pool")

    track_count = read_le(io, UInt32)
    tracks = FPLTrack[]
    sizehint!(tracks, min(track_count, 1 << 16))   # count is untrusted
    for _ in 1:track_count
        push!(tracks, read_track(io, pool))
    end
    return FPLPlaylist(tracks)
end

# Read whole file into memory once for fast parsing on network/WSL drives
function read_fpl(filepath::AbstractString)::FPLPlaylist
    return read_fpl(IOBuffer(read(filepath)))
end

# Deduplicating, NUL-terminated string pool for the writer.
struct PoolWriter
    io::IOBuffer
    offsets::Dict{String, UInt32}
end
PoolWriter() = PoolWriter(IOBuffer(), Dict{String, UInt32}())

function intern!(p::PoolWriter, s::String)
    return get!(p.offsets, s) do
        occursin('\0', s) && throw(ArgumentError("strings in .fpl playlists cannot contain NUL: $(repr(s))"))
        off = position(p.io)
        off < typemax(UInt32) || throw(ArgumentError(".fpl string pool exceeds 4 GiB"))
        write(p.io, s, 0x00)
        UInt32(off)
    end
end

# Write one track into `out`, interning its strings. `words`/`vals` are scratch buffers.
function write_track!(out::IO, pool::PoolWriter, t::FPLTrack, words::Vector{UInt32}, vals::Vector{UInt32})
    empty!(vals)
    resize!(words, 3)
    for k in sort!(collect(keys(t.tags)))
        vs = t.tags[k]
        isempty(vs) && continue
        push!(words, length(vals), intern!(pool, k))
        for v in vs
            push!(vals, intern!(pool, v))
        end
    end
    pk = (length(words) - 3) ÷ 2
    push!(words, length(vals))
    append!(words, vals)
    sec = length(words) - 3
    for k in sort!(collect(keys(t.info)))
        push!(words, intern!(pool, k), intern!(pool, t.info[k]))
    end
    words[1], words[2], words[3] = pk, length(t.info), sec

    write(out, htol(WRITE_FLAGS), htol(intern!(pool, t.uri)), htol(t.subsong),
          htol(t.filesize), htol(t.timestamp), htol(t.duration),
          htol(t.rg_album_gain), htol(t.rg_track_gain), htol(t.rg_album_peak), htol(t.rg_track_peak),
          htol(UInt32(length(words))))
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
    words, vals = UInt32[], UInt32[]
    for t in playlist.tracks
        write_track!(body, pool, t, words, vals)
    end
    pool_bytes = take!(pool.io)
    write(io, FPL_MAGIC, htol(UInt32(length(pool_bytes))), pool_bytes,
          htol(UInt32(length(playlist.tracks))), take!(body))
    return nothing
end

write_fpl(filepath::AbstractString, playlist::FPLPlaylist) = open(io -> write_fpl(io, playlist), filepath, "w")

end # module
